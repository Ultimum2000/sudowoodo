#!/bin/bash
# Builds SudoWoodo.app into ~/Applications (no sudo). Re-run after updates.
cd "$(dirname "$0")" || exit 1
# DEBUG=1 bash build-app.sh builds the debug variant (USB frames to the unified log).
B=~/sudowoodo-build/app; mkdir -p "$B"
if [ "${DEBUG:-0}" = 1 ]; then OPT="-O0 -g -DSUDOWOODO_DEBUG"; else OPT="-O2"; fi
clang $OPT -Wall -c ../fp_bmkt.c -o "$B/fp_bmkt.o" || { echo "BUILD FAILED (driver)"; exit 1; }
swiftc -O -parse-as-library -import-objc-header ../fp_bmkt.h SudoWoodoApp.swift "$B/fp_bmkt.o" \
  -framework IOKit -framework CoreFoundation -o "$B/SudoWoodo" || { echo "BUILD FAILED (app)"; exit 1; }
APP=~/Applications/SudoWoodo.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp "$B/SudoWoodo" "$APP/Contents/MacOS/SudoWoodo"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>SudoWoodo</string>
<key>CFBundleDisplayName</key><string>SudoWoodo</string>
<key>CFBundleIdentifier</key><string>org.sudowoodo.mac</string>
<key>CFBundleExecutable</key><string>SudoWoodo</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Needed to ask for your admin password when changing sudo settings.</string>
</dict></plist>
PL
codesign -f -s - "$APP" 2>&1 | grep -v 'replacing existing'
echo "BUILD OK: $APP"; open "$APP"
