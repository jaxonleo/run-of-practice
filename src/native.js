import { Capacitor } from '@capacitor/core'

// True inside the iOS app (Capacitor), false in any browser or installed PWA.
// Native-only behavior (no landing page, no purchase CTAs per App Store
// anti-steering rules) branches on this.
export const IS_NATIVE_APP = Capacitor.isNativePlatform()
