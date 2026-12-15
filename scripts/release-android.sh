#!/bin/bash
# Builds Unify for Android for release: the APK signed with its release key, at
# build/release/Unify-<version>.apk, to go with the Mac app's disk image (scripts/release.sh) in the
# same GitHub release. The app updates itself from that release's APK.
#
#   scripts/release-android.sh
#
# Needs, once:
# - The release key in UnifyAndroid/.signing/ (never committed): the keystore and signing.properties
#   naming it and the key (storeFile=unify-release.jks, keyAlias=unify). The keystore's password
#   comes from UNIFY_ANDROID_STORE_PASSWORD, from storePassword in that file, or is asked for. Every
#   release must be signed with this same key, or phones refuse the update.
# - The Android SDK (Android Studio installs it), for the build and for apksigner.
set -euo pipefail
cd "$(dirname "$0")/.."

android=UnifyAndroid
out=build/release

# The same version as the Mac and iPhone apps.
version=$(sed -n 's/^val appVersion = "\(.*\)"$/\1/p' "$android/app/build.gradle.kts")
mac_version=$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml)
if [ "$version" != "$mac_version" ]; then
  echo "The Android app is at $version and the Mac app at $mac_version: set appVersion in $android/app/build.gradle.kts." >&2
  exit 1
fi

if [ ! -f "$android/.signing/signing.properties" ]; then
  echo "No release key: $android/.signing/signing.properties is missing." >&2
  exit 1
fi
if [ -z "${UNIFY_ANDROID_STORE_PASSWORD:-}" ] && ! grep -q '^storePassword=' "$android/.signing/signing.properties"; then
  read -rsp "Password of the Android release keystore: " UNIFY_ANDROID_STORE_PASSWORD
  echo
  export UNIFY_ANDROID_STORE_PASSWORD
fi

sdk=${ANDROID_HOME:-$(sed -n 's/^sdk.dir=//p' "$android/local.properties" 2>/dev/null)}
apksigner=$(ls -d "$sdk"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -n 1)
if [ ! -x "$apksigner" ]; then
  echo "No apksigner in the Android SDK at '$sdk': set ANDROID_HOME." >&2
  exit 1
fi

echo "==> Building Unify $version for Android"
(cd "$android" && ./gradlew -q :app:assembleRelease)
mkdir -p "$out"
apk="$out/Unify-$version.apk"
cp "$android/app/build/outputs/apk/release/app-release.apk" "$apk"

echo "==> Checking the signature"
# Without the Java runtime's warnings about apksigner's native library.
certificates=$("$apksigner" verify --print-certs "$apk" 2>&1 | grep -v '^WARNING:')
if [[ "$certificates" == *"CN=Android Debug"* ]]; then
  rm "$apk"
  echo "The APK is signed with the debug key, not the release key." >&2
  exit 1
fi
# The signer's name and fingerprint, once: older apksigners label them "Signer #1", newer ones "V2 Signer".
echo "$certificates" | sed -nE 's/^[^:]*Signer[^:]*: certificate (DN|SHA-256 digest): /  \1: /p' | awk '!seen[$0]++'

echo
echo "Ready: $apk"
# The line the release notes need: without it, the app's updater does not install the APK.
sha=$(shasum -a 256 "$apk" | cut -d ' ' -f 1)
echo "For the release notes: SHA-256 of \`Unify-$version.apk\`: \`$sha\`"
