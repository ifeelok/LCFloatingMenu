#!/usr/bin/env python3
"""Regression guard for hideable bead + passive visibility gestures."""
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
menu_path = root / "LCFloatingMenu/LCFloatingMenu.m"
github_path = root / "LCOrbit/Core/LCOrbitGitHub.m"
updater = (root / "LCOrbit/Core/LCOrbitPluginUpdater.m").read_text(encoding="utf-8")
github_h_path = root / "LCOrbit/Core/LCOrbitGitHub.h"
release_path = root / "LCOrbit/Core/LCOrbitUpdateRelease.m"
gesture_path = root / "LCFloatingMenu/FMVisibilityGesture.m"
menu = menu_path.read_text(encoding="utf-8")
github_h = github_h_path.read_text(encoding="utf-8")
overlay_h = (root / "LCOrbit/Core/LCOrbitOverlayManager.h").read_text(encoding="utf-8")
overlay_m = (root / "LCOrbit/Core/LCOrbitOverlayManager.m").read_text(encoding="utf-8")
gesture = gesture_path.read_text(encoding="utf-8")

checks = [
    ("hidden state helper", "static BOOL FMOrbHidden(void)" in menu),
    ("single visibility predicate", menu.count("FMFloatingMenuVisible()") >= 4),
    ("toggle entry", "- (void)toggleOrbHidden" in menu),
    ("gesture bridge", "void FMTriggerVisibilityToggle(void)" in menu),
    ("verified gesture engine", "FMVisibilityGestureEntry" in gesture),
    ("multi-touch passthrough hook", "lc_switcher_isMultipleTouchEnabled" in gesture),
    ("overlay untouched", "touchEventHandler" not in overlay_h and "touchEventHandler" not in overlay_m),
    ("settings keys", all(k in menu for k in ['@"orbHidden"', '@"startHidden"', '@"gestureVisibilityEnabled"', '@"triggerMode"'])),
    ("default visible", 'BoolPref(@"startHidden", NO)' in menu),
    # "Can show but cannot hide" regression: the toggle must be driven by the
    # real bead view, clear staged preferences, and land visibility explicitly
    # instead of relying on draw's morph/pan guards.
    ("view-driven toggle", "self.orb && !self.orb.hidden && self.orb.superview" in menu),
    ("staged value cleared", '[FMStaged removeObjectForKey:Pref(@"orbHidden")]' in menu),
    ("explicit visibility landing", "- (void)applyOrbVisibilityNow" in menu),
    ("toggle uses explicit landing", "[self applyOrbVisibilityNow]" in menu),
    ("gesture windows refreshed", "void FMRefreshVisibilityGestureWindows(void)" in gesture),
    # "Hide never survives a restart" regression. Three separate writes used to
    # force orbHidden=NO: the mount-time migration, 启动时隐藏 turned off, and the
    # startup drain re-applying the previous session's Guest request. Each is guarded.
    ("mount-time overwrite gone", "visibilityDefaultsV2" not in menu),
    ("start-hidden seeded once", "static void FMApplyStartHiddenOnce(void)" in menu
        and "if(hostUI) FMApplyStartHiddenOnce();" in menu),
    ("start-hidden does not unhide", 'if(sw.tag==29) SetPref(@"orbHidden"' not in menu),
    ("guest request idempotent across processes",
        "LCFMBeadToggleApplied" in menu and "FMAppliedGuestToggle" not in menu),
    # Update plumbing must point at this repository only. A hardcoded upstream path
    # left in the download allow-list makes our own release unverifiable.
    ("single release repository", "LCOrbitReleaseRepo" in github_h
        and "LCOrbitReleaseDownloadPrefix" in github_h),
    ("no stale upstream release URLs", all(
        "dompling/LC-SS-widget-export" not in path.read_text(encoding="utf-8")
        for path in (menu_path, github_path, github_h_path, release_path))),
    # The repository is public, so an unusable Token must not be able to block the
    # check: without the credential-free retry a stored Token turns "检查更新" into
    # a permanent "GitHub 拒绝访问".
    ("anonymous retry for a rejected token",
        "allowingAnonymousRetry:YES" in github_path.read_text(encoding="utf-8")
        and "responseIndicatesRateLimit" in github_path.read_text(encoding="utf-8")),
    # The updater must replace the copy TweakLoader actually scans. Before this it
    # wrote <Tweaks>/LCFloatingMenu.dylib while LC only reads <Tweaks>/global/.
    # Invariants: one place reads LC_HOME_PATH, one place names the Tweaks folder, and
    # both installers take their destination from the resolver. If a count grows, an
    # installer started composing the path again and can silently update a dead file.
    ("install target resolves global/", all(
        needle in updater for needle in
        ("pluginDestinationPath", "loadedPluginPath", "global/LCFloatingMenu.dylib"))),
    ("installers never hardcode the path",
        updater.count('getenv("LC_HOME_PATH")') == 1
        and updater.count('@"Documents/Tweaks"') == 1
        and updater.count("[self pluginDestinationPath]") == 2),
]

failed = [label for label, ok in checks if not ok]
if failed:
    print("FAIL: visibility feature missing: " + ", ".join(failed), file=sys.stderr)
    sys.exit(1)
print("PASS: hideable bead + visibility gesture guard")
