// Drains live_push_outbox to Apple Push Notification service: the live
// practice "Two minutes left" / "Time" alerts and the lock-screen Live
// Activity updates queued by 20261104000000_live_practice_push.sql.
//
// Kicked by pg_net (live_push_kick) from the 5-second live_session_sweep and
// from every live session change. verify_jwt is off since pg_net calls carry
// no user JWT, so the shared x-webhook-secret header guards it, as with the
// notify-* functions.
//
// Secrets: APNS_KEY_P8 (the .p8 file's contents), APNS_KEY_ID, APNS_TEAM_ID,
// and optionally APNS_BUNDLE_ID (default com.runofpractice.app). Until they
// are set, claimed rows are marked 'apns_not_configured' and nothing is sent;
// the iPhone keeps scheduling its own alerts in that case.
// APNS_HOST_OVERRIDE points every request at another host (local testing).

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const KEY_P8 = Deno.env.get('APNS_KEY_P8')
const KEY_ID = Deno.env.get('APNS_KEY_ID')
const TEAM_ID = Deno.env.get('APNS_TEAM_ID')
const BUNDLE_ID = Deno.env.get('APNS_BUNDLE_ID') || 'com.runofpractice.app'
const HOST_OVERRIDE = Deno.env.get('APNS_HOST_OVERRIDE')

// APNs provider tokens are valid for an hour and must not be refreshed more
// than every 20 minutes, so one is reused for 50.
let cachedJwt: { token: string; at: number } | null = null

function base64url(bytes: Uint8Array | string): string {
  const b = typeof bytes === 'string' ? new TextEncoder().encode(bytes) : bytes
  let s = ''
  for (const c of b) s += String.fromCharCode(c)
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

async function providerToken(): Promise<string> {
  const now = Math.floor(Date.now() / 1000)
  if (cachedJwt && now - cachedJwt.at < 50 * 60) return cachedJwt.token
  const der = Uint8Array.from(atob(KEY_P8!.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '')), (c) => c.charCodeAt(0))
  const key = await crypto.subtle.importKey('pkcs8', der, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign'])
  const unsigned = `${base64url(JSON.stringify({ alg: 'ES256', kid: KEY_ID }))}.${base64url(JSON.stringify({ iss: TEAM_ID, iat: now }))}`
  // WebCrypto returns the raw r||s signature JWS ES256 expects.
  const sig = new Uint8Array(await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, new TextEncoder().encode(unsigned)))
  cachedJwt = { token: `${unsigned}.${base64url(sig)}`, at: now }
  return cachedJwt.token
}

type Row = { id: number; push_type: 'alert' | 'liveactivity'; payload: unknown; device_token: string; environment: string }

// APNs reasons that mean this device token will never work again.
const DEAD_TOKEN = new Set(['BadDeviceToken', 'Unregistered', 'DeviceTokenNotForTopic', 'ExpiredToken'])

async function send(row: Row, jwt: string): Promise<{ ok: boolean; error?: string; dead?: boolean }> {
  const host = HOST_OVERRIDE || (row.environment === 'production' ? 'https://api.push.apple.com' : 'https://api.sandbox.push.apple.com')
  const res = await fetch(`${host}/3/device/${row.device_token}`, {
    method: 'POST',
    headers: {
      authorization: `bearer ${jwt}`,
      'apns-topic': row.push_type === 'liveactivity' ? `${BUNDLE_ID}.push-type.liveactivity` : BUNDLE_ID,
      'apns-push-type': row.push_type,
      'apns-priority': '10',
      // A cue or a lock-screen update that's a minute late is worse than none.
      'apns-expiration': String(Math.floor(Date.now() / 1000) + 60),
      'content-type': 'application/json',
    },
    body: JSON.stringify(row.payload),
  })
  if (res.ok) return { ok: true }
  let reason = `HTTP ${res.status}`
  try { reason = (await res.json()).reason || reason } catch { /* empty body */ }
  return { ok: false, error: reason, dead: res.status === 410 || DEAD_TOKEN.has(reason) }
}

Deno.serve(async (req) => {
  if (req.headers.get('x-webhook-secret') !== Deno.env.get('WEBHOOK_SECRET')) {
    return new Response('unauthorized', { status: 401 })
  }
  const supabase = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
  const configured = !!(KEY_P8 && KEY_ID && TEAM_ID)
  const started = Date.now()
  let sent = 0, failed = 0

  // Keep draining until the queue is empty (a sweep can queue a burst).
  for (let round = 0; round < 10; round++) {
    const { data: rows, error } = await supabase.rpc('live_push_claim', { p_limit: 100 })
    if (error) {
      console.error('live_push_claim failed', error)
      return new Response('claim failed', { status: 500 })
    }
    if (!rows || rows.length === 0) {
      // A cue queued a few seconds early (20261226000200): wait for its time.
      const { data: wait } = await supabase.rpc('live_push_next_wait')
      if (typeof wait !== 'number' || Date.now() - started > 20_000) break
      await new Promise((r) => setTimeout(r, Math.min(wait, 10_000) + 20))
      continue
    }
    const jwt = configured ? await providerToken() : ''
    await Promise.all((rows as Row[]).map(async (row) => {
      const result = configured ? await send(row, jwt).catch((e) => ({ ok: false, error: String(e) })) : { ok: false, error: 'apns_not_configured' }
      if (result.ok) sent++; else failed++
      await supabase.rpc('live_push_report', {
        p_id: row.id, p_ok: result.ok, p_error: result.error ?? null, p_disable_target: !!(result as { dead?: boolean }).dead,
      })
    }))
  }
  return Response.json({ sent, failed, configured })
})
