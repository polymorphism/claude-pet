#!/bin/bash
# リリースビルドして build/ClaudePet.app を作る。
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP=build/ClaudePet.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/ClaudePet "$APP/Contents/MacOS/ClaudePet"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>ClaudePet</string>
    <key>CFBundleIdentifier</key><string>dev.local.ClaudePet</string>
    <key>CFBundleName</key><string>ClaudePet</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

codesign --force --sign - "$APP" >/dev/null 2>&1
echo "できました: $(pwd)/$APP"
