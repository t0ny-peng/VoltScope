#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../dist"

app=VoltScope.app
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]
[[ "$version" == "${VOLTSCOPE_VERSION:-$version}" ]]
archive="VoltScope-v$version-macOS-arm64.zip"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# Verify the unpacked application, including permissions and the embedded library.
ditto -c -k --norsrc --noextattr --noacl --keepParent "$app" "$scratch/$archive"
ditto -x -k "$scratch/$archive" "$scratch/check"
bundle="$scratch/check/$app"
bin="$bundle/Contents/MacOS/VoltScope"
lib="$bundle/Contents/Frameworks/libusb-1.0.0.dylib"
test -x "$bin"
test -s "$bundle/Contents/Resources/libusb-COPYING.txt"
for table in en.lproj/VoltScope.strings en.lproj/InfoPlist.strings zh-Hans.lproj/InfoPlist.strings; do
  cmp "../Sources/VoltScope/Resources/$table" "$bundle/Contents/Resources/$table"
done
lipo "$bin" -verify_arch arm64
lipo "$lib" -verify_arch arm64
otool -L "$bin" | grep -F '@executable_path/../Frameworks/libusb-1.0.0.dylib'
codesign --verify --strict --deep "$bundle"
mv "$scratch/$archive" "$archive"
shasum -a 256 "$archive" > "$archive.sha256"
shasum -a 256 -c "$archive.sha256"
