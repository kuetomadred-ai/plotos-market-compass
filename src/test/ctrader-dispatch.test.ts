// @vitest-environment node
import { describe, expect, it } from 'vitest'
import { mappedCloseIsSafe, shouldSkipOpen } from '@/lib/ctrader-dispatch-policy'
import { sealTokens, unsealTokens } from '@/lib/ctrader-tokens.server'
import { CTraderSession } from '@/lib/ctrader-trade.server'
import { vi } from 'vitest'
vi.mock('@/integrations/supabase/client.server', () => ({ supabaseAdmin: {} }))

class Broker extends EventTarget {
  sent: { payloadType: number; payload?: Record<string, unknown> }[] = []
  live = false
  partial = false
  closeUnconfirmed = false
  send(raw: string) {
    const x = JSON.parse(raw) as { payloadType: number; clientMsgId: string; payload?: Record<string, unknown> }
    this.sent.push(x)
    const td = { symbolId: 10015, volume: 200 }
    const replies: Record<number, unknown> = {
      2100: { payloadType: 2101 },
      2149: { payloadType: 2150, payload: { ctidTraderAccount: [{ ctidTraderAccountId: 49894403, traderLogin: 10147665, isLive: this.live }] } },
      2102: { payloadType: 2103 },
      2106: { payloadType: 2126, payload: { executionType: this.partial ? 11 : 3, position: { positionId: 99, tradeData: td } } },
      2111: { payloadType: 2126, payload: { executionType: 3, position: { positionId: 99, positionStatus: this.closeUnconfirmed ? 1 : 2 } } },
    }
    queueMicrotask(() => {
      if (x.payloadType === 2106) this.dispatchEvent(new MessageEvent('message', { data: JSON.stringify({ clientMsgId: x.clientMsgId, payloadType: 2126, payload: { executionType: 2 } }) }))
      this.dispatchEvent(new MessageEvent('message', { data: JSON.stringify({ clientMsgId: x.clientMsgId, ...(replies[x.payloadType] as object) }) }))
    })
  }
  close() {}
}
const credentials = { clientId: 'app', clientSecret: 'secret', accessToken: 'token' }
describe('source-only reverse copy', () => {
  it('skips old events rather than replaying 508 historical events', () => {
    expect(shouldSkipOpen('2026-12-17T14:00:00Z', '2026-12-17T21:00:00Z', true, Date.parse('2026-12-17T21:00:01Z'))).toBe(true)
  })
  it('skips a source that closed within its opening transaction', () => {
    expect(shouldSkipOpen('2026-12-17T21:00:01Z', '2026-12-17T21:00:00Z', false, Date.parse('2026-12-17T21:00:02Z'))).toBe(true)
  })
  it('skips stale opens instead of inventing delayed trades', () => {
    expect(shouldSkipOpen('2026-12-17T21:00:01Z', '2026-12-17T21:00:00Z', true, Date.parse('2026-12-17T21:00:07Z'))).toBe(true)
  })
  it('allows a fresh actual source open', () => {
    expect(shouldSkipOpen('2026-12-17T21:00:01Z', '2026-12-17T21:00:00Z', true, Date.parse('2026-12-17T21:00:02Z'))).toBe(false)
  })
  it('refuses unrelated target closure', () => {
    expect(mappedCloseIsSafe(99, 100)).toBe(false)
    expect(mappedCloseIsSafe(null, 99)).toBe(false)
    expect(mappedCloseIsSafe(99, 99)).toBe(true)
  })
  it('waits for a fill and sends inverse buy as sell, without independent TP or SL', async () => {
    const broker = new Broker(), session = await CTraderSession.open(credentials, async () => broker)
    expect(await session.openMarket('source', 'buy', 200)).toBe(99)
    expect(broker.sent.find(x => x.payloadType === 2106)?.payload).toMatchObject({ tradeSide: 2, volume: 200, comment: 'source' })
    expect(broker.sent.find(x => x.payloadType === 2106)?.payload).not.toHaveProperty('takeProfit')
    await session.closePosition(99, 200)
    session.close()
  })
  it('rejects a live target before account authentication or trading', async () => {
    const broker = new Broker(); broker.live = true
    await expect(CTraderSession.open(credentials, async () => broker)).rejects.toThrow('Unexpected target')
    expect(broker.sent.map(x => x.payloadType)).toEqual([2100, 2149])
  })
  it('halts on partial execution rather than reporting success', async () => {
    const broker = new Broker(); broker.partial = true
    const session = await CTraderSession.open(credentials, async () => broker)
    await expect(session.openMarket('source', 'sell', 200)).rejects.toThrow('Incomplete')
    session.close()
  })
  it('requires confirmed full closure', async () => {
    const broker = new Broker(); broker.closeUnconfirmed = true
    const session = await CTraderSession.open(credentials, async () => broker)
    await expect(session.closePosition(99, 200)).rejects.toThrow('Close not confirmed')
    session.close()
  })
  it('encrypts rotated tokens and rejects a different encryption key', async () => {
    const value = { accessToken: 'access-for-test', refreshToken: 'refresh-for-test' }
    const cipher = await sealTokens(value, 'test-secret')
    expect(cipher).not.toContain(value.accessToken)
    expect(await unsealTokens(cipher, 'test-secret')).toEqual(value)
    await expect(unsealTokens(cipher, 'different-secret')).rejects.toThrow()
  })
})
