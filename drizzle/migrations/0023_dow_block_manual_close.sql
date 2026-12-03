CREATE OR REPLACE FUNCTION public.pf_block_broker_grid_manual_close()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog' AS $$
BEGIN
  IF NEW.close_reason IN ('MANUAL','PARTIAL') AND public.pf_is_broker_grid(NEW.account_id) THEN
    RAISE EXCEPTION USING errcode='42501', message='Manual close is disabled for this grid account';
  END IF;
  RETURN NEW;
END $$;
REVOKE EXECUTE ON FUNCTION public.pf_block_broker_grid_manual_close() FROM public, anon, authenticated;
CREATE TRIGGER pf_block_broker_grid_manual_close
BEFORE INSERT ON public.pf_engine_trades_history
FOR EACH ROW EXECUTE FUNCTION public.pf_block_broker_grid_manual_close();