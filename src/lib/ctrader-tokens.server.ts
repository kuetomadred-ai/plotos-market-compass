import { z } from 'zod'
import { supabaseAdmin } from '@/integrations/supabase/client.server'
import type { CopierCredentials } from './ctrader-trade.server'

const tokenSchema = z.object({ accessToken: z.string().min(1), refreshToken: z.string().min(1) })
async function encryptionKey(secret: string) {
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(secret))
  return crypto.subtle.importKey('raw', hash, 'AES-GCM', false, ['encrypt', 'decrypt'])
}
export async function sealTokens(value: unknown, secret: string) {
  const iv = crypto.getRandomValues(new Uint8Array(12))
  const cipher = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, await encryptionKey(secret), new TextEncoder().encode(JSON.stringify(tokenSchema.parse(value))))
  return JSON.stringify({ iv: Array.from(iv), cipher: Array.from(new Uint8Array(cipher)) })
}
export async function unsealTokens(value: string, secret: string) {
  const x = z.object({ iv: z.array(z.number()), cipher: z.array(z.number()) }).parse(JSON.parse(value))
  const plain = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: new Uint8Array(x.iv) }, await encryptionKey(secret), new Uint8Array(x.cipher))
  return tokenSchema.parse(JSON.parse(new TextDecoder().decode(plain)))
}
/** Called only while holding the persistent dispatcher lease. Never log token replies. */
export async function loadCopierCredentials(): Promise<CopierCredentials> {
  const clientId = process.env['CTRADER_CLIENT_ID'], clientSecret = process.env['CTRADER_CLIENT_SECRET']
  if (!clientId || !clientSecret) throw new Error('Copier credentials unavailable')
  const { data, error } = await supabaseAdmin.from('pf_ctrader_credentials').select('*').eq('id', true).maybeSingle()
  if (error) throw new Error('Token storage unavailable')
  let tokens = data ? await unsealTokens(data.encrypted_tokens, clientSecret) : tokenSchema.parse({ accessToken: process.env['CTRADER_ACCESS_TOKEN'], refreshToken: process.env['CTRADER_REFRESH_TOKEN'] })
  if (!data || Date.parse(data.expires_at) < Date.now() + 300000) {
    const params = new URLSearchParams({ grant_type: 'refresh_token', refresh_token: tokens.refreshToken, client_id: clientId, client_secret: clientSecret })
    const response = await fetch(`https://openapi.ctrader.com/apps/token?${params}`, { signal: AbortSignal.timeout(8000) })
    if (!response.ok) throw new Error('Token renewal rejected')
    const renewed = z.object({ accessToken: z.string().min(1), refreshToken: z.string().min(1), expiresIn: z.coerce.number().positive() }).safeParse(await response.json())
    if (!renewed.success) throw new Error('Token renewal rejected; new authorization required')
    tokens = tokenSchema.parse(renewed.data)
    const { error: saveError } = await supabaseAdmin.from('pf_ctrader_credentials').upsert({ id: true, encrypted_tokens: await sealTokens(tokens, clientSecret), expires_at: new Date(Date.now() + renewed.data.expiresIn * 1000).toISOString(), updated_at: new Date().toISOString() })
    if (saveError) throw new Error('Token rotation persistence failed; new authorization required')
  }
  return { clientId, clientSecret, accessToken: tokens.accessToken }
}
