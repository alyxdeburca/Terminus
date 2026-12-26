#!/usr/bin/env bash
# Build Terminus.app locally on Linux using xtool's cached Darwin SDK.
#
# Replaces the GitHub macOS CI path, which cannot acquire an xcode-27 runner.
# Everything this needs is already on the-the think machine:
#   - iPhoneOS27.2 SDK from xtool's cache
#   - swiftlang clang 21, verified to target arm64e-apple-ios
#
# Usage:  ./build-local-ipa.sh [output.ipa]
set -euo pipefail

REPO="${REPO:-$HOME/terminus}"
OUT="${1:-$HOME/Terminus-local.ipa}"
SDK="$HOME/.cache/xtool/darwin-iPhoneOS27.2.xtoolsdk/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.2.sdk"
CLANG="$HOME/.local/share/swiftly/bin/clang"
MIN_IOS="27.0"
BUNDLE_ID="com.0xjohnny.Terminus"

# The agent shell injects a libstdc++ that breaks swiftlang clang.
unset LD_LIBRARY_PATH || true

die() { echo "FATAL: $*" >&2; exit 1; }

[ -d "$SDK" ]        || die "iOS SDK not found at $SDK"
[ -x "$CLANG" ]      || die "clang not found at $CLANG"
[ -d "$REPO" ]       || die "repo not found at $REPO"

WORK="$(mktemp -d)"
APP="$WORK/Payload/Terminus.app"
mkdir -p "$APP" "$WORK/obj"

echo "== toolchain =="
"$CLANG" --version | head -2
echo "== sdk =="
echo "$SDK"

SOURCES=(
  "$REPO/src/main.m"
  "$REPO/sources/krw/krw.m"
  "$REPO/sources/krw/krw_api.m"
  "$REPO/sources/krw/hwx_layout.m"
  "$REPO/sources/krw/transport.m"
  "$REPO/sources/krw/target_profile.m"
  "$REPO/sources/krw/libkrw_conformance.m"
  "$REPO/sources/kaslr/kaslr_slide.c"
  "$REPO/sources/kaslr/leak.c"
  "$REPO/third_party/libgrabkernel2/src/appledb.m"
  "$REPO/third_party/libgrabkernel2/src/grabkernel.m"
  "$REPO/third_party/libgrabkernel2/src/utils.m"
  "$REPO/third_party/partial/src/partial.m"
)

INCLUDES=(
  -I"$REPO/src"
  -I"$REPO/sources/krw"
  -I"$REPO/sources/kaslr"
  -I"$REPO/third_party/libgrabkernel2/include"
  -I"$REPO/third_party/partial/include"
)

COMMON=(
  -target arm64e-apple-ios$MIN_IOS
  -isysroot "$SDK"
  -O2 -DNDEBUG
  -fobjc-arc
  # ld64.lld cannot process ARM64_RELOC_AUTHENTICATED_POINTER relocations.
  # Disabling ptrauth on the ObjC metadata pointers it touches makes clang
  # emit plain ARM64_RELOC_UNSIGNED instead, which the linker handles.
  -fno-ptrauth-objc-isa
  -fno-ptrauth-objc-class-ro
  -fno-ptrauth-objc-interface-sel
  -fno-ptrauth-calls
  -fmodules
  -mios-version-min=$MIN_IOS
  "${INCLUDES[@]}"
)

echo "== compiling =="
OBJS=()
for src in "${SOURCES[@]}"; do
  [ -f "$src" ] || die "missing source: $src"
  base="$(basename "$src")"
  obj="$WORK/obj/${base%.*}.o"
  echo "  CC $base"
  "$CLANG" "${COMMON[@]}" -c "$src" -o "$obj"
  OBJS+=("$obj")
done

echo "== linking =="
# GNU ld has no Mach-O support ("unrecognised emulation mode: llvm").
# Use the LLD Mach-O linker that ships with the xtool Darwin SDK.
TOOLSET="$HOME/.cache/xtool/darwin-iPhoneOS27.2.xtoolsdk/toolset/bin"
# Prefer the real LLD binary over the thin wrapper: the wrapper forwards to an
# older driver that rejects the 8-byte chained-fixup relocations newer clang
# emits into __DATA,__cfstring.
if   [ -x "$TOOLSET/orig/ld64.lld" ]; then LD64="$TOOLSET/orig/ld64.lld"
elif [ -x "$TOOLSET/ld64.lld" ];      then LD64="$TOOLSET/ld64.lld"
elif [ -x "$HOME/.local/share/swiftly/toolchains/6.4.1/usr/bin/ld64.lld" ]; then
  LD64="$HOME/.local/share/swiftly/toolchains/6.4.1/usr/bin/ld64.lld"
else die "no ld64.lld found"; fi
echo "  LD64 $LD64"

"$CLANG" "${COMMON[@]}" \
  -fuse-ld="$LD64" \
  "${OBJS[@]}" \
  -framework UIKit -framework Foundation -framework IOKit \
  -framework CoreFoundation -framework Security -framework SystemConfiguration \
  -lcompression -lz \
  -Wl,-arch,arm64e \
  -Wl,-platform_version,ios,$MIN_IOS,$MIN_IOS \
  -Wl,-e,_main \
  -o "$APP/Terminus"

# ld64.lld drops the arm64e CPU subtype when writing the output header: the
# code is compiled for arm64e (input .o files carry CPU_SUBTYPE_ARM64E = 2)
# but the linked header declares CPU_SUBTYPE_ARM64_ALL = 0. Restore it, and
# verify rather than assume.
python3 - "$APP/Terminus" <<'PYEOF'
import struct, sys
path = sys.argv[1]
with open(path, "r+b") as f:
    hdr = f.read(12)
    magic, cputype, cpusubtype = struct.unpack("<Iii", hdr)
    if magic not in (0xfeedfacf, 0xcffaedfe):
        sys.exit("not a Mach-O 64 file: magic=%08x" % magic)
    if cputype != 0x0100000c:
        sys.exit("unexpected cputype: %d" % cputype)
    f.seek(8)
    f.write(struct.pack("<i", 2))
    f.seek(0)
    check = struct.unpack("<Iii", f.read(12))[2]
print("cpusubtype: 0 -> %d (CPU_SUBTYPE_ARM64E)" % check)
PYEOF

echo "== verify =="
file "$APP/Terminus"

echo "== bundle =="
cp "$REPO/src/info.plist" "$APP/Info.plist"
for t in "$REPO"/resources/*.hwx; do cp "$t" "$APP/"; done
printf 'APPL????' > "$APP/PkgInfo"

echo "== package =="
( cd "$WORK" && zip -qry "$OUT" Payload )
echo "built: $OUT"
ls -lh "$OUT"
echo
echo "verify with:"
echo "  unzip -l '$OUT' | grep 'Payload/Terminus.app/Terminus$'"
rm -rf "$WORK"
