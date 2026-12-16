#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

: "${APPLE_KEYCHAIN_PROFILE:?Set APPLE_KEYCHAIN_PROFILE to the saved notarytool credentials profile.}"
pnpm package:mac -c.forceCodeSigning=true

APP="$ROOT/apps/desktop/release/mac-arm64/open-flow.app"
VERSION="$(node -p "require('./apps/desktop/package.json').version")"
DMG="$ROOT/apps/desktop/release/open-flow-$VERSION-arm64.dmg"
codesign --verify --deep --strict "$APP"
xcrun stapler validate "$APP"
node scripts/check-mac-package.mjs "$APP"
bash scripts/notarize.sh "$DMG"
