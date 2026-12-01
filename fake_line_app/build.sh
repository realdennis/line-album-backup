#!/bin/bash
# Build FakeLINE.app into fake_line_app/build/ (ignored by git via "build/").
# Bundle id defaults to com.example.fakeline so it never collides with real LINE (jp.naver.line.mac).
set -euo pipefail
cd "$(dirname "$0")"
BID="${FAKE_LINE_BUNDLE_ID:-com.example.fakeline}"
APP=build/FakeLINE.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O fake_line.swift -o "$APP/Contents/MacOS/FakeLINE"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>FakeLINE</string>
<key>CFBundleIdentifier</key><string>$BID</string>
<key>CFBundleName</key><string>FakeLINE</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>10.15</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
EOF
codesign --force -s - "$APP" >/dev/null 2>&1 || true
echo "$APP (bundle id $BID)"
