#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ModelMemBar"
APP_BUNDLE="$ROOT_DIR/dist/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_SOURCE="$ROOT_DIR/assets/AppIcon-1024.png"

cd "$ROOT_DIR"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BIN_PATH="$BIN_DIR/$APP_NAME"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

ICON_PLIST_ENTRY=""
if [[ -f "$ICON_SOURCE" ]]; then
    python3 - "$ICON_SOURCE" "$RESOURCES_DIR/AppIcon.icns" <<'PY'
import os, struct, subprocess, sys, tempfile, zlib
from pathlib import Path

def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    return b if pb <= pc else c

def decode_png_rgba(png_bytes):
    if png_bytes[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("Not a PNG file")
    pos = 8
    idat = bytearray()
    w = h = bd = ct = interlace = None
    while pos < len(png_bytes):
        length = struct.unpack(">I", png_bytes[pos:pos + 4])[0]
        ctype = png_bytes[pos + 4:pos + 8]
        cdata = png_bytes[pos + 8:pos + 8 + length]
        pos += 12 + length
        if ctype == b"IHDR":
            w, h, bd, ct, _, _, interlace = struct.unpack(">IIBBBBB", cdata)
        elif ctype == b"IDAT":
            idat.extend(cdata)
    if bd != 8 or interlace != 0 or ct not in (2, 6):
        raise ValueError(f"Unsupported PNG format: bit_depth={bd}, color_type={ct}, interlace={interlace}")
    bpp = 4 if ct == 6 else 3
    stride = w * bpp
    raw = zlib.decompress(bytes(idat))
    prev = bytearray(stride)
    planes = (bytearray(), bytearray(), bytearray(), bytearray())
    for y in range(h):
        base = y * (stride + 1)
        ft = raw[base]
        row = bytearray(raw[base + 1:base + 1 + stride])
        for i in range(stride):
            a = row[i - bpp] if i >= bpp else 0
            b = prev[i]
            c = prev[i - bpp] if i >= bpp else 0
            if ft == 1:
                row[i] = (row[i] + a) & 0xFF
            elif ft == 2:
                row[i] = (row[i] + b) & 0xFF
            elif ft == 3:
                row[i] = (row[i] + ((a + b) >> 1)) & 0xFF
            elif ft == 4:
                row[i] = (row[i] + paeth(a, b, c)) & 0xFF
            elif ft != 0:
                raise ValueError(f"Unsupported PNG filter type: {ft}")
        prev = row
        for x in range(w):
            off = x * bpp
            planes[1].append(row[off])
            planes[2].append(row[off + 1])
            planes[3].append(row[off + 2])
            planes[0].append(row[off + 3] if bpp == 4 else 255)
    return planes

def packbits_encode(data):
    out = bytearray()
    n = len(data)
    i = 0
    while i < n:
        run_len = 1
        while i + run_len < n and data[i + run_len] == data[i] and run_len < 130:
            run_len += 1
        if run_len >= 3:
            out.append(run_len - 3 + 128)
            out.append(data[i])
            i += run_len
        else:
            lit_start = i
            while i < n and i - lit_start < 128:
                r = 1
                while i + r < n and data[i + r] == data[i] and r < 3:
                    r += 1
                if r == 3:
                    break
                i += 1
            lit_len = i - lit_start
            out.append(lit_len - 1)
            out.extend(data[lit_start:i])
    return bytes(out)

def encode_icns_argb(png_bytes):
    a, r, g, b = decode_png_rgba(png_bytes)
    return b"ARGB" + b"".join(packbits_encode(ch) for ch in (a, r, g, b))

src = Path(sys.argv[1])
out = Path(sys.argv[2])
# ic04 (16x16) and ic05 (32x32) require ARGB PackBits; ic11-ic10 accept PNG.
entries = [
    (b"ic04", 16, "argb"),
    (b"ic11", 32, "png"),
    (b"ic05", 32, "argb"),
    (b"ic12", 64, "png"),
    (b"ic07", 128, "png"),
    (b"ic13", 256, "png"),
    (b"ic08", 256, "png"),
    (b"ic14", 512, "png"),
    (b"ic09", 512, "png"),
    (b"ic10", 1024, "png"),
]
chunks = []
with tempfile.TemporaryDirectory() as tmp:
    cache = {}
    for code, size, fmt in entries:
        if size not in cache:
            if size == 1024:
                cache[size] = src.read_bytes()
            else:
                dst = os.path.join(tmp, f"icon_{size}.png")
                subprocess.run(
                    ["sips", "-s", "format", "png", "-z", str(size), str(size), str(src), "--out", dst],
                    check=True, stdout=subprocess.DEVNULL,
                )
                cache[size] = Path(dst).read_bytes()
        data = encode_icns_argb(cache[size]) if fmt == "argb" else cache[size]
        chunks.append(code + struct.pack(">I", len(data) + 8) + data)
body = b"".join(chunks)
out.write_bytes(b"icns" + struct.pack(">I", len(body) + 8) + body)
PY
    ICON_PLIST_ENTRY="    <key>CFBundleIconFile</key>
    <string>AppIcon</string>"
fi

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>ModelMemBar</string>
    <key>CFBundleIdentifier</key>
    <string>local.piven.ModelMemBar</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ModelMemBar</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
${ICON_PLIST_ENTRY}
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Built: $APP_BUNDLE"
