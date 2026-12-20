#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MAC_DIR="$ROOT_DIR/macos"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/RingBar.app"

UNIVERSAL=0
BUILD_DMG=0
for arg in "$@"; do
    case "$arg" in
        --universal) UNIVERSAL=1 ;;
        --dmg) BUILD_DMG=1 ;;
        *) echo "Unknown flag: $arg" >&2; exit 1 ;;
    esac
done

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$MAC_DIR/Resources/Info.plist")"

if [ "$UNIVERSAL" -eq 1 ]; then
    echo "==> Building Pure Objective-C RingBar universal binary (arm64 + x86_64) v${VERSION}..."
    make -C "$MAC_DIR" universal
else
    echo "==> Building Pure Objective-C RingBar release binary v${VERSION}..."
    make -C "$MAC_DIR" release
fi

ICNS_SRC="$MAC_DIR/Resources/AppIcon.icns"
if [ ! -f "$ICNS_SRC" ]; then
    echo "==> Generating Apple-native AppIcon.icns via iconutil..."
    TMP_ICON_DIR="/tmp/ringbar-icon-$$"
    rm -rf "$TMP_ICON_DIR"
    mkdir -p "$TMP_ICON_DIR"
    trap 'rm -rf "$TMP_ICON_DIR"' EXIT
    clang -Os -fobjc-arc -framework AppKit -framework CoreGraphics "$ROOT_DIR/scripts/make_docs_assets.m" -o "$TMP_ICON_DIR/make_assets"
    "$TMP_ICON_DIR/make_assets" "$TMP_ICON_DIR/icon.png" "$TMP_ICON_DIR/preview.png" "$TMP_ICON_DIR/AppIcon.iconset"
    iconutil -c icns "$TMP_ICON_DIR/AppIcon.iconset" -o "$ICNS_SRC"
fi

echo "==> Assembling $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$MAC_DIR/build/RingBar" "$APP_DIR/Contents/MacOS/RingBar"
cp "$MAC_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ICNS_SRC" "$APP_DIR/Contents/Resources/AppIcon.icns"

echo "==> Ad-hoc code signing RingBar.app..."
codesign --force --deep --sign - "$APP_DIR"

if [ "$BUILD_DMG" -eq 1 ]; then
    ARCH_SUFFIX="arm64"
    if [ "$UNIVERSAL" -eq 1 ]; then
        ARCH_SUFFIX="universal"
    fi
    DMG_PATH="$DIST_DIR/RingBar-${VERSION}-${ARCH_SUFFIX}.dmg"
    STAGE_DIR="/tmp/ringbar-dmg-$$"
    rm -rf "$STAGE_DIR" "$DMG_PATH"
    mkdir -p "$STAGE_DIR"
    cp -R "$APP_DIR" "$STAGE_DIR/"
    ln -s /Applications "$STAGE_DIR/Applications"
    echo "==> Creating DMG $DMG_PATH..."
    hdiutil create -volname "RingBar" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_PATH" >/dev/null
    rm -rf "$STAGE_DIR"
    ls -lh "$DMG_PATH"
fi

echo ""
echo "Built macOS app successfully:"
ls -lh "$APP_DIR/Contents/MacOS/RingBar"
du -sh "$APP_DIR"
