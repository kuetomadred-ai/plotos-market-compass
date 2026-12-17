import { supabaseAdmin } from '@/integrations/supabase/client.server'
import { CTraderSession, exactBrokerVolume } from './ctrader-trade.server'
import { loadCopierCredentials } from './ctrader-tokens.server'
import { copierSourceAccount } from './ctrader-contract'
import { shouldSkipOpen, mappedCloseIsSafe } from './ctrader-dispatch-policy'

/** Request-scoped only: no detached jobs or assumption of cross-request sockets. */
export async function dispatchCTraderEvents() {
  const owner = crypto.randomUUID()
  const { data: locked, error: lockError } = await supabaseAdmin.rpc('pf_ctrader_acquire', { p_owner: owner })
  if (lockError) return { state: 'storage_unavailable', sent: 0 }
  if (!locked) return { state: 'inactive_or_busy', sent: 0 }
  let session: CTraderSession | undefined
  let sent = 0
  const started = Date.now()
  try {
    const { data: settings, error: settingsError } = await supabaseAdmin.from('pf_ctrader_copier_settings').select('activated_at').eq('id', true).single()
    if (settingsError || !settings.activated_at) throw new Error('Activation unavailable')
    const { data: blocked, error: blockedError } = await supabaseAdmin.from('pf_ctrader_copy_events').select('id').in('status', ['UNCERTAIN', 'FAILED']).limit(1)
    if (blockedError) throw new Error('Queue unavailable')
    if (blocked?.length) return { state: 'halted_reconciliation_required', sent }
    const { data: events, error } = await supabaseAdmin.from('pf_ctrader_copy_events').select('*').eq('status', 'PENDING').order('id').limit(32)
    if (error) throw new Error('Queue unavailable')
    if (!events?.length) return { state: 'idle', sent }
    const { data: source, error: sourceError } = await supabaseAdmin.from('pf_engine_accounts').select('user_id').eq('id', copierSourceAccount).single()
    if (sourceError) throw new Error('Source owner unavailable')
    session = await CTraderSession.open(await loadCopierCredentials())
    const spec = await session.specification()
    const targets = await session.reconcile()
    for (const event of events) {
      if (Date.now() - started > 20000) break
      if (event.user_id !== source.user_id || !['buy', 'sell'].includes(event.side)) throw new Error('Unexpected source event')
      const { data: claim, error: claimError } = await supabaseAdmin.rpc('pf_ctrader_claim', { p_owner: owner, p_id: event.id })
      if (claimError || !claim) break
      const before = Date.now()
      try {
        let targetId: number | null = null
        let skip = false
        if (event.kind === 'OPEN') {
          const { data: position, error: positionError } = await supabaseAdmin.from('pf_engine_positions').select('status,account_id,user_id,symbol').eq('id', event.source_position_id).maybeSingle()
          if (positionError) throw new Error('Source state unavailable')
          if (position && (position.account_id !== copierSourceAccount || position.user_id !== source.user_id || position.symbol !== 'US30')) throw new Error('Unexpected source position')
          // Reconciliation can recover a fill; absence after uncertainty never triggers a retry.
          if (targets.has(event.source_position_id)) throw new Error('Unrecorded target already exists; reconciliation required')
          skip = shouldSkipOpen(event.created_at, settings.activated_at, position?.status === 'OPEN', Date.now())
          if (!skip) {
            const volume = exactBrokerVolume(Number(event.lots), spec)
            targetId = await session.openMarket(event.source_position_id, event.side as 'buy' | 'sell', volume)
            targets.set(event.source_position_id, { positionId: targetId, volume })
            sent++
          }
        } else {
          const { data: open, error: openError } = await supabaseAdmin.from('pf_ctrader_copy_events').select('status,ctrader_position_id').eq('source_position_id', event.source_position_id).eq('kind', 'OPEN').single()
          if (openError) throw new Error('Source mapping unavailable')
          if (open.status === 'SKIPPED') skip = true
          else if (open.status !== 'DONE' || !open.ctrader_position_id) throw new Error('Open not confirmed; close halted')
          else {
            targetId = open.ctrader_position_id
            const target = targets.get(event.source_position_id)
            if (target) {
              if (!mappedCloseIsSafe(targetId, target.positionId)) throw new Error('Target mapping mismatch')
              await session.closePosition(target.positionId, target.volume)
              targets.delete(event.source_position_id)
              sent++
            }
          }
        }
        const { error: saveError } = await supabaseAdmin.from('pf_ctrader_copy_events').update({ status: skip ? 'SKIPPED' : 'DONE', ctrader_position_id: targetId, latency_ms: Date.now() - before, processed_at: new Date().toISOString(), error: skip ? 'Historical, closed or stale source; not replayed' : null }).eq('id', event.id).eq('status', 'PROCESSING')
        if (saveError) throw new Error('Execution persistence unavailable')
      } catch {
        await supabaseAdmin.from('pf_ctrader_copy_events').update({ status: 'UNCERTAIN', error: 'Dispatch interrupted or unconfirmed; reconcile before resuming', processed_at: new Date().toISOString() }).eq('id', event.id)
        return { state: 'halted_reconciliation_required', sent }
      }
    }
    return { state: 'processed', sent }
  } catch {
    return { state: 'connection_or_storage_unavailable', sent }
  } finally {
    session?.close()
    await supabaseAdmin.rpc('pf_ctrader_release', { p_owner: owner })
  }
}
