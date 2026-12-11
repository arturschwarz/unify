#!/bin/bash
# Builds Unify for release: a universal app signed with Developer ID, notarized by Apple and
# stapled, in a signed, notarized and stapled disk image at build/release/Unify-<version>.dmg.
#
#   scripts/release.sh
#
# Needs, once:
# - A "Developer ID Application" certificate with its private key in your keychain
#   (`security find-identity -v -p codesigning` lists it).
# - DEVELOPMENT_TEAM set to its team in Config/Local.xcconfig (see Config/Signing.xcconfig).
# - Notary credentials saved under the profile name in NOTARY_PROFILE (default: unify-notary):
#     xcrun notarytool store-credentials unify-notary --apple-id <Apple ID> --team-id <team ID>
#   It asks for an app-specific password, made at https://account.apple.com.
set -euo pipefail
cd "$(dirname "$0")/.."

profile="${NOTARY_PROFILE:-unify-notary}"
out=build/release
app="$out/Build/Products/Release/Unify.app"

if ! security find-identity -v -p codesigning | grep -q "Developer ID Application"; then
  echo "No Developer ID Application certificate in the keychain." >&2
  exit 1
fi

echo "==> Building"
xcodegen generate >/dev/null
xcodebuild -project Unify.xcodeproj -scheme Unify -configuration Release -derivedDataPath "$out" \
  CODE_SIGN_IDENTITY="Developer ID Application" OTHER_CODE_SIGN_FLAGS="--timestamp" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  clean build -quiet

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
dmg="$out/Unify-$version.dmg"
identity=$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=\(Developer ID Application: .*\)$/\1/p')

echo "==> Checking the signature of Unify $version ($(lipo -archs "$app/Contents/MacOS/Unify"))"
[ -n "$identity" ] || { echo "Unify.app is not signed with Developer ID." >&2; exit 1; }
codesign --verify --deep --strict --verbose=2 "$app"
# Read into variables first: `grep -q` stops reading early, which `pipefail` takes for a failure.
details=$(codesign -dv "$app" 2>&1)
entitlements=$(codesign -d --entitlements - "$app" 2>/dev/null)
[[ "$details" == *"(runtime)"* ]] || { echo "The hardened runtime is off." >&2; exit 1; }
if [[ "$entitlements" == *"get-task-allow"* ]]; then
  echo "Unify.app carries get-task-allow, which notarization refuses." >&2
  exit 1
fi

echo "==> Notarizing the app"
zip="$out/Unify-$version.zip"
ditto -c -k --keepParent "$app" "$zip"
xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait
xcrun stapler staple "$app"
rm "$zip"

echo "==> Making the disk image"
staging="$out/dmg"
rm -rf "$staging" "$dmg"
mkdir -p "$staging"
ditto "$app" "$staging/Unify.app"
ln -s /Applications "$staging/Applications"
# hdiutil sometimes finds the folder busy (Spotlight or a security scan reading it): wait and retry.
for attempt in 1 2 3 4 5; do
  if hdiutil create -volname "Unify $version" -srcfolder "$staging" -fs HFS+ -format UDZO -ov "$dmg" >/dev/null; then
    break
  fi
  [ "$attempt" -lt 5 ] || { echo "Could not make the disk image." >&2; exit 1; }
  echo "hdiutil failed (attempt $attempt); retrying in 5 seconds."
  sleep 5
done
rm -rf "$staging"
codesign --force --timestamp -s "$identity" "$dmg"

echo "==> Notarizing the disk image"
xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
xcrun stapler staple "$dmg"

echo "==> Checking what Gatekeeper says"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
spctl --assess --type execute --verbose=2 "$app"

echo
echo "Ready: $dmg"
shasum -a 256 "$dmg"
