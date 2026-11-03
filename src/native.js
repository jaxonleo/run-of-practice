import { Capacitor, registerPlugin } from '@capacitor/core'
import { supabase, SUPABASE_URL, SUPABASE_ANON_KEY } from './supabase.js'

// True inside the iOS app (Capacitor), false in any browser or installed PWA.
// Native-only behavior (no landing page, no purchase CTAs per App Store
// anti-steering rules, the native live screen) branches on this.
export const IS_NATIVE_APP = Capacitor.isNativePlatform()

// ios/App/App/LivePractice/LivePracticePlugin.swift
const LivePractice = registerPlugin('LivePractice')

// Opens the native live practice screen over the web live screen. The web
// app stays the owner of the sign-in: the native screen gets the current
// access token now and every refreshed one after, and never uses the refresh
// token itself (supabase-js rotates it, so two holders would sign each other
// out). onClose(reason) fires when the native screen closes ('closed' when
// the coach asked for the full web controls, 'ended' when the practice
// finished). Returns a function that closes it from the web side.
export async function openNativeLivePractice({ sessionId, practiceId, userId, teamName, onClose }) {
  const { data: { session } } = await supabase.auth.getSession()
  if (!session) return null
  const { data: auth } = supabase.auth.onAuthStateChange((_event, s) => {
    if (s) LivePractice.updateToken({ accessToken: s.access_token })
  })
  const closed = await LivePractice.addListener('closed', ({ reason }) => {
    cleanup()
    if (onClose) onClose(reason)
  })
  function cleanup() {
    auth.subscription.unsubscribe()
    closed.remove()
  }
  await LivePractice.open({
    supabaseUrl: SUPABASE_URL, anonKey: SUPABASE_ANON_KEY, accessToken: session.access_token,
    userId, sessionId, practiceId, teamName,
  })
  return () => {
    cleanup()
    LivePractice.close()
  }
}
