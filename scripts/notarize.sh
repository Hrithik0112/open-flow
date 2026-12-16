#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 || "$1" != *.dmg || ! -f "$1" ]]; then
    echo "Usage: bash scripts/notarize.sh path/to/open-flow.dmg" >&2
    exit 1
fi

: "${APPLE_KEYCHAIN_PROFILE:?Set APPLE_KEYCHAIN_PROFILE to the saved notarytool credentials profile.}"
notary_args=(--keychain-profile "$APPLE_KEYCHAIN_PROFILE")
if [[ -n "${APPLE_KEYCHAIN:-}" ]]; then
    notary_args+=(--keychain "$APPLE_KEYCHAIN")
fi

xcrun notarytool submit "$1" "${notary_args[@]}" --wait
xcrun stapler staple "$1"
xcrun stapler validate "$1"
