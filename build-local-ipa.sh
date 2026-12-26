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

# The SDK and compiler are discovered rather than hardcoded, because a normal
# Xcode-derived SDK tree and a standalone iPhoneOS*.sdk tree put the same
# headers at different depths. Override either with SDK=... or CLANG=....
find_sdk() {
  local c
  for c in \
    "${SDK:-}" \
    "$HOME/.cache/xtool/darwin-iPhoneOS27.2.xtoolsdk/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.2.sdk" \
    "$HOME/sdk-dl/sdk/iPhoneOS27.2.sdk"
  do
    [ -n "$c" ] && [ -f "$c/SDKSettings.plist" ] && { printf '%s\n' "$c"; return 0; }
  done
  # Last resort: any iPhoneOS 27.x SDK already on disk.
  find "$HOME" -maxdepth 6 -type d -name "iPhoneOS27.*.sdk" \
       -path "*SDKs*" -print -quit 2>/dev/null
}
SDK="$(find_sdk)"
CLANG="${CLANG:-$(command -v clang)}"
MIN_IOS="27.0"
BUNDLE_ID="com.0xjohnny.Terminus"

# The agent shell injects a libstdc++ that breaks a swiftlang clang.
unset LD_LIBRARY_PATH || true

die() { echo "FATAL: $*" >&2; exit 1; }

[ -n "$SDK" ] && [ -d "$SDK" ] || die "no iOS SDK found (set SDK=...)"
[ -n "$CLANG" ] && [ -x "$CLANG" ] || die "no clang found (set CLANG=...)"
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
  "$REPO/sources/krw/a14_capture.m"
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
  # Plain arm64, deliberately. Nothing in this app uses pointer
  # authentication, A14 and every supported SoC execute arm64 natively, and
  # ld64.lld cannot emit ARM64_RELOC_AUTHENTICATED_POINTER at all. A header
  # patched to claim the arm64e ptrauth ABI installs and then crashes in dyld,
  # because the code links __stubs/__la_symbol_ptr rather than
  # __auth_stubs/__auth_got. An honest arm64 binary is what actually runs.
  -target arm64-apple-ios$MIN_IOS
  -isysroot "$SDK"
  -O2 -DNDEBUG
  -fobjc-arc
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
# Use an LLD Mach-O linker. The xtool Darwin SDK ships one; so does the system
# packaging here, so discover rather than hardcode a single location.
TOOLSET="$HOME/.cache/xtool/darwin-iPhoneOS27.2.xtoolsdk/toolset/bin"
LD64=""
for c in "${LD64_BIN:-}" \
         "$TOOLSET/orig/ld64.lld" \
         "$TOOLSET/ld64.lld" \
         "$(command -v ld64.lld 2>/dev/null)" \
         "$HOME/.local/share/swiftly/toolchains/6.4.1/usr/bin/ld64.lld"
do
  [ -n "$c" ] && [ -x "$c" ] && { LD64="$c"; break; }
done
[ -n "$LD64" ] || die "no ld64.lld found (set LD64_BIN=...)"
echo "  LD64 $LD64"

"$CLANG" "${COMMON[@]}" \
  -fuse-ld="$LD64" \
  "${OBJS[@]}" \
  -framework UIKit -framework Foundation -framework IOKit \
  -framework CoreFoundation -framework Security -framework SystemConfiguration \
  -lcompression -lz \
  -Wl,-arch,arm64 \
  -Wl,-platform_version,ios,$MIN_IOS,$MIN_IOS \
  -Wl,-e,_main \
  -o "$APP/Terminus"

# Assert the header rather than rewriting it. ld64.lld writes what was asked
# for, so a mismatch here means the flags above drifted -- not something to
# paper over with a byte patch (that is exactly what failed on hardware).
python3 - "$APP/Terminus" <<'PYEOF'
import struct, sys
path = sys.argv[1]
with open(path, "rb") as f:
    magic, cputype, cpusubtype = struct.unpack("<Iii", f.read(12))
if magic != 0xfeedfacf:
    sys.exit("not a Mach-O 64 little-endian file: magic=%08x" % magic)
if cputype != 0x0100000c:
    sys.exit("unexpected cputype: %#x (want 0x0100000c ARM64)" % cputype)
if cpusubtype != 0:
    sys.exit("unexpected cpusubtype: %#x (want 0 CPU_SUBTYPE_ARM64_ALL)" % cpusubtype)
print("header: arm64 / cpusubtype 0x%08x (ARM64_ALL)" % cpusubtype)
PYEOF

echo "== verify =="
file "$APP/Terminus"

echo "== bundle =="
# src/info.plist is an Xcode template: CFBundleExecutable, CFBundleIdentifier
# and CFBundleName are $(...) build variables that xcodebuild substitutes.
# We have no xcodebuild, so substitute them here. Shipping the raw template
# makes the app unusable: Sideloadly rejects it with bundle_name_missing /
# "executable_name" and Apple rejects the identifier.
python3 - "$REPO/src/info.plist" "$APP/Info.plist" "$BUNDLE_ID" <<'PYEOF'
import os, plistlib, sys
src, dst, bundle_id = sys.argv[1], sys.argv[2], sys.argv[3]
d = plistlib.load(open(src, "rb"))
subst = {
    "$(EXECUTABLE_NAME)": "Terminus",
    "$(PRODUCT_NAME)": "Terminus",
    "$(PRODUCT_BUNDLE_IDENTIFIER)": bundle_id,
}
for k, v in list(d.items()):
    if isinstance(v, str) and v in subst:
        d[k] = subst[v]
d["CFBundleExecutable"] = "Terminus"
d["CFBundleName"] = "Terminus"
d["CFBundleIdentifier"] = bundle_id
# xcodebuild derives MinimumOSVersion from IPHONEOS_DEPLOYMENT_TARGET and
# injects it; a manual bundle has to state it. Without it the app carries no
# declared floor at all, which is not a configuration App Store or the
# installer is exercised against.
d["MinimumOSVersion"] = os.environ.get("MIN_IOS", "27.0")
# There is no actool in this toolchain, so src/assets.xcassets is never
# compiled and no icon keys survive. Without them the home screen shows a
# blank icon. Loose PNGs plus explicit CFBundleIcons fix that with no new
# build dependency (see doc section 13.2).
d["CFBundleIconFiles"] = ["appicon60x60"]
d["CFBundleIcons"] = {
    "CFBundlePrimaryIcon": {
        "CFBundleIconFiles": ["appicon60x60"],
        "CFBundleIconName": "AppIcon",
    }
}
missing = [k for k in ("CFBundleExecutable", "CFBundleIdentifier", "CFBundleName")
           if not d.get(k) or str(d[k]).startswith("$(")]
if missing:
    sys.exit("unsubstituted build variables remain: %s" % missing)
plistlib.dump(d, open(dst, "wb"))
print("Info.plist: CFBundleIdentifier=%s CFBundleExecutable=%s"
      % (d["CFBundleIdentifier"], d["CFBundleExecutable"]))
PYEOF
for t in "$REPO"/resources/*.hwx; do cp "$t" "$APP/"; done
for p in "$REPO"/resources/appicon*.png; do
  [ -f "$p" ] || die "icon PNG missing from resources/"
  cp "$p" "$APP/"
done
printf 'APPL????' > "$APP/PkgInfo"

echo "== package =="
( cd "$WORK" && zip -qry "$OUT" Payload )
echo "built: $OUT"
ls -lh "$OUT"
echo
echo "verify with:"
echo "  unzip -l '$OUT' | grep 'Payload/Terminus.app/Terminus$'"
rm -rf "$WORK"
