ALTER TABLE public.pf_ctrader_copier_settings ADD COLUMN activated_at timestamptz, ADD COLUMN lease_owner uuid, ADD COLUMN lease_until timestamptz;
CREATE TABLE public.pf_ctrader_credentials (id boolean PRIMARY KEY DEFAULT true CHECK(id), encrypted_tokens text NOT NULL, expires_at timestamptz NOT NULL, updated_at timestamptz NOT NULL DEFAULT now());
ALTER TABLE public.pf_ctrader_credentials ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.pf_ctrader_credentials FROM anon, authenticated;
GRANT ALL ON public.pf_ctrader_credentials TO service_role;
GRANT ALL ON public.pf_ctrader_copier_settings TO service_role;
GRANT ALL ON public.pf_ctrader_copy_events TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.pf_ctrader_copy_events_id_seq TO service_role;
CREATE FUNCTION public.pf_ctrader_acquire(p_owner uuid) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
 UPDATE pf_ctrader_copier_settings SET lease_owner=p_owner, lease_until=now()+interval '60 seconds'
 WHERE id AND enabled AND activated_at IS NOT NULL AND (lease_until IS NULL OR lease_until<now());
 IF NOT FOUND THEN RETURN false; END IF;
 UPDATE pf_ctrader_copy_events SET status='UNCERTAIN',error='Interrupted dispatch; reconciliation required' WHERE status='PROCESSING';
 RETURN true;
END $$;
CREATE FUNCTION public.pf_ctrader_release(p_owner uuid) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=public AS $$
 UPDATE pf_ctrader_copier_settings SET lease_owner=NULL, lease_until=NULL WHERE id AND lease_owner=p_owner;
$$;
CREATE FUNCTION public.pf_ctrader_claim(p_owner uuid, p_id bigint) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM pf_ctrader_copier_settings WHERE id AND enabled AND lease_owner=p_owner AND lease_until>now()) THEN RETURN false; END IF;
 UPDATE pf_ctrader_copy_events SET status='PROCESSING' WHERE id=p_id AND status='PENDING';
 RETURN FOUND;
END $$;
REVOKE ALL ON FUNCTION public.pf_ctrader_acquire(uuid),public.pf_ctrader_release(uuid),public.pf_ctrader_claim(uuid,bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pf_ctrader_acquire(uuid),public.pf_ctrader_release(uuid),public.pf_ctrader_claim(uuid,bigint) TO service_role;