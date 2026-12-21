#!/bin/bash
# Local unsigned distribution preview, with ad-hoc signing for on-device use.
set -euo pipefail
cd "$(dirname "$0")/.."
app="dist/Arın.app"
assets="$app/Contents/Resources"
iconset=".build/Arin.iconset"
mkdir -p "$app/Contents/MacOS" "$assets" "$iconset"
xcrun swiftc Sources/Arin/Brand.swift scripts/Icon.swift -o .build/icon
.build/icon
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" .build/ArinIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$((2*size))" "$((2*size))" .build/ArinIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns "$iconset" --output "$assets/Arin.icns"
cp Resources/Biz.png docs/concepts/{scan,results,map,protection,history,expert}-dark.png "$assets/"
for arch in arm64 x86_64; do
  xcrun swiftc -target "$arch-apple-macos14.0" -O Sources/Arin/*.swift -o ".build/Arin-$arch"
done
xcrun lipo -create .build/Arin-arm64 .build/Arin-x86_64 -output "$app/Contents/MacOS/Arin"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>Arin</string>
    <key>CFBundleIdentifier</key><string>io.github.mwerrtt.arin-mac</string>
    <key>CFBundleName</key><string>Arın</string>
    <key>CFBundleDisplayName</key><string>Arın</string>
    <key>CFBundleIconFile</key><string>Arin.icns</string>
    <key>CFBundleDevelopmentRegion</key><string>tr</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.0.2</string>
    <key>CFBundleVersion</key><string>2</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
# Finder may add metadata to this local build before signing.
xattr -d com.apple.FinderInfo "$app" 2>/dev/null || true
codesign --force --sign - "$app"
codesign --verify --strict "$app"
xcrun lipo -archs "$app/Contents/MacOS/Arin"
# Also keep a clean snapshot without Finder metadata from synced folders.
ditto -c -k --norsrc --noextattr --keepParent "$app" dist/Arin-local.zip
