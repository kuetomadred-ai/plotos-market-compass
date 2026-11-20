CREATE OR REPLACE FUNCTION public.pf_engine_dual_grid_step() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE b record; q record; a record; v_mid numeric; v_lvl numeric; v_lots numeric; n int := 0;
BEGIN
  FOR b IN SELECT * FROM pf_engine_bots WHERE active AND mode = 'dual_grid' FOR UPDATE SKIP LOCKED LOOP
    BEGIN
      SELECT bid, ask INTO q FROM pf_engine_quotes WHERE symbol = b.symbol;
      SELECT * INTO a FROM pf_engine_accounts WHERE id = b.account_id AND status = 'ACTIVE';
      IF q IS NULL OR a IS NULL THEN CONTINUE; END IF;
      v_mid := (q.bid + q.ask) / 2;
      v_lvl := round(v_mid / b.step) * b.step;
      IF b.last_entry IS NOT NULL AND v_lvl = b.last_entry THEN CONTINUE; END IF;
      v_lots := greatest(1, floor(a.balance / 1000)) * b.lot_per_thousand;
      PERFORM pf_engine_place_order(b.user_id, b.account_id, gen_random_uuid(), b.symbol, 'buy',  'MARKET', v_lots, NULL, NULL, q.ask + b.target);
      PERFORM pf_engine_place_order(b.user_id, b.account_id, gen_random_uuid(), b.symbol, 'sell', 'MARKET', v_lots, NULL, NULL, q.bid - b.target);
      UPDATE pf_engine_bots SET last_entry = v_lvl, cycle = cycle + 1,
        last_action = format('GRID %s: BUY+SELL %s lots, TP ±%s', v_lvl, v_lots, b.target), updated_at = now()
      WHERE id = b.id;
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      UPDATE pf_engine_bots SET last_action = 'ERROR: ' || SQLERRM, updated_at = now() WHERE id = b.id;
    END;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.pf_engine_dual_grid_step() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.pf_engine_dual_grid_on_quote() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF pg_trigger_depth() < 2 THEN PERFORM public.pf_engine_dual_grid_step(); END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS pf_engine_dual_grid_on_quote ON public.pf_engine_quotes;
CREATE TRIGGER pf_engine_dual_grid_on_quote AFTER INSERT OR UPDATE ON public.pf_engine_quotes FOR EACH STATEMENT EXECUTE FUNCTION public.pf_engine_dual_grid_on_quote();

CREATE OR REPLACE FUNCTION public.pf_engine_dual_grid_reset() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.program = 'PAPER' AND OLD.balance <> 1000 AND NEW.balance = 1000 AND NEW.initial_balance = 1000 THEN
    UPDATE pf_engine_bots SET last_entry = NULL, last_action = 'MARGIN CALL -> REFILL 1000$, restart' WHERE account_id = NEW.id AND mode = 'dual_grid';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS pf_engine_dual_grid_reset ON public.pf_engine_accounts;
CREATE TRIGGER pf_engine_dual_grid_reset AFTER UPDATE ON public.pf_engine_accounts FOR EACH ROW EXECUTE FUNCTION public.pf_engine_dual_grid_reset();