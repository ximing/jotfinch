#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
arch=${1:-$(uname -m)}
case "$arch" in arm64|x86_64) ;; *) echo "Expected arm64 or x86_64" >&2; exit 1 ;; esac
version=${VERSION:-0.4.0}
number=${BUILD_NUMBER:-400}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$number" =~ ^[0-9]+$ ]] || exit 2
swift build -c release --arch "$arch" --product Jotfinch
bin="$(swift build -c release --arch "$arch" --show-bin-path)"
mkdir -p .build/bundles dist
stage=$(mktemp -d "$PWD/.build/bundles/$arch-XXXXXX")
app="$stage/image/Jotfinch.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/Icon.iconset"
install -m 755 "$bin/Jotfinch" "$app/Contents/MacOS/Jotfinch"
lipo "$app/Contents/MacOS/Jotfinch" -verify_arch "$arch"
swift scripts/icon.swift "$stage/Icon.iconset"
iconutil -c icns -o "$app/Contents/Resources/Jotfinch.icns" "$stage/Icon.iconset"
cat > "$app/Contents/Info.plist" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Jotfinch</string>
<key>CFBundleDisplayName</key><string>Jotfinch</string>
<key>CFBundleExecutable</key><string>Jotfinch</string>
<key>CFBundleIconFile</key><string>Jotfinch</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIdentifier</key><string>plus.aimo.jotfinch</string>
<key>CFBundleURLTypes</key><array><dict>
<key>CFBundleURLName</key><string>plus.aimo.jotfinch.auth</string>
<key>CFBundleURLSchemes</key><array><string>jotfinch</string></array>
<key>CFBundleTypeRole</key><string>Editor</string>
</dict></array>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$number</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
XML
plutil -lint "$app/Contents/Info.plist"
# Signing on a separate trusted runner consumes only these three files.
COPYFILE_DISABLE=1 tar -C "$app/Contents" -czf "$PWD/dist/Jotfinch-macOS-$arch.tar.gz" \
  Info.plist MacOS/Jotfinch Resources/Jotfinch.icns
if [[ "${JF_STAGE_ONLY:-0}" == 1 ]]; then exit 0; fi
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ln -s /Applications "$stage/image/Applications"
destination="$PWD/dist/Jotfinch-development-$arch.dmg"
hdiutil create -ov -format UDZO -fs HFS+ -volname Jotfinch -srcfolder "$stage/image" "$destination"
hdiutil verify "$destination"
shasum -a 256 "$destination"
