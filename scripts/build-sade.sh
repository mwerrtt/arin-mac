#!/bin/bash
# Local demo bundle only. Distribution signing is a separate release step.
set -euo pipefail
cd "$(dirname "$0")/.."
app="dist/Sade.app"
mkdir -p .build "$app/Contents/MacOS"
for arch in arm64 x86_64; do
  xcrun swiftc -target "$arch-apple-macos14.0" -O Sources/Sade/*.swift -o ".build/Sade-$arch"
done
xcrun lipo -create .build/Sade-arm64 .build/Sade-x86_64 -output "$app/Contents/MacOS/Sade"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>Sade</string>
    <key>CFBundleIdentifier</key><string>local.sade.prototype</string>
    <key>CFBundleName</key><string>Sade</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict "$app"
xcrun lipo -archs "$app/Contents/MacOS/Sade"
