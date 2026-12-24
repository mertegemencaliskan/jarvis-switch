#!/bin/bash
# Copy the app into its own public repository, jarvis-app, at this version. The source stays here in mobile/.
#   scripts/publish_app.sh          copy, test, commit, tag, push (release.sh does this by itself)
#   scripts/publish_app.sh --copy   copy and test only
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${JARVIS_APP_DIR:-$HOME/Developer/public_oss/jarvis-app}"
V="$(cat "$ROOT/VERSION")"
[ "${1:-}" = --copy ] || git -C "$APP" pull --ff-only -q
mkdir -p "$APP/mobile" "$APP/examples"
/usr/bin/rsync -a --delete --exclude __pycache__ --exclude test_panel.py "$ROOT/mobile/" "$APP/mobile/"
cp "$ROOT/examples/app.example.json" "$APP/examples/"; cp "$ROOT/LICENSE" "$ROOT/VERSION" "$APP/"; cp "$ROOT/docs/app.png" "$APP/docs/"
(cd "$APP/mobile" && /usr/bin/python3 -B test_app.py 2>&1 | tail -1)
[ "${1:-}" = --copy ] && exit 0
cd "$APP"; git add -A; git diff --cached --quiet || git commit -qm "Jarvis App $V"
git rev-parse -q --verify "v$V" >/dev/null || git tag -a "v$V" -m "v$V"
git push -q origin main "v$V"
echo "jarvis-app is at $V"
