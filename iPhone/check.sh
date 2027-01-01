#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -D PHONE_TEST -swift-version 5 Sources/MyteamCore/{DesktopChannel,RemoteRelay,ClientError,AccountService}.swift \
    iPhone/MyteamPhone/{PhoneSession,PhoneModel,Papers}.swift iPhone/Tests/Run.swift -o "$tmp/check"
node iPhone/Tests/run.mjs "$tmp/check"
swift -swift-version 6 iPhone/Tests/Render.swift "$tmp/transcript.png"
