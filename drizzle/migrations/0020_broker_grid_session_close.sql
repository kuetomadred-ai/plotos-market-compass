DO $$ DECLARE d text; c text; BEGIN
 d:=pg_get_functiondef('public.pf_broker_grid_step(uuid,timestamptz)'::regprocedure);
 c:=replace(d,'  IF opening IS NULL OR p_now<opening+make_interval(mins=>s.start_offset_minutes)',
 '  IF s.end_action=''CLOSE'' AND s.anchor IS NOT NULL AND (opening IS NULL OR p_now>=opening+make_interval(mins=>s.end_offset_minutes) OR s.session_day<(p_now AT TIME ZONE ''America/New_York'')::date) THEN
   FOR p IN SELECT * FROM public.pf_engine_positions WHERE grid_bot_id=b.id AND status=''OPEN'' ORDER BY id FOR UPDATE LOOP PERFORM public.pf_engine_close_at(p.id,CASE WHEN p.side=''buy'' THEN q.bid ELSE q.ask END,''RULE''); actions:=actions+1; END LOOP;
   UPDATE public.pf_engine_open_grid SET anchor=NULL,current_level=0,cycle_equity=NULL WHERE bot_id=b.id;
   UPDATE public.pf_engine_bots SET last_action=''SESSION END: CLOSED ALL'' WHERE id=b.id; CONTINUE;
  END IF;
  IF opening IS NULL OR p_now<opening+make_interval(mins=>s.start_offset_minutes)');
 IF c=d THEN RAISE EXCEPTION 'Unexpected broker grid implementation'; END IF; EXECUTE c;
END $$;
UPDATE public.pf_engine_open_grid SET start_offset_minutes=-5,end_offset_minutes=60,end_action='CLOSE' WHERE account_id='7388181' AND profile='BROKER_HEDGE';
UPDATE public.pf_engine_bots SET last_action='READY: NY 09:25-10:30; CLOSE ALL AT END' WHERE account_id='7388181' AND mode='broker_hedge_grid';