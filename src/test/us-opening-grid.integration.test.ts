// @vitest-environment node
import { describe, expect, it } from 'vitest'
import { supabaseAdmin as db } from '../integrations/supabase/client.server'

const account = 'opening-grid-test'
const symbol = 'OPEN_GRID_TEST'
const user = '00000000-0000-4000-8000-000000000081'
const bot = '00000000-0000-4000-8000-000000000082'
function checked<T>(result: { data: T; error: unknown }): T {
  if (result.error) throw result.error
  return result.data
}
const available = Boolean(process.env['SUPABASE_URL'] && process.env['SUPABASE_SERVICE_ROLE_KEY'])

describe.skipIf(!available)('opening grid database rules (isolated paper fixtures)', () => {
  async function cleanup() {
    checked(await db.from('pf_engine_ledger').delete().eq('account_id', account))
    checked(await db.from('pf_engine_trades_history').delete().eq('account_id', account))
    checked(await db.from('pf_engine_positions').delete().eq('account_id', account))
    checked(await db.from('pf_engine_orders').delete().eq('account_id', account))
    checked(await db.from('pf_engine_open_grid').delete().eq('account_id', account))
    checked(await db.from('pf_engine_bots').delete().eq('account_id', account))
    checked(await db.from('pf_engine_accounts').delete().eq('id', account))
    checked(await db.from('pf_engine_quotes').delete().eq('symbol', symbol))
    checked(await db.from('pf_engine_instruments').delete().eq('symbol', symbol))
  }
  async function fixture(run: () => Promise<void>) {
    await cleanup()
    try {
      checked(await db.from('pf_engine_instruments').insert({ symbol,tick_size:0.01,tick_value:0.01,contract_size:1 }))
      checked(await db.from('pf_engine_accounts').insert({ id:account,user_id:user,initial_balance:1000,balance:1000,leverage:3000 }))
      checked(await db.from('pf_engine_bots').insert({ id:bot,user_id:user,account_id:account,symbol,mode:'us_open_grid',lots:10,step:20,target:20 }))
      checked(await db.from('pf_engine_open_grid').insert({ bot_id:bot,user_id:user,account_id:account,end_action:'KEEP',refill_amount:0,approved:true }))
      await quote(1000)
      await run()
    } finally { await cleanup() }
  }
  async function quote(mid: number) {
    const now = new Date().toISOString()
    checked(await db.from('pf_engine_quotes').upsert({ symbol,bid:mid-0.5,ask:mid+0.5,received_at:now,quote_at:now }))
  }
  async function step(time = '2026-11-25T14:25:00Z') {
    checked(await db.rpc('pf_engine_open_grid_step', { p_now:time }))
  }
  async function positions() {
    return checked(await db.from('pf_engine_positions').select('side,lots,entry_price,take_profit,stop_loss,grid_price').eq('grid_bot_id',bot).eq('status','OPEN').order('side')) ?? []
  }
  it('uses 09:30 New York opening in winter and summer', async () => {
    expect(checked(await db.rpc('pf_us_cash_open',{p_day:'2026-11-25'}))).toBe('2026-11-25T14:30:00+00:00')
    expect(checked(await db.rpc('pf_us_cash_open',{p_day:'2026-07-08'}))).toBe('2026-07-08T13:30:00+00:00')
  })
  it('does not trade on Thanksgiving or weekends', async () => {
    await fixture(async () => {
      await step('2026-11-26T14:25Z')
      await step('2026-11-28T14:25Z')
      expect(await positions()).toHaveLength(0)
    })
  })
  it('starts five minutes before opening, not earlier', async () => {
    await fixture(async () => {
      await step('2026-11-25T14:24:59Z')
      expect(await positions()).toHaveLength(0)
      await step()
      expect(await positions()).toHaveLength(2)
    })
  })
  it('stops new entries exactly one hour after opening', async () => {
    await fixture(async () => {
      await step('2026-11-25T15:30Z')
      expect(await positions()).toHaveLength(0)
    })
  })
  it('opens one buy and one sell, each with a 20-point target and no stop', async () => {
    await fixture(async () => {
      await step()
      expect(await positions()).toEqual([
        {side:'buy',lots:10,entry_price:1000,take_profit:1020,stop_loss:null,grid_price:1000},
        {side:'sell',lots:10,entry_price:1000,take_profit:980,stop_loss:null,grid_price:1000},
      ])
    })
  })
  it('scales to 20 lots per trade at a $2,000 balance', async () => {
    await fixture(async () => {
      checked(await db.from('pf_engine_accounts').update({balance:2000}).eq('id',account))
      await step()
      expect((await positions()).map(p=>p.lots)).toEqual([20,20])
    })
  })
  it('does not duplicate positions on repeated quotes or oscillation at the same level', async () => {
    await fixture(async () => {
      await step()
      for (const mid of [1000,1000.2,999.8,1000,1000.2,999.8,1000]) {
        await quote(mid)
        await step()
      }
      expect(await positions()).toHaveLength(2)
    })
  })
  it('creates the next pair only after crossing 20 points', async () => {
    await fixture(async () => {
      await step()
      await quote(1019.99)
      await step()
      expect(await positions()).toHaveLength(2)
      await quote(1020)
      await step()
      expect(await positions()).toHaveLength(4)
    })
  })
  it('replaces only the closed side on a return to the level', async () => {
    await fixture(async () => {
      await step()
      checked(await db.rpc('pf_engine_process_tick',{p_symbol:symbol,p_bid:1019.5,p_ask:1020.5,p_quote_at:new Date().toISOString()}))
      await step()
      checked(await db.rpc('pf_engine_process_tick',{p_symbol:symbol,p_bid:999.5,p_ask:1000.5,p_quote_at:new Date().toISOString()}))
      await step()
      expect((await positions()).filter(p=>p.grid_price===1000).map(p=>p.side)).toEqual(['buy','sell'])
    })
  })
  it('closes all remaining positions at 10:30 New York when CLOSE is selected', async () => {
    await fixture(async () => {
      await step()
      expect(await positions()).toHaveLength(2)
      checked(await db.from('pf_engine_open_grid').update({end_action:'CLOSE'}).eq('bot_id',bot))
      await step('2026-11-25T15:30Z')
      expect(await positions()).toHaveLength(0)
      const history=checked(await db.from('pf_engine_trades_history').select('id').eq('account_id',account))
      expect(history).toHaveLength(2)
    })
  })
  it('refills the new account to exactly $1,000 rather than the old $10 setting', async () => {
    await fixture(async () => {
      checked(await db.from('pf_engine_open_grid').update({refill_amount:1000}).eq('bot_id',bot))
      checked(await db.from('pf_engine_accounts').update({balance:0}).eq('id',account))
      const row=checked(await db.from('pf_engine_accounts').select('balance,initial_balance').eq('id',account).single())
      expect(row).toEqual({balance:1000,initial_balance:1000})
      const ledger=checked(await db.from('pf_engine_ledger').select('amount,details').eq('account_id',account).eq('event','RULE_EVENT'))
      expect(ledger).toEqual([{amount:1000,details:{result:'DEMO_REFILL'}}])
    })
  })
})
