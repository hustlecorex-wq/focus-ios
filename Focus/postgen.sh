#!/usr/bin/env bash
# Runs on the CI runner after `xcodegen generate` wrote App/Info.plist (see scripts/ci-build.sh).
# Bakes the free Gemini key into the app from the GEMINI_API_KEY Actions secret. The value never
# touches git; it lives in the repo's Actions secrets and in the built app only.
#
# A missing secret writes nothing: the app then says it has no AI key and checks nothing.
set -euo pipefail

PLIST="App/Info.plist"
[ -f "$PLIST" ] || { echo "postgen: $PLIST not found"; exit 1; }

if [ -z "${GEMINI_API_KEY:-}" ]; then
  echo "postgen: GEMINI_API_KEY not set, the app will check nothing"
  exit 0
fi
plutil -replace FXGeminiKey -string "$GEMINI_API_KEY" "$PLIST"
echo "postgen: FXGeminiKey written"
