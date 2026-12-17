import { createClient, type SupabaseClient } from '@supabase/supabase-js'
import { z } from 'zod'
import { orderSchema } from './terminal-contract'

export async function handleTerminalRequest(request: Request, path: string) {
  const headers = { 'Cache-Control': 'no-store' }
  const reply = (data: unknown, status = 200) => Response.json(data, { status, headers })
  const token = request.headers.get('authorization')?.match(/^Bearer\s+(.+)$/i)?.[1]
  if (!token) return reply({ error: 'Please sign in again.' }, 401)
  const url = process.env['SUPABASE_URL'], key = process.env['SUPABASE_PUBLISHABLE_KEY']
  if (!url || !key) return reply({ error: 'Authentication unavailable' }, 503)
  const client = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: `Bearer ${token}` }, fetch: (input, init) => {
      const h = new Headers(init?.headers); h.set('apikey', key)
      if (h.get('Authorization') === `Bearer ${key}`) h.delete('Authorization')
      return fetch(input, { ...init, headers: h })
    } },
  })
  const { data: identity, error: authError } = await client.auth.getUser(token)
  if (authError || !identity.user) return reply({ error: 'Please sign in again.' }, 401)
  const userId = identity.user.id
  try {
    if (request.method === 'GET' && path === 'v1/copier/status') {
      // Only the source account's verified owner may inspect this private bridge.
      const { data: source, error } = await client.from('pf_engine_accounts').select('id').eq('id', '7388181').eq('user_id', userId).maybeSingle()
      if (error) throw error
      if (!source) return reply({ error: 'Account not found' }, 404)
      const clientId = process.env['CTRADER_CLIENT_ID']
      const clientSecret = process.env['CTRADER_CLIENT_SECRET']
      const accessToken = process.env['CTRADER_ACCESS_TOKEN']
      if (!clientId || !clientSecret || !accessToken) return reply({ connected: false, copyingActive: false, error: 'Copier credentials unavailable' }, 503)
      const { inspectCTraderConnection } = await import('./ctrader.server')
      const { supabaseAdmin } = await import('@/integrations/supabase/client.server')
      const { data: stored, error: storedError } = await supabaseAdmin.from('pf_ctrader_credentials').select('encrypted_tokens').eq('id', true).maybeSingle()
      if (storedError) throw storedError
      const { unsealTokens } = await import('./ctrader-tokens.server')
      const effectiveToken = stored ? (await unsealTokens(stored.encrypted_tokens, clientSecret)).accessToken : accessToken
      const connection = await inspectCTraderConnection({ clientId, clientSecret, accessToken: effectiveToken })
      const { data: settings } = await supabaseAdmin.from('pf_ctrader_copier_settings').select('enabled,activated_at').eq('id', true).single()
      const { count: blocked } = await supabaseAdmin.from('pf_ctrader_copy_events').select('id', { count: 'exact', head: true }).in('status', ['UNCERTAIN', 'FAILED', 'PROCESSING'])
      const { count: confirmed } = await supabaseAdmin.from('pf_ctrader_copy_events').select('id', { count: 'exact', head: true }).eq('status', 'DONE').eq('kind', 'OPEN')
      return reply({ ...connection, dispatchEnabled: settings?.enabled === true && !!settings.activated_at, copyingActive: settings?.enabled === true && !!settings.activated_at && blocked === 0 && (confirmed ?? 0) > 0, confirmedOpens: confirmed ?? 0, blockedEvents: blocked, executionMode: 'request-scoped', latencyGuaranteed: false, blockers: ['published_execution_verification', 'durable_low_latency_connection'] })
    }
    if (request.method === 'GET' && path === 'v1/accounts') {
      const { data, error } = await client.from('pf_engine_accounts').select('*').eq('user_id', userId).order('id')
      if (error) throw error
      return reply({ accounts: data ?? [] })
    }
    const state = path.match(/^v1\/accounts\/([A-Za-z0-9_-]{1,80})\/state$/)
    if (request.method === 'GET' && state) {
      const { data: account, error } = await client.from('pf_engine_accounts').select('*').eq('id', state[1]).eq('user_id', userId).maybeSingle()
      if (error) throw error
      if (!account) return reply({ error: 'Account not found' }, 404)
      const tables = ['pf_engine_positions', 'pf_engine_orders', 'pf_engine_ledger', 'pf_engine_trades_history']
      const results = await Promise.all(tables.map(table => client.from(table).select('*').eq('account_id', account.id).eq('user_id', userId).order(table === 'pf_engine_positions' ? 'opened_at' : table === 'pf_engine_trades_history' ? 'closed_at' : 'created_at', { ascending: false }).limit(500)))
      const failed = results.find(r => r.error); if (failed?.error) throw failed.error
      return reply({ account, positions: results[0]?.data ?? [], orders: results[1]?.data ?? [], ledger: results[2]?.data ?? [], history: results[3]?.data ?? [] })
    }
    if (request.method !== 'POST') return reply({ error: 'Not found' }, 404)
    if (Number(request.headers.get('content-length') ?? 0) > 16384) return reply({ error: 'Request too large' }, 413)
    const text = await request.text()
    if (text.length > 16384) return reply({ error: 'Request too large' }, 413)
    const body: unknown = JSON.parse(text || '{}')
    if (path === 'v1/bot/range') {
      const x = z.object({
        botId: z.string().uuid(),
        rangeHigh: z.number().finite().positive(),
        rangeLow: z.number().finite().nonnegative(),
      }).strict().parse(body)
      if (x.rangeHigh <= x.rangeLow) return reply({ error: 'rangeHigh must be greater than rangeLow' }, 400)
      const { supabaseAdmin } = await import('@/integrations/supabase/client.server')
      const { data, error } = await (supabaseAdmin as SupabaseClient).rpc('pf_engine_update_bot_range', {
        p_user_id: userId,
        p_bot_id: x.botId,
        p_high: x.rangeHigh,
        p_low: x.rangeLow,
      })
      if (error) return reply({ error: error.code === 'P0002' ? 'Bot not found' : error.message }, error.code === 'P0002' ? 404 : 400)
      return reply({ ok: data === true, botId: x.botId, rangeHigh: x.rangeHigh, rangeLow: x.rangeLow })
    }
    if (path === 'v1/risk/reconcile' || path === 'v1/risk/check') {
      z.object({}).strict().parse(body)
      const { data: positions, error } = await client.from('pf_engine_positions').select('symbol').eq('user_id', userId).eq('status', 'OPEN')
      if (error) throw error
      const { reconcileEngineProtection, refreshEngineQuotes } = await import('./engine-quotes.server')
      const reconciliation = path === 'v1/risk/reconcile' ? await reconcileEngineProtection([...new Set((positions ?? []).map(p => p.symbol))]) : undefined
      const quotes = await refreshEngineQuotes()
      return reply({ ...quotes, reconciliation })
    }
    let rpc: string, args: Record<string, unknown>
    if (path === 'v1/orders') {
      const x = orderSchema.parse(body)
      rpc = 'pf_engine_place_order'
      args = { p_user_id: userId, p_account_id: x.accountId, p_request_id: x.requestId, p_symbol: x.symbol, p_side: x.side, p_order_type: x.type, p_lots: x.lots, p_trigger: x.price ?? null, p_sl: x.stopLoss ?? null, p_tp: x.takeProfit ?? null }
    } else {
      const m = path.match(/^v1\/(positions|orders)\/([^/]+)\/(close|close-partial|protection|cancel|modify)$/)
      if (!m) return reply({ error: 'Not found' }, 404)
      const id = z.string().uuid().parse(m[2])
      const protection = z.object({ stopLoss: z.number().positive().nullable(), takeProfit: z.number().positive().nullable() }).strict()
      args = { p_user_id: userId }
      if (m[1] === 'positions') {
        args['p_position_id'] = id
        if (m[3] === 'close' || m[3] === 'close-partial') {
          const x = z.object({ requestId: z.string().uuid(), ...(m[3] === 'close-partial' ? { lots: z.number().min(0.01).max(99.99) } : {}) }).strict().parse(body)
          args['p_request_id'] = x.requestId
          rpc = m[3] === 'close' ? 'pf_engine_close_position' : 'pf_engine_close_partial'
          if ('lots' in x) args['p_close_lots'] = x.lots
        } else if (m[3] === 'protection') {
          const x = protection.parse(body); rpc = 'pf_engine_modify_position'; args['p_sl'] = x.stopLoss; args['p_tp'] = x.takeProfit
        } else return reply({ error: 'Not found' }, 404)
      } else {
        args['p_order_id'] = id
        if (m[3] === 'cancel') { z.object({}).strict().parse(body); rpc = 'pf_engine_cancel_order' }
        else if (m[3] === 'modify') {
          const x = protection.extend({ price: z.number().positive() }).parse(body)
          rpc = 'pf_engine_modify_order'; args['p_trigger'] = x.price; args['p_sl'] = x.stopLoss; args['p_tp'] = x.takeProfit
        } else return reply({ error: 'Not found' }, 404)
      }
    }
    // Broker hedged-grid accounts close only by target, full stop-out or session end.
    if (args['p_position_id']) {
      const { supabaseAdmin } = await import('@/integrations/supabase/client.server')
      const admin = supabaseAdmin as SupabaseClient
      const { data: pos } = await admin.from('pf_engine_positions').select('account_id').eq('id', args['p_position_id'] as string).eq('user_id', userId).maybeSingle()
      if (pos) {
        const { data: grid } = await admin.from('pf_engine_open_grid').select('account_id').eq('account_id', pos.account_id).eq('profile', 'BROKER_HEDGE').maybeSingle()
        if (grid) return reply({ error: 'Manual close is disabled for this bot account' }, 409)
      }
    }
    // Identity is verified above; engine RPCs enforce ownership atomically using p_user_id.
    // Order execution cannot depend on whether the minute monitor just ran.
    const { refreshEngineQuotes } = await import('./engine-quotes.server')
    await refreshEngineQuotes()
    const { supabaseAdmin } = await import('@/integrations/supabase/client.server')
    const { data, error } = await (supabaseAdmin as SupabaseClient).rpc(rpc, args)
    if (error) return reply({ error: error.message }, error.code === '42501' ? 403 : error.code === 'P0002' ? 404 : error.code === '55000' ? 409 : 400)
    const { dispatchCTraderEvents } = await import('./ctrader-dispatch.server')
    await dispatchCTraderEvents()
    return reply(data)
  } catch (e) {
    if (e instanceof z.ZodError || e instanceof SyntaxError) return reply({ error: 'Invalid request' }, 400)
    return reply({ error: 'Trading state unavailable' }, 503)
  }
}
