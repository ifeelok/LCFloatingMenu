#!/usr/bin/env bash
# Release-body metadata for the in-app updater.
#
# LCOrbitUpdateRelease only accepts a release whose body carries FM_VERSION and a
# 40-character FM_COMMIT, and whose LCFloatingMenu.dylib asset has a sha256 digest.
# Without those lines the updater reports "发布信息不完整" and refuses our own release,
# so every publish must append this block. notesFromBody() strips it from the text
# shown to the user, keeping the visible notes clean.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(sed -n 's/^#define FM_MENU_VERSION @"\([^"]*\)"/\1/p' \
    "$ROOT/LCFloatingMenu/LCFloatingMenu.m" | head -1)"
COMMIT="$(git -C "$ROOT" rev-parse HEAD)"

[ -n "$VERSION" ] || { echo "release_meta: cannot read FM_MENU_VERSION" >&2; exit 1; }
case "$COMMIT" in
    ""|*[!0-9a-f]*) echo "release_meta: cannot read the source commit" >&2; exit 1 ;;
esac

printf 'FM_VERSION=%s\nFM_COMMIT=%s\nFM_TAG=%s\n' "$VERSION" "$COMMIT" "${1:-}"
