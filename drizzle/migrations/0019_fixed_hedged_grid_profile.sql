ALTER TABLE public.pf_engine_open_grid ADD COLUMN profile text NOT NULL DEFAULT 'LEGACY', ADD COLUMN current_level integer NOT NULL DEFAULT 0, ADD COLUMN backfill_skipped boolean NOT NULL DEFAULT false, ADD COLUMN start_offset_minutes integer NOT NULL DEFAULT 0, ADD COLUMN end_offset_minutes integer NOT NULL DEFAULT 30, ADD COLUMN max_open_positions integer NOT NULL DEFAULT 0, ADD COLUMN min_margin_level_pct numeric NOT NULL DEFAULT 0, ADD COLUMN equity_target numeric NOT NULL DEFAULT 0, ADD COLUMN max_drawdown_money numeric NOT NULL DEFAULT 0, ADD COLUMN cycle_equity numeric, ADD COLUMN halted boolean NOT NULL DEFAULT false, ADD COLUMN magic bigint NOT NULL DEFAULT 30020;
ALTER TABLE public.pf_engine_positions ADD COLUMN grid_level integer, ADD COLUMN grid_comment text;
CREATE FUNCTION public.pf_is_broker_grid(p_account text) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$ SELECT EXISTS(SELECT 1 FROM public.pf_engine_open_grid WHERE account_id=p_account AND profile='BROKER_HEDGE') $$;
REVOKE ALL ON FUNCTION public.pf_is_broker_grid(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pf_is_broker_grid(text) TO service_role;
CREATE OR REPLACE FUNCTION public.pf_engine_equity(p_account_id text) RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$ SELECT a.balance+coalesce((SELECT sum(round(((CASE WHEN public.pf_is_broker_grid(a.id) THEN CASE WHEN x.side='buy' THEN q.bid ELSE q.ask END ELSE (q.bid+q.ask)/2 END-x.entry_price)/i.tick_size*i.tick_value*x.lots*CASE WHEN x.side='buy' THEN 1 ELSE -1 END)::numeric,2)) FROM public.pf_engine_positions x JOIN public.pf_engine_instruments i ON i.symbol=x.symbol JOIN public.pf_engine_quotes q ON q.symbol=x.symbol WHERE x.account_id=a.id AND x.status='OPEN'),0) FROM public.pf_engine_accounts a WHERE a.id=p_account_id $$;
DO $$ DECLARE d text; c text; BEGIN
 d:=pg_get_functiondef('public.pf_engine_place_order(uuid,text,uuid,text,text,text,numeric,numeric,numeric,numeric)'::regprocedure);
 c:=replace(d,'v_price := (q.bid + q.ask) / 2;','v_price := CASE WHEN public.pf_is_broker_grid(p_account_id) THEN CASE WHEN p_side=''buy'' THEN q.ask ELSE q.bid END ELSE (q.bid+q.ask)/2 END;');
 IF c=d THEN RAISE EXCEPTION 'Unexpected place-order implementation'; END IF; EXECUTE c;
 d:=pg_get_functiondef('public.pf_engine_close_position(uuid,uuid,uuid)'::regprocedure);
 c:=replace(d,'px := (q.bid + q.ask) / 2;','px := CASE WHEN public.pf_is_broker_grid(p.account_id) THEN CASE WHEN p.side=''buy'' THEN q.bid ELSE q.ask END ELSE (q.bid+q.ask)/2 END;');
 c:=replace(c,'if q.ask > q.bid then','if q.ask > q.bid and not public.pf_is_broker_grid(p.account_id) then');
 IF c=d THEN RAISE EXCEPTION 'Unexpected manual-close implementation'; END IF; EXECUTE c;
 d:=pg_get_functiondef('public.pf_engine_process_tick(text,numeric,numeric,timestamptz)'::regprocedure);
 c:=replace(d,'where symbol=p_symbol and status=''OPEN'' for update','where symbol=p_symbol and status=''OPEN'' and not public.pf_is_broker_grid(account_id) for update');
 IF c=d THEN RAISE EXCEPTION 'Unexpected tick implementation'; END IF; EXECUTE c;
 d:=pg_get_functiondef('public.pf_engine_bot_step()'::regprocedure);
 c:=replace(d,'mode NOT IN (''dual_grid'',''us_open_grid'')','mode NOT IN (''dual_grid'',''us_open_grid'',''broker_hedge_grid'')');
 IF c=d THEN RAISE EXCEPTION 'Unexpected bot selector'; END IF; EXECUTE c;
 d:=pg_get_functiondef('public.pf_engine_evaluate_account(text)'::regprocedure);
 c:=replace(d,'SELECT p.id,q.bid,q.ask','SELECT p.id,p.side,q.bid,q.ask');
 c:=replace(c,'PERFORM public.pf_engine_close_at(x.id,(x.bid+x.ask)/2,''RULE'');','PERFORM public.pf_engine_close_at(x.id,CASE WHEN public.pf_is_broker_grid(a.id) THEN CASE WHEN x.side=''buy'' THEN x.bid ELSE x.ask END ELSE (x.bid+x.ask)/2 END,''RULE'');');
 c:=replace(c,'RETURN ''STOPOUT'';','UPDATE public.pf_engine_open_grid SET anchor=NULL,current_level=0,cycle_equity=NULL WHERE account_id=a.id AND profile=''BROKER_HEDGE''; RETURN ''STOPOUT'';');
 IF c=d THEN RAISE EXCEPTION 'Unexpected risk implementation'; END IF; EXECUTE c;
 d:=pg_get_functiondef('public.pf_engine_reconcile_candles(text,jsonb,text)'::regprocedure);
 c:=replace(d,'WHERE symbol=p_symbol AND status=''OPEN'' AND (','WHERE symbol=p_symbol AND status=''OPEN'' AND NOT public.pf_is_broker_grid(account_id) AND (');
 IF c=d THEN RAISE EXCEPTION 'Unexpected candle implementation'; END IF; EXECUTE c;
END $$;
CREATE FUNCTION public.pf_broker_grid_step(p_bot_id uuid DEFAULT NULL,p_now timestamptz DEFAULT now()) RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE b public.pf_engine_bots; s public.pf_engine_open_grid; a public.pf_engine_accounts; q public.pf_engine_quotes; inst public.pf_engine_instruments; p record; opening timestamptz; oldlevel int; reached int; k int; dir text; levelprice numeric; fill numeric; tp numeric; used numeric; eq numeric; nopen int; res jsonb; pid uuid; actions int:=0; indices int[]; stopreason text;
BEGIN
 FOR b IN SELECT * FROM public.pf_engine_bots WHERE mode='broker_hedge_grid' AND active AND (p_bot_id IS NULL OR id=p_bot_id) FOR UPDATE SKIP LOCKED LOOP
  SELECT * INTO s FROM public.pf_engine_open_grid WHERE bot_id=b.id FOR UPDATE;
  IF NOT FOUND OR NOT s.approved OR s.profile<>'BROKER_HEDGE' THEN CONTINUE; END IF;
  SELECT * INTO a FROM public.pf_engine_accounts WHERE id=b.account_id AND program='PAPER' AND status='ACTIVE' FOR UPDATE;
  IF NOT FOUND THEN CONTINUE; END IF;
  SELECT * INTO q FROM public.pf_engine_quotes WHERE symbol=b.symbol AND received_at>now()-interval '30 seconds'; IF NOT FOUND THEN CONTINUE; END IF;
  SELECT * INTO inst FROM public.pf_engine_instruments WHERE symbol=b.symbol;
  -- Exit checks continue outside the entry window. Bid closes buys; Ask closes sells.
  FOR p IN SELECT * FROM public.pf_engine_positions WHERE grid_bot_id=b.id AND status='OPEN' AND take_profit IS NOT NULL ORDER BY id FOR UPDATE LOOP
   IF (p.side='buy' AND q.bid>=p.take_profit) OR (p.side='sell' AND q.ask<=p.take_profit) THEN PERFORM public.pf_engine_close_at(p.id,p.take_profit,'TP'); actions:=actions+1; END IF;
  END LOOP;
  IF s.halted THEN CONTINUE; END IF;
  eq:=public.pf_engine_equity(a.id); stopreason:=NULL;
  IF s.equity_target>0 AND eq>=s.equity_target THEN stopreason:='EQUITY_TARGET';
  ELSIF s.max_drawdown_money>0 AND s.cycle_equity-eq>=s.max_drawdown_money THEN stopreason:='MAX_DRAWDOWN'; END IF;
  IF stopreason IS NOT NULL THEN
   UPDATE public.pf_engine_open_grid SET halted=true WHERE bot_id=b.id;
   FOR p IN SELECT * FROM public.pf_engine_positions WHERE grid_bot_id=b.id AND status='OPEN' ORDER BY id FOR UPDATE LOOP PERFORM public.pf_engine_close_at(p.id,CASE WHEN p.side='buy' THEN q.bid ELSE q.ask END,'RULE'); END LOOP;
   UPDATE public.pf_engine_bots SET last_action=stopreason WHERE id=b.id; CONTINUE;
  END IF;
  opening:=public.pf_us_cash_open((p_now AT TIME ZONE 'America/New_York')::date);
  IF opening IS NULL OR p_now<opening+make_interval(mins=>s.start_offset_minutes) OR p_now>=opening+make_interval(mins=>s.end_offset_minutes) THEN CONTINUE; END IF;
  IF b.step<=0 OR b.target<=0 THEN CONTINUE; END IF;
  IF s.anchor IS NULL THEN
   UPDATE public.pf_engine_open_grid SET anchor=(q.bid+q.ask)/2,current_level=0,cycle_equity=eq,session_day=(p_now AT TIME ZONE 'America/New_York')::date WHERE bot_id=b.id RETURNING * INTO s;
   indices:=ARRAY[0];
  ELSE
   oldlevel:=s.current_level; reached:=oldlevel;
   IF q.bid>=s.anchor+(oldlevel+1)*b.step THEN reached:=floor((q.bid-s.anchor)/b.step)::int;
   ELSIF q.bid<=s.anchor+(oldlevel-1)*b.step THEN reached:=ceil((q.bid-s.anchor)/b.step)::int; END IF;
   IF reached=oldlevel THEN
    -- Retry a rejected side, but never replace a TP winner without a level change.
    IF EXISTS(SELECT 1 FROM public.pf_engine_positions WHERE grid_bot_id=b.id AND grid_level=oldlevel) THEN CONTINUE; END IF;
    indices:=ARRAY[oldlevel];
   ELSIF s.backfill_skipped THEN SELECT array_agg(v) INTO indices FROM generate_series(oldlevel+CASE WHEN reached>oldlevel THEN 1 ELSE -1 END,reached,CASE WHEN reached>oldlevel THEN 1 ELSE -1 END) v;
   ELSE indices:=ARRAY[reached]; END IF;
   UPDATE public.pf_engine_open_grid SET current_level=reached WHERE bot_id=b.id;
  END IF;
  FOREACH k IN ARRAY indices LOOP
   levelprice:=s.anchor+k*b.step;
   FOREACH dir IN ARRAY ARRAY['buy','sell'] LOOP
    IF EXISTS(SELECT 1 FROM public.pf_engine_positions WHERE grid_bot_id=b.id AND grid_level=k AND side=dir AND status='OPEN') THEN CONTINUE; END IF;
    SELECT count(*),coalesce(sum(p0.lots*i0.contract_size*CASE WHEN p0.side='buy' THEN q0.bid ELSE q0.ask END/a.leverage),0) INTO nopen,used FROM public.pf_engine_positions p0 JOIN public.pf_engine_instruments i0 ON i0.symbol=p0.symbol JOIN public.pf_engine_quotes q0 ON q0.symbol=p0.symbol WHERE p0.account_id=a.id AND p0.status='OPEN';
    eq:=public.pf_engine_equity(a.id);
    IF (s.max_open_positions>0 AND nopen>=s.max_open_positions) OR (s.min_margin_level_pct>0 AND used>0 AND eq/used*100<s.min_margin_level_pct) THEN CONTINUE; END IF;
    fill:=CASE WHEN dir='buy' THEN q.ask ELSE q.bid END;
    IF eq-used<b.lots*inst.contract_size*fill/a.leverage THEN UPDATE public.pf_engine_bots SET last_action='INSUFFICIENT FREE MARGIN' WHERE id=b.id; CONTINUE; END IF;
    tp:=round((fill+CASE WHEN dir='buy' THEN b.target ELSE -b.target END)/inst.tick_size)*inst.tick_size;
    BEGIN
     res:=public.pf_engine_place_order(b.user_id,b.account_id,gen_random_uuid(),b.symbol,dir,'MARKET',b.lots,NULL,NULL,tp); pid:=(res->'position'->>'id')::uuid;
     IF pid IS NULL THEN RAISE EXCEPTION 'No confirmed fill'; END IF;
     UPDATE public.pf_engine_positions SET grid_bot_id=b.id,grid_price=levelprice,grid_level=k,grid_comment='G|'||k||'|'||CASE WHEN dir='buy' THEN 'B' ELSE 'S' END WHERE id=pid; actions:=actions+1;
    EXCEPTION WHEN OTHERS THEN UPDATE public.pf_engine_bots SET last_action='ORDER REJECTED: '||SQLERRM WHERE id=b.id; END;
   END LOOP;
  END LOOP;
  UPDATE public.pf_engine_bots SET last_entry=s.anchor+coalesce(reached,0)*b.step,updated_at=now() WHERE id=b.id;
 END LOOP;
 RETURN actions;
END $$;
REVOKE ALL ON FUNCTION public.pf_broker_grid_step(uuid,timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pf_broker_grid_step(uuid,timestamptz) TO service_role;
CREATE FUNCTION public.pf_broker_grid_on_quote() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$ BEGIN PERFORM public.pf_broker_grid_step(); RETURN NULL; END $$;
REVOKE ALL ON FUNCTION public.pf_broker_grid_on_quote() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER pf_broker_grid_on_quote AFTER INSERT OR UPDATE ON public.pf_engine_quotes FOR EACH STATEMENT EXECUTE FUNCTION public.pf_broker_grid_on_quote();