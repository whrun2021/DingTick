#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache"

make_dmg=0
arch="$(uname -m)"
dws_release=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dmg)
            make_dmg=1
            shift
            ;;
        --arch)
            if [[ $# -lt 2 ]]; then
                printf 'Missing value for --arch\n' >&2
                exit 1
            fi
            arch="$2"
            shift 2
            ;;
        --arch=*)
            arch="${1#--arch=}"
            shift
            ;;
        -*)
            printf 'Unknown option: %s\n' "$1" >&2
            exit 1
            ;;
        *)
            if [[ -n "$dws_release" ]]; then
                printf 'Unexpected argument: %s\n' "$1" >&2
                exit 1
            fi
            dws_release="$1"
            shift
            ;;
    esac
done

case "$arch" in
    arm64|x86_64) ;;
    *)
        printf 'Unsupported architecture: %s (expected arm64 or x86_64)\n' "$arch" >&2
        exit 1
        ;;
esac

swift_flags=(--arch "$arch" --manifest-cache none)
if [[ "${DINGTICK_NESTED_SANDBOX:-${WORKTERMINAL_NESTED_SANDBOX:-}}" == 1 ]]; then
    swift_flags+=(--disable-sandbox)
fi
swift_flags+=(-Xswiftc -Osize -Xlinker -dead_strip)

swift build -c release "${swift_flags[@]}"
binary_dir="$(swift build -c release "${swift_flags[@]}" --show-bin-path)"
repo_root="$(cd "$PWD/../.." && pwd)"
dist_dir="$repo_root/dist/macos"
mkdir -p "$dist_dir"
app="$dist_dir/DingTick.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/zh-Hans.lproj" "$app/Contents/Resources/en.lproj"
install -m 755 "$binary_dir/DingTick" "$app/Contents/MacOS/DingTick"
strip "$app/Contents/MacOS/DingTick"
install -m 644 Scripts/Info.plist "$app/Contents/Info.plist"
if ! python3 - Scripts/AppIcon.icns "$app/Contents/Resources/AppIcon.icns" <<'PY' 2>/dev/null; then
import io, struct, sys
from PIL import Image

src, dst = sys.argv[1], sys.argv[2]
with open(src, "rb") as f:
    data = f.read()

out = bytearray()
off = 8
while off < len(data):
    tag = data[off:off+4]
    length = struct.unpack(">I", data[off+4:off+8])[0]
    payload = data[off+8:off+length]
    if payload[:8] == b"\x89PNG\r\n\x1a\n":
        img = Image.open(io.BytesIO(payload))
        q = img.convert("RGBA").quantize(
            colors=256,
            method=Image.Quantize.FASTOCTREE,
            dither=Image.Dither.FLOYDSTEINBERG,
        )
        buf = io.BytesIO()
        q.save(buf, format="PNG", optimize=True, compress_level=9)
        payload = buf.getvalue()
    out += tag + struct.pack(">I", len(payload) + 8) + payload
    off += length

with open(dst, "wb") as f:
    f.write(b"icns" + struct.pack(">I", len(out) + 8) + bytes(out))
PY
    install -m 644 Scripts/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
else
    chmod 644 "$app/Contents/Resources/AppIcon.icns"
fi
install -m 644 Scripts/zh-Hans.lproj/InfoPlist.strings "$app/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
install -m 644 Scripts/en.lproj/InfoPlist.strings "$app/Contents/Resources/en.lproj/InfoPlist.strings"

if [[ -n "$dws_release" ]]; then
    if [[ ! -x "$dws_release/dws" ]]; then
        printf 'Missing executable dws at: %s\n' "$dws_release/dws" >&2
        exit 1
    fi
    dws_archs="$(lipo -archs "$dws_release/dws" 2>/dev/null || true)"
    if [[ " $dws_archs " != *" $arch "* ]]; then
        printf 'dws architecture mismatch: expected %s, got "%s"\n' "$arch" "$dws_archs" >&2
        exit 1
    fi
    mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources/DingTalk"
    install -m 755 "$dws_release/dws" "$app/Contents/Helpers/dws"
    install -m 644 "$dws_release/LICENSE" "$dws_release/NOTICE" "$app/Contents/Resources/DingTalk/"
    codesign --force --sign - --identifier com.dingtick.dws "$app/Contents/Helpers/dws"
fi

if [[ -x "$app/Contents/Helpers/dws" ]]; then
    shasum -a 256 "$app/Contents/Helpers/dws" | cut -d ' ' -f 1 \
        > "$app/Contents/Resources/DingTalk/RuntimeID.txt"
fi

codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"

if [[ "$make_dmg" == 1 ]]; then
    dmg="$dist_dir/DingTick.dmg"
    dmg_staging="$(mktemp -d "${TMPDIR:-/tmp}/dingtick-dmg.XXXXXX")"
    trap 'rm -rf "$dmg_staging"' EXIT
    ditto "$app" "$dmg_staging/DingTick.app"
    ln -s /Applications "$dmg_staging/Applications"
    rm -f "$dmg"
    hdiutil create -volname "叮刻" -srcfolder "$dmg_staging" -ov -format ULMO "$dmg" >/dev/null
    rm -rf "$dmg_staging"
    trap - EXIT
    printf '%s\n' "$dmg"
fi
