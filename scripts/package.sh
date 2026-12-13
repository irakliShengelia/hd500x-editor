#!/bin/bash
# Builds the release download: dist/HD500X-Editor-<version>.zip and its SHA-256.
#
# Without settings the app is ad-hoc signed, and other Macs ask people to approve it on first
# launch. To sign it with a Developer ID and have Apple notarize it, set:
#   DEVELOPER_ID      "Developer ID Application: Name (TEAMID)"
#   NOTARY_PROFILE    a keychain profile made with `xcrun notarytool store-credentials`, or
#   NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER   an App Store Connect API key
# SKIP_TESTS=1 skips `swift test`.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(tr -d '[:space:]' < VERSION)"
APP="build/HD500X Editor.app"
NAME="HD500X-Editor-$VERSION.zip"

[ "${SKIP_TESTS:-0}" = 1 ] || swift test
./scripts/make-app.sh >/dev/null
codesign --verify --strict --deep "$APP"

notary_auth=()
if [ -n "${NOTARY_PROFILE:-}" ]; then
    notary_auth=(--keychain-profile "$NOTARY_PROFILE")
elif [ -n "${NOTARY_KEY_PATH:-}" ]; then
    notary_auth=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
fi

mkdir -p dist
rm -f "dist/$NAME" "dist/$NAME.sha256"

if [ -n "${DEVELOPER_ID:-}" ] && [ ${#notary_auth[@]} -gt 0 ]; then
    echo "Notarizing (this usually takes a few minutes)…"
    ditto -c -k --keepParent "$APP" "dist/notarize.zip"
    xcrun notarytool submit "dist/notarize.zip" "${notary_auth[@]}" --wait \
        --output-format json > dist/notary.json || true
    rm -f "dist/notarize.zip"
    status="$(plutil -extract status raw -o - dist/notary.json 2>/dev/null || echo unknown)"
    if [ "$status" != "Accepted" ]; then
        echo "Notarization failed ($status). Details: dist/notary.json" >&2
        echo "For Apple's log: xcrun notarytool log <id> ${notary_auth[*]}" >&2
        exit 1
    fi
    rm -f dist/notary.json
    xcrun stapler staple "$APP"
    spctl --assess --type execute --verbose "$APP"
elif [ -n "${DEVELOPER_ID:-}" ]; then
    echo "warning: signed with Developer ID but not notarized (no notary credentials set)" >&2
else
    echo "note: ad-hoc signed; other Macs will ask people to approve it (see the README)" >&2
fi

ditto -c -k --sequesterRsrc --keepParent "$APP" "dist/$NAME"
(cd dist && shasum -a 256 "$NAME" > "$NAME.sha256")
echo "$PWD/dist/$NAME"
cat "dist/$NAME.sha256"
