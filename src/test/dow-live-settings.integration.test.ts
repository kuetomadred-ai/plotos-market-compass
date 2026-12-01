// @vitest-environment node
import postgres from 'postgres';
import { afterAll, describe, expect, it } from 'vitest';

const connection = process.env['SUPABASE_DB_URL'];
const db = connection ? postgres(connection, { max: 1 }) : null;

describe.skipIf(!db)('requested Dow account settings (read-only live verification)', () => {
  afterAll(async () => { await db?.end(); });

  async function settings() {
    if (!db) throw new Error('Test database missing');
    const rows = await db`
      select b.lots,b.dynamic_lot_enabled,b.step,b.target,s.end_action,
        s.start_offset_minutes,s.end_offset_minutes,s.equity_target,s.max_drawdown_money
      from public.pf_engine_bots b join public.pf_engine_open_grid s on s.bot_id=b.id
      where b.account_id='7388181' and b.mode='broker_hedge_grid'`;
    const row = rows[0];
    if (!row) throw new Error('Requested Dow bot missing');
    return row;
  }

  it('uses 2 fixed lots per new position', async () => {
    const row = await settings();
    expect(Number(row['lots'])).toBe(2);
    expect(row['dynamic_lot_enabled']).toBe(false);
  });

  it('retains a 20-price-point step and per-position target', async () => {
    const row = await settings();
    expect(Number(row['step'])).toBe(20);
    expect(Number(row['target'])).toBe(20);
  });

  it('closes at session end, from five minutes before to sixty minutes after opening', async () => {
    const row = await settings();
    expect(row['end_action']).toBe('CLOSE');
    expect(row['start_offset_minutes']).toBe(-5);
    expect(row['end_offset_minutes']).toBe(60);
  });

  it('disables account-profit and partial-drawdown automatic exits', async () => {
    const row = await settings();
    expect(Number(row['equity_target'])).toBe(0);
    expect(Number(row['max_drawdown_money'])).toBe(0);
  });

  it('settles recorded broker TP trades at their exact configured price', async () => {
    if (!db) throw new Error('Test database missing');
    const rows = await db`
      select count(*)::int as checked,
        count(*) filter (where h.exit_price<>p.take_profit or
          abs(p.take_profit-p.entry_price)<>20)::int as violations
      from public.pf_engine_trades_history h
      join public.pf_engine_positions p on p.id=h.position_id
      where h.account_id='7388181' and h.close_reason='TP'
        and p.grid_bot_id='71db88aa-8039-4aa9-952d-53215b9fd087'`;
    expect(Number(rows[0]?.['checked'])).toBeGreaterThan(0);
    expect(Number(rows[0]?.['violations'])).toBe(0);
  });
});