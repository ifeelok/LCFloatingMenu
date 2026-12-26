#!/usr/bin/env python3
"""Regression guard for hideable bead + passive visibility gestures."""
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
menu = (root / "LCFloatingMenu/LCFloatingMenu.m").read_text(encoding="utf-8")
overlay_h = (root / "LCOrbit/Core/LCOrbitOverlayManager.h").read_text(encoding="utf-8")
overlay_m = (root / "LCOrbit/Core/LCOrbitOverlayManager.m").read_text(encoding="utf-8")
gesture = (root / "LCFloatingMenu/FMVisibilityGesture.m").read_text(encoding="utf-8")

checks = [
    ("hidden state helper", "static BOOL FMOrbHidden(void)" in menu),
    ("single visibility predicate", menu.count("FMFloatingMenuVisible()") >= 4),
    ("toggle entry", "- (void)toggleOrbHidden" in menu),
    ("gesture bridge", "void FMTriggerVisibilityToggle(void)" in menu),
    ("verified gesture engine", "FMVisibilityGestureEntry" in (root / "LCFloatingMenu/FMVisibilityGesture.m").read_text(encoding="utf-8")),
    ("multi-touch passthrough hook", "lc_switcher_isMultipleTouchEnabled" in (root / "LCFloatingMenu/FMVisibilityGesture.m").read_text(encoding="utf-8")),
    ("overlay untouched", "touchEventHandler" not in overlay_h and "touchEventHandler" not in overlay_m),
    ("settings keys", all(k in menu for k in ['@"orbHidden"', '@"startHidden"', '@"gestureVisibilityEnabled"', '@"triggerMode"'])),
    ("default visible", 'BoolPref(@"startHidden", NO)' in menu),
    ("hidden-state migration", 'visibilityDefaultsV2' in menu),
    # "Can show but cannot hide" regression: the toggle must be driven by the
    # real bead view, clear staged preferences, and land visibility explicitly
    # instead of relying on draw's morph/pan guards.
    ("view-driven toggle", "self.orb && !self.orb.hidden && self.orb.superview" in menu),
    ("staged value cleared", '[FMStaged removeObjectForKey:Pref(@"orbHidden")]' in menu),
    ("explicit visibility landing", "- (void)applyOrbVisibilityNow" in menu),
    ("toggle uses explicit landing", "[self applyOrbVisibilityNow]" in menu),
    ("gesture windows refreshed", "void FMRefreshVisibilityGestureWindows(void)" in gesture),
]

failed = [label for label, ok in checks if not ok]
if failed:
    print("FAIL: visibility feature missing: " + ", ".join(failed), file=sys.stderr)
    sys.exit(1)
print("PASS: hideable bead + visibility gesture guard")
