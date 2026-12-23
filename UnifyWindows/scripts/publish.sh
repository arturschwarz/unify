#!/bin/sh
# Makes the folder to copy to the PC: dist/Unify, with .NET and FFmpeg inside. Runs on a Mac, Linux or
# Windows (Git Bash). For a release, scripts/release-windows.sh in the repository's root zips it.
set -e
cd "$(dirname "$0")/.."
FFMPEG=ffmpeg-n9.1-latest-win64-lgpl-shared-9.1
CACHE=.cache
rm -rf dist
dotnet publish src/Unify -f net10.0-windows10.0.19041.0 -r win-x64 --self-contained -c Release -o dist/Unify -v q -nologo -p:DebugType=none
rm -f dist/Unify/*.pdb dist/Unify/createdump.exe
if [ ! -d "$CACHE/$FFMPEG" ]; then
    mkdir -p "$CACHE"
    curl -fL --progress-bar -o "$CACHE/ffmpeg.zip" "https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/$FFMPEG.zip"
    unzip -q -o "$CACHE/ffmpeg.zip" "$FFMPEG/bin/*.dll" "$FFMPEG/LICENSE.txt" -d "$CACHE"
    rm "$CACHE/ffmpeg.zip"
fi
# Only the libraries Unify calls, and the one they need.
for name in avcodec avformat avutil swresample swscale; do cp "$CACHE/$FFMPEG/bin/$name"-*.dll dist/Unify/; done
mkdir -p dist/Unify/licenses
cp "$CACHE/$FFMPEG/LICENSE.txt" dist/Unify/licenses/FFmpeg.txt
cp ../LICENSE dist/Unify/licenses/Unify.txt
cp NOTICES.md dist/Unify/licenses/
# What the next version's updater may remove: these files and no others in the folder.
(cd dist/Unify && find . -type f | sed 's|^\./||' | sort > ../files.txt && echo files.txt >> ../files.txt && mv ../files.txt files.txt)
du -sh dist/Unify
