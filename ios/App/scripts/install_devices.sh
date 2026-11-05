#!/bin/zsh
# Build the Debug (staging) app for Jax's iPhone and Apple Watch and install
# both. Run from a terminal signed in to Xcode (uses the keychain).
# -allowProvisioningUpdates regenerates profiles when entitlements change
# (e.g. HealthKit); the first watch build can fail on a profile-download
# race, so it's retried once.
set -u
cd "$(dirname "$0")/.."
PHONE=00008160-001A550C02C00036
WATCH=00008310-00171CD23ED2601E
FLAGS=(-project App.xcodeproj -configuration Debug -derivedDataPath build-device -allowProvisioningUpdates -allowProvisioningDeviceRegistration)

build() { xcodebuild "${FLAGS[@]}" "$@" build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"; return ${pipestatus[1]}; }

echo "== Watch profile/build"
build -scheme LivePracticeWatch -destination "id=$WATCH" || { echo "(retrying watch build)"; build -scheme LivePracticeWatch -destination "id=$WATCH" || exit 1; }
echo "== iPhone build"
build -scheme App -destination "id=$PHONE" || exit 1

APP=build-device/Build/Products/Debug-iphoneos/App.app
echo "== Install on iPhone"
xcrun devicectl device install app --device "$PHONE" "$APP" 2>&1 | tail -3 || exit 1
echo "== Install on Apple Watch"
xcrun devicectl device install app --device "$WATCH" "$APP/Watch/LivePracticeWatch.app" 2>&1 | tail -3 || exit 1
echo "== DONE"
