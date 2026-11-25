CREATE TABLE public.pf_engine_open_grid (
 bot_id uuid PRIMARY KEY REFERENCES public.pf_engine_bots(id),
 user_id uuid NOT NULL,
 account_id text NOT NULL REFERENCES public.pf_engine_accounts(id),
 end_action text,
 refill_amount numeric,
 approved boolean NOT NULL DEFAULT false,
 session_day date,
 anchor numeric,
 last_mid numeric
);
GRANT SELECT ON public.pf_engine_open_grid TO authenticated;
GRANT ALL ON public.pf_engine_open_grid TO service_role;
ALTER TABLE public.pf_engine_open_grid ENABLE ROW LEVEL SECURITY;
CREATE POLICY open_grid_owner_read ON public.pf_engine_open_grid FOR SELECT TO authenticated USING (user_id=(SELECT auth.uid()));
ALTER TABLE public.pf_engine_positions ADD COLUMN grid_bot_id uuid REFERENCES public.pf_engine_bots(id), ADD COLUMN grid_price numeric;
CREATE UNIQUE INDEX pf_open_grid_one_side ON public.pf_engine_positions(grid_bot_id,grid_price,side) WHERE status='OPEN' AND grid_bot_id IS NOT NULL;

CREATE FUNCTION public.pf_us_cash_open(p_day date) RETURNS timestamptz LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE y int:=extract(year from p_day); m int; first_day date; holiday date; easter date; a int; b int; c int; d int; e int; f int; g int; h int; j int; k int; l int; n int;
BEGIN
 IF extract(isodow from p_day)>5 THEN RETURN NULL; END IF;
 -- Fixed holidays, with nearest-weekday observance. Jan 1 falling Saturday does not close the preceding NYSE Friday.
 FOR holiday IN SELECT make_date(y,1,1) UNION ALL SELECT make_date(y,6,19) UNION ALL SELECT make_date(y,7,4) UNION ALL SELECT make_date(y,12,25) LOOP
  IF extract(isodow from holiday)=7 THEN holiday:=holiday+1;
  ELSIF extract(isodow from holiday)=6 AND extract(month from holiday)<>1 THEN holiday:=holiday-1; END IF;
  IF p_day=holiday THEN RETURN NULL; END IF;
 END LOOP;
 -- MLK, Presidents, Memorial, Labor, Thanksgiving.
 FOREACH m IN ARRAY ARRAY[1,2,5,9,11] LOOP
  first_day:=make_date(y,m,1);
  IF m IN (1,2) THEN holiday:=first_day+((8-extract(isodow from first_day)::int)%7)+14;
  ELSIF m=5 THEN holiday:=(first_day+interval '1 month')::date-1; holiday:=holiday-((extract(isodow from holiday)::int+6)%7);
  ELSIF m=9 THEN holiday:=first_day+((8-extract(isodow from first_day)::int)%7);
  ELSE holiday:=first_day+((11-extract(isodow from first_day)::int)%7)+21; END IF;
  IF p_day=holiday THEN RETURN NULL; END IF;
 END LOOP;
 -- Gregorian Easter / Good Friday.
 a:=y%19; b:=y/100; c:=y%100; d:=b/4; e:=b%4; f:=(b+8)/25; g:=(b-f+1)/3; h:=(19*a+b-d-g+15)%30; j:=c/4; k:=c%4; l:=(32+2*e+2*j-h-k)%7; n:=(a+11*h+22*l)/451;
 easter:=make_date(y,(h+l-7*n+114)/31,(h+l-7*n+114)%31+1);
 IF p_day=easter-2 THEN RETURN NULL; END IF;
 RETURN (p_day+time '09:30') AT TIME ZONE 'America/New_York';
END $$;
REVOKE ALL ON FUNCTION public.pf_us_cash_open(date) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pf_us_cash_open(date) TO service_role;

