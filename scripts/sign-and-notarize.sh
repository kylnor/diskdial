#!/bin/bash
# Sign, notarize, staple, and package a universal macOS release of Sweepward.
# Run through scripts/gui_run.sh over SSH so the login keychain is unlocked.
#
# Required environment variables:
#   SWEEPWARD_SIGN_IDENTITY   Developer ID Application signing identity (SHA-1 or common name)
#   SWEEPWARD_NOTARY_PROFILE  Keychain profile configured via `xcrun notarytool store-credentials`
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="${SWEEPWARD_SIGN_IDENTITY:?Set SWEEPWARD_SIGN_IDENTITY to your Developer ID Application signing identity}"
PROFILE="${SWEEPWARD_NOTARY_PROFILE:?Set SWEEPWARD_NOTARY_PROFILE to your notarytool keychain profile}"
VERSION="${SWEEPWARD_VERSION:-$(awk -F' = ' '/MARKETING_VERSION =/{gsub(/;/,"",$2); print $2; exit}' Sweepward.xcodeproj/project.pbxproj)}"
APP="$PWD/build/Build/Products/Release/Sweepward.app"
OUT="$PWD/artifacts"
DMG_STAGE="$OUT/dmg-stage"
ZIP_PATH="$OUT/Sweepward-${VERSION}-macOS.zip"
DMG_PATH="$OUT/Sweepward-${VERSION}-macOS.dmg"

mkdir -p "$OUT"
test -d "$APP"
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null

codesign --force --options runtime --timestamp --sign "$IDENTITY" \
  --entitlements Sweepward/Resources/Sweepward.entitlements "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

rm -f "$OUT/Sweepward-notary.zip" "$ZIP_PATH" "$ZIP_PATH.sha256" "$DMG_PATH" "$DMG_PATH.sha256"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/Sweepward-notary.zip"
xcrun notarytool submit "$OUT/Sweepward-notary.zip" --keychain-profile "$PROFILE" \
  --wait --output-format json > "$OUT/notary-result.json"

python3 - "$OUT/notary-result.json" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
if result.get('status') != 'Accepted':
    raise SystemExit('Notarization was not accepted: ' + result.get('status', 'unknown'))
print('Notarization accepted: ' + result['id'])
PY

xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"

ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP_PATH"
(cd "$OUT" && shasum -a 256 "$(basename "$ZIP_PATH")" > "$(basename "$ZIP_PATH").sha256")

rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP" "$DMG_STAGE/Sweepward.app"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create -volname "Sweepward ${VERSION}" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH"
rm -rf "$DMG_STAGE"
codesign --force --timestamp --sign "$IDENTITY" "$DMG_PATH"
xcrun notarytool submit "$DMG_PATH" --keychain-profile "$PROFILE" \
  --wait --output-format json > "$OUT/notary-dmg-result.json"
python3 - "$OUT/notary-dmg-result.json" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
if result.get('status') != 'Accepted':
    raise SystemExit('DMG notarization was not accepted: ' + result.get('status', 'unknown'))
print('DMG notarization accepted: ' + result['id'])
PY
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"
(cd "$OUT" && shasum -a 256 "$(basename "$DMG_PATH")" > "$(basename "$DMG_PATH").sha256")

rm -f "$OUT/Sweepward-notary.zip"
echo "Signed, notarized, stapled and packaged Sweepward ${VERSION}."
