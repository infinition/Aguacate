#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Axolotl"
BUNDLE_ID="com.infinition.Axolotl"
VERSION="${VERSION:-1.1.2}"
DIST_DIR="$ROOT_DIR/dist"
DIST_APP="$DIST_DIR/${APP_NAME}.app"
INSTALL_APP="/Applications/${APP_NAME}.app"

cd "$ROOT_DIR"

echo "Building release binary..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [ ! -x "$BIN_PATH" ]; then
    echo "Error: compiled binary not found at $BIN_PATH"
    exit 1
fi

echo "Generating Axolotl app icon..."
mkdir -p "$ROOT_DIR/.github" "$DIST_DIR"
ICON_PNG="$ROOT_DIR/.github/axolotl.png"
if [ ! -f "$ICON_PNG" ] || [ "${REGENERATE_ICON:-0}" = "1" ]; then
    swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICON_PNG"
fi

ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"
for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$ICON_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "$sz2" "$sz2" "$ICON_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET_DIR" -o "$DIST_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "Packaging ${DIST_APP}..."
rm -rf "$DIST_APP"
mkdir -p "$DIST_APP/Contents/MacOS"
mkdir -p "$DIST_APP/Contents/Resources/locales"

cp "$BIN_PATH" "$DIST_APP/Contents/MacOS/${APP_NAME}"
cp "$ROOT_DIR/locales/"*.json "$DIST_APP/Contents/Resources/locales/"
cp "$ROOT_DIR/Resources/"*.svg "$DIST_APP/Contents/Resources/"
cp "$DIST_DIR/AppIcon.icns" "$DIST_APP/Contents/Resources/AppIcon.icns"

cat > "$DIST_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Axolotl</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.infinition.Axolotl.inbox</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>axolotl</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Media Asset</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.image</string>
                <string>public.movie</string>
                <string>com.compuserve.gif</string>
            </array>
        </dict>
    </array>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>Send to Axolotl Backpack</string>
            </dict>
            <key>NSMessage</key>
            <string>sendToAxolotlBackpack</string>
            <key>NSPortName</key>
            <string>Axolotl</string>
            <key>NSSendTypes</key>
            <array>
                <string>public.file-url</string>
                <string>public.url</string>
                <string>public.tiff</string>
                <string>public.png</string>
                <string>public.utf8-plain-text</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

SIGN_ID="${CODESIGN_IDENTITY:--}"
codesign --force --deep --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$DIST_APP"

for arg in "$@"; do
    if [ "$arg" = "--install" ]; then
        echo "Installing to ${INSTALL_APP}..."
        rm -rf "$INSTALL_APP"
        cp -R "$DIST_APP" "$INSTALL_APP"
        echo "Installed: ${INSTALL_APP}"
    elif [ "$arg" = "--dmg" ]; then
        DMG_STAGE="$DIST_DIR/dmg_stage"
        DMG_OUT="$DIST_DIR/${APP_NAME}-${VERSION}-macos-arm64.dmg"
        ZIP_OUT="$DIST_DIR/${APP_NAME}-${VERSION}-macos-arm64.zip"
        rm -rf "$DMG_STAGE" "$DMG_OUT" "$ZIP_OUT"
        mkdir -p "$DMG_STAGE"
        cp -R "$DIST_APP" "$DMG_STAGE/"
        ln -s /Applications "$DMG_STAGE/Applications"
        hdiutil create -volname "Axolotl" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_OUT" >/dev/null
        rm -rf "$DMG_STAGE"
        ditto -c -k --sequesterRsrc --keepParent "$DIST_APP" "$ZIP_OUT"
        shasum -a 256 "$DMG_OUT" "$ZIP_OUT" > "$DIST_DIR/checksums-sha256.txt"
        echo "Built DMG: ${DMG_OUT}"
        echo "Built ZIP: ${ZIP_OUT}"
    fi
done

echo "Done: ${DIST_APP}"
