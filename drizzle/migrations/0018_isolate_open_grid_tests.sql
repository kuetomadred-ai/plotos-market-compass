DO $$ DECLARE definition text; changed text; BEGIN
 definition:=pg_get_functiondef('public.pf_engine_open_grid_step(timestamptz)'::regprocedure);
 changed:=replace(definition,'pf_engine_open_grid_step(p_now timestamp with time zone DEFAULT now())','pf_engine_open_grid_step_for_bot(p_bot_id uuid, p_now timestamp with time zone)');
 IF changed=definition THEN RAISE EXCEPTION 'Unexpected engine signature'; END IF;
 changed:=replace(changed,'WHERE active AND mode=''us_open_grid'' FOR UPDATE','WHERE active AND mode=''us_open_grid'' AND (p_bot_id IS NULL OR id=p_bot_id) FOR UPDATE');
 EXECUTE changed;
END $$;
REVOKE ALL ON FUNCTION public.pf_engine_open_grid_step_for_bot(uuid,timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pf_engine_open_grid_step_for_bot(uuid,timestamptz) TO service_role;
CREATE OR REPLACE FUNCTION public.pf_engine_open_grid_step(p_now timestamptz DEFAULT now()) RETURNS integer LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog AS $$ SELECT public.pf_engine_open_grid_step_for_bot(NULL,p_now) $$;
REVOKE ALL ON FUNCTION public.pf_engine_open_grid_step(timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pf_engine_open_grid_step(timestamptz) TO service_role;