CREATE FUNCTION public.pf_open_grid_lots(p_balance numeric) RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$ SELECT round(p_balance*10/1000,2) $$;
REVOKE ALL ON FUNCTION public.pf_open_grid_lots(numeric) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pf_open_grid_lots(numeric) TO service_role;

CREATE FUNCTION public.pf_engine_open_grid_step(p_now timestamptz DEFAULT now()) RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE b record; s public.pf_engine_open_grid; q public.pf_engine_quotes; a public.pf_engine_accounts; day date:=(p_now AT TIME ZONE 'America/New_York')::date; opening timestamptz; mid numeric; lo int; hi int; idx int; level numeric; dir text; lots numeric; result jsonb; pos uuid; p record; count_actions int:=0;
BEGIN
 opening:=public.pf_us_cash_open(day);
 FOR b IN SELECT * FROM public.pf_engine_bots WHERE active AND mode='us_open_grid' FOR UPDATE SKIP LOCKED LOOP
  SELECT * INTO s FROM public.pf_engine_open_grid WHERE bot_id=b.id FOR UPDATE;
  IF NOT FOUND OR NOT s.approved OR s.end_action NOT IN ('CLOSE','KEEP') OR s.refill_amount IS NULL THEN CONTINUE; END IF;
  SELECT * INTO q FROM public.pf_engine_quotes WHERE symbol=b.symbol AND received_at>now()-interval '30 seconds';
  IF NOT FOUND THEN CONTINUE; END IF;
  mid:=(q.bid+q.ask)/2;
  IF opening IS NULL OR p_now<opening-interval '5 minutes' OR p_now>=opening+interval '1 hour' THEN
   IF s.end_action='CLOSE' AND (opening IS NULL OR p_now>=opening+interval '1 hour' OR s.session_day<day) THEN
    FOR p IN SELECT id FROM public.pf_engine_positions WHERE grid_bot_id=b.id AND status='OPEN' ORDER BY id LOOP
     PERFORM public.pf_engine_close_position(b.user_id,p.id,gen_random_uuid()); count_actions:=count_actions+1;
    END LOOP;
   END IF;
   UPDATE public.pf_engine_bots SET last_action='OUTSIDE OPENING WINDOW',updated_at=now() WHERE id=b.id;
   CONTINUE;
  END IF;
  SELECT * INTO a FROM public.pf_engine_accounts WHERE id=b.account_id AND user_id=b.user_id AND program='PAPER' AND status='ACTIVE' FOR UPDATE;
  IF NOT FOUND OR a.balance<=0 THEN CONTINUE; END IF;
  IF s.session_day IS DISTINCT FROM day THEN
   UPDATE public.pf_engine_open_grid SET session_day=day,anchor=mid,last_mid=mid WHERE bot_id=b.id RETURNING * INTO s;
   lo:=0; hi:=0;
  ELSIF mid=s.last_mid THEN CONTINUE;
  ELSIF mid>s.last_mid THEN
   lo:=floor((s.last_mid-s.anchor)/20)::int+1; hi:=floor((mid-s.anchor)/20)::int;
  ELSE
   lo:=ceil((mid-s.anchor)/20)::int; hi:=ceil((s.last_mid-s.anchor)/20)::int-1;
  END IF;
  lots:=public.pf_open_grid_lots(a.balance);
  IF lots<0.01 OR lots>100 THEN
   UPDATE public.pf_engine_bots SET last_action='LOT OUTSIDE ENGINE LIMIT (0.01..100)',updated_at=now() WHERE id=b.id;
   UPDATE public.pf_engine_open_grid SET last_mid=mid WHERE bot_id=b.id;
   CONTINUE;
  END IF;
  -- No fictional historical fills: crossed levels are tagged, actual entry is the current fresh mid quote.
  IF hi-lo>100 THEN
   UPDATE public.pf_engine_bots SET last_action='QUOTE GAP TOO LARGE: NO BACKFILLED ORDERS',updated_at=now() WHERE id=b.id;
  ELSE
   FOR idx IN SELECT generate_series(lo,hi) LOOP
    level:=s.anchor+20*idx;
    FOREACH dir IN ARRAY ARRAY['buy','sell'] LOOP
     IF EXISTS(SELECT 1 FROM public.pf_engine_positions WHERE grid_bot_id=b.id AND grid_price=level AND side=dir AND status='OPEN') THEN CONTINUE; END IF;
     BEGIN
      result:=public.pf_engine_place_order(b.user_id,b.account_id,gen_random_uuid(),b.symbol,dir,'MARKET',lots,NULL,NULL,mid+CASE WHEN dir='buy' THEN 20 ELSE -20 END);
      pos:=(result->'position'->>'id')::uuid;
      IF pos IS NULL THEN RAISE EXCEPTION 'No filled position'; END IF;
      UPDATE public.pf_engine_positions SET grid_bot_id=b.id,grid_price=level WHERE id=pos;
      count_actions:=count_actions+1;
     EXCEPTION WHEN OTHERS THEN
      UPDATE public.pf_engine_bots SET last_action='GRID ORDER REJECTED: '||SQLERRM,updated_at=now() WHERE id=b.id;
     END;
    END LOOP;
   END LOOP;
  END IF;
  UPDATE public.pf_engine_open_grid SET last_mid=mid WHERE bot_id=b.id;
  UPDATE public.pf_engine_bots SET last_entry=mid,cycle=cycle+1,updated_at=now() WHERE id=b.id;
 END LOOP;
 RETURN count_actions;
