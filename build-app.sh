#!/bin/zsh
set -eu
cd "${0:A:h}"
prefix="$(brew --prefix libusb)"
./swift-local build -c release --product VoltScope
app="dist/VoltScope.app"
bin="$app/Contents/MacOS/VoltScope"
lib="$app/Contents/Frameworks/libusb-1.0.0.dylib"
mkdir -p "$app/Contents/"{MacOS,Frameworks,Resources} .build/VoltScope.iconset
swift -module-cache-path .build/cache Scripts/Icon.swift
iconutil -c icns .build/VoltScope.iconset -o "$app/Contents/Resources/VoltScope.icns"
cp .build/release/VoltScope "$bin"
cp "$prefix/lib/libusb-1.0.0.dylib" "$lib"
chmod u+w "$bin" "$lib"
cp "$prefix/COPYING" "$app/Contents/Resources/libusb-COPYING.txt"
old="$(otool -L "$bin" | awk '/libusb.*dylib/ {print $1;exit}')"
install_name_tool -change "$old" '@executable_path/../Frameworks/libusb-1.0.0.dylib' "$bin"
install_name_tool -id '@rpath/libusb-1.0.0.dylib' "$lib"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>VoltScope</string>
<key>CFBundleIdentifier</key><string>local.voltscope.meter</string>
<key>CFBundleIconFile</key><string>VoltScope</string>
<key>CFBundleExecutable</key><string>VoltScope</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>14</string>
<key>CFBundleShortVersionString</key><string>1.13</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSBluetoothAlwaysUsageDescription</key><string>搜索并连接您的 C2 蓝牙测量仪，读取电压、电流和协议数据。</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
if [[ -n "${VOLTSCOPE_VERSION:-}" ]]; then
  plutil -replace CFBundleShortVersionString -string "$VOLTSCOPE_VERSION" "$app/Contents/Info.plist"
fi
codesign --force -s - "$lib"
codesign --force -s - "$app"
codesign --verify --deep --strict "$app"
echo "$PWD/$app"
