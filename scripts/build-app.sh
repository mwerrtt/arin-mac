#!/bin/bash
# Builds dist/Arın.app as a Universal 2 bundle with App Sandbox and Hardened Runtime.
#
# Local build (ad-hoc signature, runs only on this Mac):
#   ./scripts/build-app.sh
# Release build (Developer ID signature, notarization and stapling):
#   ARIN_SIGN_IDENTITY="Developer ID Application: Ad Soyad (TEAMID)" \
#   ARIN_NOTARY_PROFILE=arin-notary ./scripts/build-app.sh
# Create the notary profile once with `xcrun notarytool store-credentials arin-notary`.
set -euo pipefail
cd "$(dirname "$0")/.."
identity="${ARIN_SIGN_IDENTITY:--}"
notary="${ARIN_NOTARY_PROFILE:-}"
if [[ -n "$notary" && "$identity" == "-" ]]; then
  echo "Noter onayı için ARIN_SIGN_IDENTITY ile bir Developer ID kimliği verin." >&2
  exit 1
fi

# Assemble and sign outside the project folder: sync services (such as iCloud
# Desktop & Documents) can add Finder metadata to bundles at any time, which
# codesign rejects. The signed bundle is copied to dist/ at the end.
stage="$(mktemp -d "${TMPDIR:-/tmp}/arin-build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Arın.app"
zip="dist/Arin.zip"
assets="$app/Contents/Resources"
iconset=".build/Arin.iconset"
rm -rf "dist/Arın.app" "$zip" "$zip.sha256" dist/Arin-local.zip
mkdir -p dist
mkdir -p "$app/Contents/MacOS" "$assets" "$iconset"
xcrun swiftc Sources/Arin/Brand.swift scripts/Icon.swift -o .build/icon
.build/icon
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" .build/ArinIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$((2*size))" "$((2*size))" .build/ArinIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns "$iconset" --output "$assets/Arin.icns"
cp Resources/Biz.png Resources/HistoryBee.png docs/concepts/{scan,results,map,protection,history,expert}-dark.png "$assets/"
cp -R Resources/Bee Resources/Honey "$assets/"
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
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>4</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
# Finder may add metadata to this local build before signing.
xattr -cr "$app"
sign=(codesign --force --options runtime --entitlements scripts/Arin.entitlements --sign "$identity")
[[ "$identity" != "-" ]] && sign+=(--timestamp)
"${sign[@]}" "$app"
codesign --verify --strict --deep "$app"
xcrun lipo -archs "$app/Contents/MacOS/Arin"

package() { ditto -c -k --norsrc --noextattr --keepParent "$app" "$zip"; }
package
if [[ -n "$notary" ]]; then
  xcrun notarytool submit "$zip" --keychain-profile "$notary" --wait
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute -vv "$app"
  package
fi
(cd dist && shasum -a 256 "$(basename "$zip")" > "$(basename "$zip").sha256")
cat "$zip.sha256"
# A copy for running locally. The zip above holds the clean signed bundle.
ditto --norsrc --noextattr "$app" "dist/Arın.app"
codesign --verify "dist/Arın.app"