END $$;
REVOKE ALL ON FUNCTION public.pf_engine_open_grid_step(timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pf_engine_open_grid_step(timestamptz) TO service_role;

CREATE FUNCTION public.pf_engine_open_grid_on_quote() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$ BEGIN PERFORM public.pf_engine_open_grid_step(); RETURN NULL; END $$;
REVOKE ALL ON FUNCTION public.pf_engine_open_grid_on_quote() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER pf_engine_open_grid_on_quote AFTER INSERT OR UPDATE ON public.pf_engine_quotes FOR EACH STATEMENT EXECUTE FUNCTION public.pf_engine_open_grid_on_quote();

-- Dedicated engines must never fall through the legacy DCA implementation.
DO $$ DECLARE definition text; changed text; BEGIN
 definition:=pg_get_functiondef('public.pf_engine_bot_step()'::regprocedure);
 changed:=replace(definition,'WHERE active FOR UPDATE SKIP LOCKED','WHERE active AND mode NOT IN (''dual_grid'',''us_open_grid'') FOR UPDATE SKIP LOCKED');
 IF changed=definition THEN RAISE EXCEPTION 'Legacy bot selector changed; inspect before migration'; END IF;
 EXECUTE changed;
END $$;

CREATE OR REPLACE FUNCTION public.pf_engine_demo_refill() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE refill numeric;
BEGIN
 IF NEW.program='PAPER' AND NEW.balance<=0 AND NOT EXISTS(SELECT 1 FROM public.pf_engine_positions WHERE account_id=NEW.id AND status='OPEN') THEN
  SELECT s.refill_amount INTO refill FROM public.pf_engine_open_grid s WHERE s.account_id=NEW.id LIMIT 1;
  IF FOUND AND (refill IS NULL OR refill<=0) THEN RETURN NEW; END IF;
  refill:=coalesce(refill,10);
  UPDATE public.pf_engine_orders SET status='CANCELLED',reason='Demo refill',updated_at=now() WHERE account_id=NEW.id AND status='PENDING';
  NEW.balance:=refill; NEW.initial_balance:=refill; NEW.day_start_balance:=refill; NEW.min_equity:=refill; NEW.status:='ACTIVE';
  INSERT INTO public.pf_engine_ledger(account_id,user_id,event,amount,balance_after,details) VALUES(NEW.id,NEW.user_id,'RULE_EVENT',refill,refill,jsonb_build_object('result','DEMO_REFILL'));
 END IF;
 RETURN NEW;
END $$;