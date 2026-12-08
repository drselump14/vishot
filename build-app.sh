#!/usr/bin/env bash
# Build Vishot.app into ./build. Set SIGN_ID to a codesigning identity to sign
# with it; otherwise ad-hoc signs with a fixed designated requirement so the
# Screen Recording permission survives rebuilds.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/Vishot.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Vishot "$APP/Contents/MacOS/Vishot"
cp Info.plist "$APP/Contents/Info.plist"
if [[ -n "${SIGN_ID:-}" ]]; then
  codesign --force --sign "$SIGN_ID" "$APP"
else
  codesign --force --sign - -r='designated => identifier "dev.local.vishot"' "$APP"
fi
echo "Built $PWD/$APP"
