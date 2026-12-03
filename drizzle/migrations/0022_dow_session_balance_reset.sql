ALTER TABLE public.pf_engine_open_grid ADD COLUMN IF NOT EXISTS session_reset_balance numeric NOT NULL DEFAULT 0;
DO $$ DECLARE d text; c text; BEGIN
 d:=pg_get_functiondef('public.pf_broker_grid_step(uuid,timestamptz)'::regprocedure);
 c:=replace(d,'   UPDATE public.pf_engine_open_grid SET anchor=NULL,current_level=0,cycle_equity=NULL WHERE bot_id=b.id;',
 '   IF coalesce(s.session_reset_balance,0)>0 THEN
    DECLARE acc public.pf_engine_accounts; BEGIN
     SELECT * INTO acc FROM public.pf_engine_accounts WHERE id=b.account_id FOR UPDATE;
     IF FOUND AND acc.balance<>s.session_reset_balance THEN
      UPDATE public.pf_engine_accounts SET balance=s.session_reset_balance,initial_balance=s.session_reset_balance,day_start_balance=s.session_reset_balance,min_equity=s.session_reset_balance,status=''ACTIVE'' WHERE id=acc.id;
      INSERT INTO public.pf_engine_ledger(account_id,user_id,event,amount,balance_after,details) VALUES(acc.id,acc.user_id,''RULE_EVENT'',s.session_reset_balance-acc.balance,s.session_reset_balance,jsonb_build_object(''result'',''SESSION_BALANCE_RESET'',''before'',acc.balance));
     END IF;
    END;
   END IF;
   UPDATE public.pf_engine_open_grid SET anchor=NULL,current_level=0,cycle_equity=NULL WHERE bot_id=b.id;');
 IF c=d THEN RAISE EXCEPTION 'Unexpected broker grid implementation'; END IF; EXECUTE c;
END $$;
UPDATE public.pf_engine_open_grid SET session_reset_balance=1000 WHERE account_id='7388181' AND profile='BROKER_HEDGE';