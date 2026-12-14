CREATE TABLE public.pf_ctrader_copy_events (
  id bigserial PRIMARY KEY,
  source_position_id uuid NOT NULL,
  user_id uuid NOT NULL,
  kind text NOT NULL CHECK (kind IN ('OPEN','CLOSE')),
  side text NOT NULL,
  lots numeric NOT NULL,
  status text NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING','PROCESSING','DONE','FAILED','UNCERTAIN','SKIPPED')),
  ctrader_position_id bigint,
  error text,
  latency_ms integer,
  created_at timestamptz NOT NULL DEFAULT now(),
  processed_at timestamptz,
  UNIQUE (source_position_id, kind)
);
CREATE INDEX pf_ctrader_copy_events_pending ON public.pf_ctrader_copy_events (status, id);
CREATE INDEX pf_ctrader_copy_events_user ON public.pf_ctrader_copy_events (user_id, created_at DESC);
ALTER TABLE public.pf_ctrader_copy_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY "owner reads copy events" ON public.pf_ctrader_copy_events FOR SELECT TO authenticated USING (user_id = (select auth.uid()));

CREATE TABLE public.pf_ctrader_copier_settings (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  enabled boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.pf_ctrader_copier_settings ENABLE ROW LEVEL SECURITY;
INSERT INTO public.pf_ctrader_copier_settings (id, enabled) VALUES (true, true);

CREATE OR REPLACE FUNCTION public.pf_ctrader_enqueue_copy()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.account_id <> '7388181' OR NEW.symbol <> 'US30' THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' AND NEW.status = 'OPEN' THEN
    INSERT INTO pf_ctrader_copy_events (source_position_id, user_id, kind, side, lots)
    VALUES (NEW.id, NEW.user_id, 'OPEN', lower(NEW.side), NEW.lots) ON CONFLICT DO NOTHING;
  ELSIF TG_OP = 'UPDATE' AND OLD.status = 'OPEN' AND NEW.status <> 'OPEN' THEN
    INSERT INTO pf_ctrader_copy_events (source_position_id, user_id, kind, side, lots)
    SELECT NEW.id, NEW.user_id, 'CLOSE', lower(NEW.side), NEW.lots
    WHERE EXISTS (SELECT 1 FROM pf_ctrader_copy_events e WHERE e.source_position_id = NEW.id AND e.kind = 'OPEN')
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;
REVOKE EXECUTE ON FUNCTION public.pf_ctrader_enqueue_copy() FROM public, anon, authenticated;

CREATE TRIGGER pf_ctrader_enqueue_copy_trg
AFTER INSERT OR UPDATE OF status ON public.pf_engine_positions
FOR EACH ROW EXECUTE FUNCTION public.pf_ctrader_enqueue_copy();