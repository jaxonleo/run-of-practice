#!/bin/bash
# Tests the iPhone app's no-signal queue on this Mac, without a simulator.
set -e
cd "$(dirname "$0")/.."
out="$(mktemp -d)/live-offline"
swiftc -o "$out" ios/App/Shared/LiveAPI.swift ios/App/Shared/LivePlan.swift ios/App/Shared/LiveOffline.swift ios/tests/main.swift
"$out"
