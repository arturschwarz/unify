#!/bin/bash
# Builds Unify for Windows for release: a zip of the app's folder, with .NET and FFmpeg inside, at
# build/release/Unify-<version>-windows.zip, to go with the Mac app's disk image (scripts/release.sh) and
# the Android app's APK (scripts/release-android.sh) in the same GitHub release. The app updates itself
# from that release's zip. Runs on a Mac, Linux or Windows (Git Bash).
#
#   scripts/release-windows.sh
#
# Needs the .NET 10 SDK, and unzip the first time, for FFmpeg.
set -euo pipefail
cd "$(dirname "$0")/.."

windows=UnifyWindows
out=build/release

# The same version as the Mac and iPhone apps.
version=$(sed -n 's|^ *<Version>\(.*\)</Version>$|\1|p' "$windows/src/Unify/Unify.csproj")
mac_version=$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml)
if [ "$version" != "$mac_version" ]; then
  echo "The Windows app is at $version and the Mac app at $mac_version: set Version in $windows/src/Unify/Unify.csproj." >&2
  exit 1
fi

echo "==> Building Unify $version for Windows"
"$windows/scripts/publish.sh"

echo "==> Zipping"
mkdir -p "$out"
zip="$out/Unify-$version-windows.zip"
dotnet msbuild "$windows/scripts/zip.proj" -nologo -v:q -p:From="$PWD/$windows/dist" -p:To="$PWD/$zip"

echo
echo "Ready: $zip"
# The line the release notes need: without it, the app's updater does not install the zip.
if command -v sha256sum >/dev/null; then sha=$(sha256sum "$zip"); else sha=$(shasum -a 256 "$zip"); fi
echo "For the release notes: SHA-256 of \`Unify-$version-windows.zip\`: \`${sha%% *}\`"
