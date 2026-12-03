#!/bin/sh
# Canonical on-device build: installed native Dashboard, iPad4,5 / iOS 12.5.8.
set -eu
MODE=${1:---install}
case "$MODE" in
  --check|--build-only|--install) ;;
  *) echo "Usage: sh build_cardash.sh [--check|--build-only|--install]" >&2; exit 2 ;;
esac
ROOT=${CARDASH_BUILD_ROOT:-/var/mobile/h109-build}
SRC="$ROOT/car-dash"
CC=/usr/bin/clang-10
SDK="$ROOT/sdks/iPhoneOS12.4.sdk"
APP=/Applications/CarDash.app
OUT="$SRC/CarDash.build.new"
fail() { echo "CARDASH_BUILD_FAILED: $*" >&2; exit 1; }
[ "$(sysctl -n hw.machine)" = "iPad4,5" ] || fail "expected current device iPad4,5"
[ -x "$CC" ] || fail "missing clang-10"
[ -d "$SDK" ] || fail "missing iPhoneOS12.4.sdk"
[ -x /usr/bin/ldid ] || fail "missing ldid"
[ -f "$SRC/main.m" ] || fail "missing car-dash/main.m"
[ -f "$SRC/TRDNetwork.entitlements" ] || fail "missing signing entitlements"
"$CC" --version | sed -n '1,3p'
echo "CARDASH_PROFILE: device=iPad4,5 arch=arm64 min-ios=12.4 sdk=12.4 optimization=O1"
[ "$MODE" != "--check" ] || { echo CARDASH_CHECK_OK; exit 0; }
cd "$SRC"
# Keep flags/frameworks aligned with the verified build_timing.sh.
"$CC" -arch arm64 -miphoneos-version-min=12.4 -isysroot "$SDK" \
  -fobjc-arc -fblocks -O1 -Wno-deprecated-declarations -Wno-arc-performSelector-leaks \
  -framework UIKit -framework Foundation -framework CoreLocation -framework AVFoundation \
  -framework AudioToolbox -framework QuartzCore -framework CoreGraphics -framework ImageIO \
  -framework SystemConfiguration -framework CFNetwork -framework MediaPlayer -framework CoreBluetooth \
  -framework Speech -framework MapKit -framework CoreMedia -framework CoreVideo -lc++ \
  main.m -o "$OUT" || fail "compile/link"
/usr/bin/ldid -S"$SRC/TRDNetwork.entitlements" "$OUT" || fail "sign"
if [ "$MODE" = "--build-only" ]; then
  echo "CARDASH_BUILD_ONLY_OK: $OUT"
  exit 0
fi
[ -f "$APP/CarDash" ] || fail "existing CarDash installation missing"
# Stage and sign before stopping the existing process. Preserve app data/assets.
cp "$OUT" "$APP/CarDash.install.new" || fail "stage binary"
chmod 755 "$APP/CarDash.install.new" || fail "chmod"
cp -p "$APP/CarDash" "$SRC/CarDash.previous" || fail "backup previous binary"
killall CarDash 2>/dev/null || true
mv -f "$APP/CarDash.install.new" "$APP/CarDash" || fail "install"
echo CARDASH_BUILD_OK
