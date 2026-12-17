// @vitest-environment node
import { beforeEach, describe, expect, it, vi } from 'vitest'
const mocks = vi.hoisted(() => ({ rpc: vi.fn(), from: vi.fn(), open: vi.fn() }))
vi.mock('@/integrations/supabase/client.server', () => ({ supabaseAdmin: { rpc: mocks.rpc, from: mocks.from } }))
vi.mock('@/lib/ctrader-trade.server', () => ({ CTraderSession: { open: mocks.open }, exactBrokerVolume: vi.fn() }))
vi.mock('@/lib/ctrader-tokens.server', () => ({ loadCopierCredentials: vi.fn() }))
import { dispatchCTraderEvents } from '@/lib/ctrader-dispatch.server'
describe('durable dispatcher safety', () => {
  beforeEach(() => vi.clearAllMocks())
  it('does not connect or send when another request owns the lease', async () => {
    mocks.rpc.mockResolvedValue({ data: false, error: null })
    expect(await dispatchCTraderEvents()).toMatchObject({ state: 'inactive_or_busy', sent: 0 })
    expect(mocks.open).not.toHaveBeenCalled()
    expect(mocks.from).not.toHaveBeenCalled()
  })
  it('does not connect when lock storage is unavailable', async () => {
    mocks.rpc.mockResolvedValue({ data: null, error: { message: 'unavailable' } })
    expect(await dispatchCTraderEvents()).toMatchObject({ state: 'storage_unavailable', sent: 0 })
    expect(mocks.open).not.toHaveBeenCalled()
  })
  it('halts on uncertainty and releases the lease without placing another order', async () => {
    mocks.rpc.mockResolvedValue({ data: true, error: null })
    const chain = { select: () => chain, eq: () => chain, single: async () => ({ data: { activated_at: '2026-12-17T21:00:00Z' }, error: null }), in: () => chain, limit: async () => ({ data: [{ id: 1 }], error: null }) }
    mocks.from.mockReturnValue(chain)
    expect(await dispatchCTraderEvents()).toMatchObject({ state: 'halted_reconciliation_required', sent: 0 })
    expect(mocks.open).not.toHaveBeenCalled()
    expect(mocks.rpc).toHaveBeenLastCalledWith('pf_ctrader_release', expect.objectContaining({ p_owner: expect.any(String) }))
  })
})
