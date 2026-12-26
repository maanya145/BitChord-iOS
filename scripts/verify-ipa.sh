#!/bin/bash
# Check a sideload IPA the way a sideloader will read it: the signature verifies, and the app and
# each extension carry the app-group entitlement (the sideloader remaps it; without it the widget
# and share extension can't see the app's data). Prints the signature and entitlements for the log.
#   scripts/verify-ipa.sh build/BitChord-<version>-<build>.ipa
set -euo pipefail
IPA=${1:?usage: verify-ipa.sh <ipa>}
[ -f "$IPA" ] || { echo "no IPA at $IPA" >&2; exit 1; }

DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT
ditto -x -k "$IPA" "$DIR"
APP="$DIR/Payload/BitChord.app"
[ -d "$APP" ] || { echo "$IPA has no Payload/BitChord.app" >&2; exit 1; }

# --deep covers the extensions and frameworks; --strict rejects a bundle changed after signing.
codesign --verify --deep --strict --verbose=2 "$APP"

# Check the packaged values after Xcode expansion, including command-line overrides.
CLIENT_ID=$(plutil -extract GOOGLE_DRIVE_CLIENT_ID raw -o - "$APP/Info.plist" 2>/dev/null || true)
if [[ -n "$CLIENT_ID" ]]; then
  if [[ ! "$CLIENT_ID" =~ ^[0-9]+-[a-zA-Z0-9_-]+\.apps\.googleusercontent\.com$ ]]; then
    echo "Missing or invalid GOOGLE_DRIVE_CLIENT_ID. Configure the iOS client in Local.xcconfig." >&2
    exit 1
  fi
  CALLBACK="com.googleusercontent.apps.${CLIENT_ID%.apps.googleusercontent.com}"
  if ! /usr/libexec/PlistBuddy -c "Print CFBundleURLTypes" "$APP/Info.plist" |
    awk -v scheme="$CALLBACK" '$1 == "CFBundleURLSchemes" { inList=1 } /}/ { inList=0 } inList && $1 == scheme { found=1 } END { exit !found }'; then
    echo "GOOGLE_DRIVE_CALLBACK_SCHEME must match the iOS client's REVERSED_CLIENT_ID." >&2
    exit 1
  fi
  echo "Google Drive client and callback match."
fi
for b in "$APP" "$APP"/PlugIns/*.appex; do
  echo "== $(basename "$b")"
  codesign -dv "$b" 2>&1 | grep -E '^(Identifier|Signature|Format)=' || true
  ENT=$(codesign -d --entitlements :- "$b" 2>/dev/null)
  echo "$ENT"
  grep -q "group.com.music.bitchord" <<<"$ENT" \
    || { echo "$(basename "$b") lacks the app-group entitlement" >&2; exit 1; }
done
