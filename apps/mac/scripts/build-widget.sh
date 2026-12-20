#!/usr/bin/env bash
# Build and check the extension separately. The public self-signed release
# intentionally does not embed it. See Widget/README.md for signing notes.
set -euo pipefail
cd "$(dirname "$0")/.."
arch=${1:-$(uname -m)}
case "$arch" in arm64|x86_64) ;; *) echo "Expected arm64 or x86_64" >&2; exit 1 ;; esac
version=${VERSION:-0.4.0}
number=${BUILD_NUMBER:-400}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$number" =~ ^[0-9]+$ ]] || exit 2
widget="$PWD/.build/widgets/$arch/JotfinchWidget.appex"
exe="$widget/Contents/MacOS/JotfinchWidget"
mkdir -p "$widget/Contents/MacOS"
xcrun swiftc -O -target "$arch-apple-macosx14.0" -parse-as-library \
  -application-extension -Xlinker -e -Xlinker _NSExtensionMain -module-name JotfinchWidget \
  Widget/JotfinchWidget.swift Widget/ShortcutsView.swift Sources/Jotfinch/WidgetBridge.swift -o "$exe"
cat > "$widget/Contents/Info.plist" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>plus.aimo.jotfinch.widget</string>
<key>CFBundleExecutable</key><string>JotfinchWidget</string>
<key>CFBundleDisplayName</key><string>Jotfinch</string>
<key>CFBundleName</key><string>JotfinchWidget</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$number</string>
<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSExtension</key><dict>
<key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
<key>NSExtensionAttributes</key><dict><key>NSExtensionPointVersion</key><string>3.0</string></dict>
</dict>
</dict></plist>
XML
plutil -lint "$widget/Contents/Info.plist"
lipo "$exe" -verify_arch "$arch"
nm -gu "$exe" | grep '^_NSExtensionMain$' >/dev/null
codesign --force --sign - --timestamp=none --options runtime --entitlements Widget/Widget.entitlements "$widget"
codesign --verify --strict --all-architectures "$widget"
codesign -d --entitlements - --xml "$widget" 2>/dev/null | python3 -c 'import plistlib,sys; assert plistlib.loads(sys.stdin.buffer.read())=={"com.apple.security.app-sandbox":True}'
echo "Verified $arch development extension: $widget"
