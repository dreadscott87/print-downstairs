#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="build/PrintDownstairs.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>Print Downstairs</string>
    <key>CFBundleDisplayName</key>     <string>Print Downstairs</string>
    <key>CFBundleIdentifier</key>      <string>uk.co.dreadlabs.printdownstairs</string>
    <key>CFBundleExecutable</key>      <string>PrintDownstairs</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>0.1</string>
    <key>CFBundleVersion</key>         <string>1</string>
    <key>LSMinimumSystemVersion</key>  <string>13.0</string>
    <key>LSUIElement</key>             <true/>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>macOS requires Location access before an app may read or change the Wi-Fi network. Print Downstairs uses it only to switch to the printer's network and back.</string>
    <key>NSLocationUsageDescription</key>
    <string>macOS requires Location access before an app may read or change the Wi-Fi network. Print Downstairs uses it only to switch to the printer's network and back.</string>
</dict>
</plist>
PLIST

swiftc -swift-version 5 -O \
    -framework AppKit -framework CoreWLAN -framework CoreLocation \
    Sources/*.swift \
    -o "$APP/Contents/MacOS/PrintDownstairs"

# A real signing identity is required: TCC cannot durably grant Location access
# to an ad-hoc signed bundle, and without Location macOS refuses to switch Wi-Fi.
IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/ {print $2; exit}')
if [ -n "$IDENTITY" ]; then
    codesign --force --options runtime --sign "$IDENTITY" "$APP"
    echo "signed with $IDENTITY"
else
    codesign --force --sign - "$APP"
    echo "WARNING: ad-hoc signed — Location access will not persist"
fi
echo "Built $APP"
