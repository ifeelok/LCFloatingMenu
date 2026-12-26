#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUT="${1:-$ROOT/dist/LCFloatingMenu.dylib}"
mkdir -p "$(dirname "$OUT")"

BUILD_COMMIT="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"
case "$BUILD_COMMIT" in
    *[!0-9a-f]*|"") BUILD_COMMIT="unknown" ;;
esac
BUILD_COMMIT_FLAG="-DFM_BUILD_COMMIT=@\"$BUILD_COMMIT\""

xcrun clang "$BUILD_COMMIT_FLAG" -arch arm64 -isysroot "$SDK" -miphoneos-version-min=16.0 \
    -fobjc-arc -O2 -dynamiclib \
    -framework Foundation -framework UIKit -framework QuartzCore \
    -framework CoreGraphics -framework Security -framework LocalAuthentication \
    -install_name '@rpath/LCFloatingMenu.dylib' \
    "$ROOT/LCOrbit/Core/LCOrbitCore.m" \
    "$ROOT/LCOrbit/Core/LCOrbitHost.m" \
    "$ROOT/LCOrbit/Core/LCOrbitGuestUIKitDiagnostics.m" \
    "$ROOT/LCOrbit/Core/LCOrbitGuestService.m" \
    "$ROOT/LCOrbit/Core/LCOrbitMultitask.m" \
    "$ROOT/LCOrbit/Core/LCOrbitAutomaticPiP.m" \
    "$ROOT/LCOrbit/Core/LCOrbitMultitaskUI.m" \
    "$ROOT/LCOrbit/Core/LCOrbitTaskSwitcher.m" \
    "$ROOT/LCOrbit/Core/LCOrbitHostSettings.m" \
    "$ROOT/LCOrbit/Core/LCOrbitEventBus.m" \
    "$ROOT/LCOrbit/Core/LCOrbitOverlayManager.m" \
    "$ROOT/LCOrbit/Core/LCOrbitStorage.m" \
    "$ROOT/LCOrbit/Core/LCOrbitGitHub.m" \
    "$ROOT/LCOrbit/Core/LCOrbitUpdateRelease.m" \
    "$ROOT/LCOrbit/Core/LCOrbitLog.m" \
    "$ROOT/LCOrbit/Core/LCOrbitTweakAudit.m" \
    "$ROOT/LCOrbit/Core/LCOrbitTweakSync.m" \
    "$ROOT/LCOrbit/Core/LCOrbitTweakCenter.m" \
    "$ROOT/LCOrbit/Core/LCOrbitPluginUpdater.m" \
    "$ROOT/LCOrbit/Core/LCOrbitTweakCenterViews.m" \
    "$ROOT/LCOrbit/Core/LCOrbitSharedTweaksViewController.m" \
    "$ROOT/LCOrbit/Core/LCOrbitLogViewer.m" \
    "$ROOT/LCFloatingMenu/LCFloatingMenu.m" \
    "$ROOT/LCFloatingMenu/FMVisibilityGesture.m" \
    -o "$OUT"

python3 "$ROOT/scripts/verify_visibility.py" "$ROOT"
codesign --force --sign - "$OUT"
python3 "$ROOT/scripts/verify_macho.py" "$OUT"
(cd "$(dirname "$OUT")" && shasum -a 256 "$(basename "$OUT")" > SHA256SUMS.txt)
cat "$(dirname "$OUT")/SHA256SUMS.txt"
