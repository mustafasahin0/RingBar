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

echo "==> Generating compact AppIcon.icns..."
TMP_ICON_DIR="/tmp/ringbar-icon-$$"
rm -rf "$TMP_ICON_DIR"
mkdir -p "$TMP_ICON_DIR"
trap 'rm -rf "$TMP_ICON_DIR"' EXIT

python3 - "$TMP_ICON_DIR/AppIcon.icns" <<'PY'
import struct, zlib, sys, math

out_icns = sys.argv[1]

def make_png(size):
    rows = []
    cx = cy = (size - 1) / 2.0
    r_corner = size * 0.22
    for y in range(size):
        row = bytearray([0])
        for x in range(size):
            dx = abs(x - cx) - (size * 0.44 - r_corner)
            dy = abs(y - cy) - (size * 0.44 - r_corner)
            dist = math.hypot(max(dx, 0.0), max(dy, 0.0)) + min(max(dx, dy), 0.0) - r_corner
            if dist > 0.7:
                row.extend((0, 0, 0, 0))
                continue
            alpha = int(max(0.0, min(1.0, 0.7 - dist)) * 255)
            t = y / float(size)
            r = int(28 * (1 - t) + 14 * t)
            g = int(196 * (1 - t) + 138 * t)
            b = int(112 * (1 - t) + 148 * t)
            nx = (x - cx) / (size * 0.5)
            ny = (y - cy) / (size * 0.5)
            rad = math.hypot(nx, ny)
            ring1 = abs(rad - 0.44) < 0.075 and nx > -0.15 and ny < 0.35
            ring2 = abs(rad - 0.26) < 0.075 and nx > -0.15 and ny < 0.35
            dot = math.hypot(nx + 0.16, ny - 0.16) < 0.19
            if ring1 or ring2 or dot:
                r, g, b = 255, 255, 255
            row.extend((r, g, b, alpha))
        rows.append(bytes(row))
    raw = b"".join(rows)
    def png_chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) + png_chunk(b"IDAT", zlib.compress(raw, 9)) + png_chunk(b"IEND", b"")

# Standard macOS PNG-backed ICNS block types (macOS 10.7+)
entries = [
    (b"icp4", 16),
    (b"icp5", 32),
    (b"icp6", 64),
    (b"ic07", 128),
    (b"ic08", 256),
    (b"ic09", 512),
]
blocks = []
for ostype, sz in entries:
    png = make_png(sz)
    blocks.append(ostype + struct.pack(">I", len(png) + 8) + png)
body = b"".join(blocks)
with open(out_icns, "wb") as f:
    f.write(b"icns" + struct.pack(">I", len(body) + 8) + body)
PY

echo "==> Assembling $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$MAC_DIR/build/RingBar" "$APP_DIR/Contents/MacOS/RingBar"
cp "$MAC_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$TMP_ICON_DIR/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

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
