CREATE OR REPLACE FUNCTION public.pf_engine_demo_refill() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
  IF NEW.program='PAPER' AND NEW.balance<=0 AND NOT EXISTS(SELECT 1 FROM public.pf_engine_positions WHERE account_id=NEW.id AND status='OPEN') THEN
    UPDATE public.pf_engine_orders SET status='CANCELLED',reason='Demo refill $10',updated_at=now() WHERE account_id=NEW.id AND status='PENDING';
    NEW.balance:=10; NEW.initial_balance:=10; NEW.day_start_balance:=10; NEW.min_equity:=10; NEW.status:='ACTIVE';
    INSERT INTO public.pf_engine_ledger(account_id,user_id,event,amount,balance_after,details)
    VALUES(NEW.id,NEW.user_id,'RULE_EVENT',10,10,jsonb_build_object('result','DEMO_REFILL'));
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.pf_engine_dual_grid_reset() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.program='PAPER' AND OLD.balance<>10 AND NEW.balance=10 AND NEW.initial_balance=10 THEN
    UPDATE pf_engine_bots SET last_entry=NULL, last_action='MARGIN CALL -> REFILL 10$, restart' WHERE account_id=NEW.id AND mode='dual_grid';
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.pf_engine_evaluate_account(p_account_id text) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE a public.pf_engine_accounts; eq numeric; today date:=(now() AT TIME ZONE 'utc')::date; x record; reason text; px numeric;
BEGIN
  SELECT * INTO a FROM public.pf_engine_accounts WHERE id=p_account_id FOR UPDATE;
  IF NOT FOUND OR a.status<>'ACTIVE' THEN RETURN NULL; END IF;
  IF a.day_key<>today OR a.day_start_balance IS NULL THEN
    UPDATE public.pf_engine_accounts SET day_key=today,day_start_balance=balance WHERE id=a.id RETURNING * INTO a;
  END IF;
  eq:=public.pf_engine_equity(a.id);
  UPDATE public.pf_engine_accounts SET min_equity=least(coalesce(min_equity,eq),eq) WHERE id=a.id;
  IF a.program='PAPER' THEN
    IF eq<=0 AND EXISTS(SELECT 1 FROM public.pf_engine_positions WHERE account_id=a.id AND status='OPEN') THEN
      FOR x IN SELECT p.id,q.bid,q.ask FROM public.pf_engine_positions p JOIN public.pf_engine_quotes q ON q.symbol=p.symbol WHERE p.account_id=a.id AND p.status='OPEN' LOOP
        PERFORM public.pf_engine_close_at(x.id,(x.bid+x.ask)/2,'RULE');
      END LOOP;
      INSERT INTO public.pf_engine_ledger(account_id,user_id,event,amount,balance_after,details)
      VALUES(a.id,a.user_id,'RULE_EVENT',0,0,jsonb_build_object('result','STOPOUT','equity',eq));
      UPDATE public.pf_engine_accounts SET balance=0,updated_at=now() WHERE id=a.id;
      UPDATE public.pf_engine_bots SET last_entry=NULL,last_action='STOPOUT -> REFILL 10$',updated_at=now() WHERE account_id=a.id AND mode='dual_grid';
      RETURN 'STOPOUT';
    END IF;
    RETURN NULL;
  END IF;
  IF eq<=0 THEN reason:='STOPOUT';
  ELSIF a.daily_loss_pct IS NOT NULL AND eq<=a.day_start_balance*(1-a.daily_loss_pct/100) THEN reason:='DAILY_LOSS';
  ELSIF a.max_dd_pct IS NOT NULL AND eq<=a.initial_balance*(1-a.max_dd_pct/100) THEN reason:='MAX_DRAWDOWN';
  END IF;
  IF reason IS NOT NULL THEN
    FOR x IN SELECT p.id,p.side,q.bid,q.ask FROM public.pf_engine_positions p JOIN public.pf_engine_quotes q ON q.symbol=p.symbol WHERE p.account_id=a.id AND p.status='OPEN' LOOP
      px:=CASE WHEN x.side='buy' THEN x.bid ELSE x.ask END;
      PERFORM public.pf_engine_close_at(x.id,px,'RULE');
    END LOOP;
    UPDATE public.pf_engine_orders SET status='CANCELLED',reason='Account rule breach: '||reason,updated_at=now() WHERE account_id=a.id AND status='PENDING';
    UPDATE public.pf_engine_accounts SET status='LOCKED',challenge_status='FAILED',fail_reason=reason,updated_at=now() WHERE id=a.id RETURNING * INTO a;
    INSERT INTO public.pf_engine_ledger(account_id,user_id,event,amount,balance_after,details)
    VALUES(a.id,a.user_id,'RULE_EVENT',0,a.balance,jsonb_build_object('result','FAILED','reason',reason,'equity',eq));
    RETURN reason;
  END IF;
  IF a.profit_target_pct IS NOT NULL AND a.balance>=a.initial_balance*(1+a.profit_target_pct/100)
     AND NOT EXISTS(SELECT 1 FROM public.pf_engine_positions WHERE account_id=a.id AND status='OPEN') THEN
    UPDATE public.pf_engine_orders SET status='CANCELLED',reason='Phase target reached',updated_at=now() WHERE account_id=a.id AND status='PENDING';
    UPDATE public.pf_engine_accounts SET status='LOCKED',challenge_status='PASSED',updated_at=now() WHERE id=a.id RETURNING * INTO a;
    INSERT INTO public.pf_engine_ledger(account_id,user_id,event,amount,balance_after,details)
    VALUES(a.id,a.user_id,'RULE_EVENT',0,a.balance,jsonb_build_object('result','PASSED','phase',a.phase));
    RETURN 'PASSED';
  END IF;
  RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION public.pf_engine_dual_grid_step() RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE b record; q record; a public.pf_engine_accounts; v_mid numeric; v_lvl numeric; v_lots numeric; v_mult numeric; n int := 0;
BEGIN
  FOR b IN SELECT * FROM pf_engine_bots WHERE active AND mode='dual_grid' FOR UPDATE SKIP LOCKED LOOP
    BEGIN
      SELECT bid, ask INTO q FROM pf_engine_quotes WHERE symbol=b.symbol;
      IF NOT FOUND THEN CONTINUE; END IF;
      SELECT * INTO a FROM pf_engine_accounts WHERE id=b.account_id AND status='ACTIVE';
      IF NOT FOUND OR a.balance<=0 THEN CONTINUE; END IF;
      v_mid := (q.bid+q.ask)/2;
      v_lvl := round(v_mid/b.step)*b.step;
      IF b.last_entry IS NOT NULL AND v_lvl=b.last_entry THEN CONTINUE; END IF;
      v_mult := greatest(1, floor(a.balance/10));
      v_lots := least(100, round(v_mult * CASE WHEN b.symbol='XAUUSD' THEN 0.01 ELSE 0.1 END, 2));
      PERFORM pf_engine_place_order(b.user_id,b.account_id,gen_random_uuid(),b.symbol,'buy','MARKET',v_lots,NULL,NULL,v_mid+b.target);
      PERFORM pf_engine_place_order(b.user_id,b.account_id,gen_random_uuid(),b.symbol,'sell','MARKET',v_lots,NULL,NULL,v_mid-b.target);
      UPDATE pf_engine_bots SET last_entry=v_lvl, cycle=cycle+1,
        last_action=format('GRID %s: BUY+SELL %s lots, TP ±%s', v_lvl, v_lots, b.target), updated_at=now() WHERE id=b.id;
      n := n+1;
    EXCEPTION WHEN OTHERS THEN
      UPDATE pf_engine_bots SET last_action='ERROR: '||SQLERRM, updated_at=now() WHERE id=b.id;
    END;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.pf_engine_dual_grid_step() FROM PUBLIC, anon, authenticated;