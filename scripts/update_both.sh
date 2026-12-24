#!/bin/bash
# Update the menu-bar app and the phone companion together, then prove that both run the same version.
#   scripts/update_both.sh           install the published Homebrew version on both (the checkout must be at that version)
#   scripts/update_both.sh --local   install this checkout on both, before it is published
#   scripts/update_both.sh --check   only compare; exit 1 if they differ
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MENU="$(brew --prefix jarvis-switch)/JarvisSwitch.app"
PHONE="$HOME/Library/Application Support/jarvis_switch_mobile"
PLIST="$HOME/Library/LaunchAgents/com.jarvis.switch.mobile.plist"
MENU_JOB="gui/$(id -u)/sh.brew.jarvis-switch"
BACKUPS="${JARVIS_SWITCH_BACKUPS:-$HOME/Library/Application Support/jarvis_switch_mobile/backups}"
version() { "$1/Contents/MacOS/JarvisSwitch" --version; }

check() {
  local menu phone f bad=0
  menu="$(version "$MENU")"; phone="$(version "$PHONE/JarvisSwitch.app")"
  echo "menu bar $menu, phone $phone"
  [ "$menu" = "$phone" ] || { echo "DIFFERENT versions"; bad=1; }
  if [ "$phone" = "$(cat "$ROOT/VERSION")" ]; then
    for f in "$ROOT"/mobile/web/*; do cmp -s "$f" "$PHONE/web/$(basename "$f")" || { echo "phone page differs: $(basename "$f")"; bad=1; }; done
    for f in server.py assistant.py; do cmp -s "$ROOT/mobile/$f" "$PHONE/$f" || { echo "phone server differs: $f"; bad=1; }; done
  fi
  /bin/launchctl print "$MENU_JOB" | grep -q "state = running" || { echo "menu-bar app is not running"; bad=1; }
  /bin/launchctl print "gui/$(id -u)/com.jarvis.switch.mobile" | grep -q "state = running" || { echo "phone service is not running"; bad=1; }
  [ $bad = 0 ] && echo "Both run the same version."
  return $bad
}

case "${1:-}" in
  --check) check; exit ;;
  --local)
    "$ROOT/scripts/test.sh" >/dev/null
    build="$(mktemp -d)"; trap 'rm -rf "$build"' EXIT
    "$ROOT/scripts/build.sh" "$build" >/dev/null
    /usr/bin/python3 "$ROOT/mobile/test_panel.py" "$build/JarvisSwitch.app/Contents/MacOS/JarvisSwitch"
    /usr/bin/python3 -B "$ROOT/mobile/test_app.py" 2>&1 | tail -1
    old="$BACKUPS/menu_bar_$(date +%Y%m%d_%H%M%S)"; mkdir -p "$old"; /usr/bin/ditto "$MENU" "$old/JarvisSwitch.app"
    echo "way back: ditto \"$old/JarvisSwitch.app\" \"$MENU\""
    /usr/bin/ditto "$build/JarvisSwitch.app" "$MENU" ;;
  "")
    brew update -q; brew upgrade jarvis-switch || true
    [ "$(version "$MENU")" = "$(cat "$ROOT/VERSION")" ] || { echo "Homebrew has $(version "$MENU"), this checkout $(cat "$ROOT/VERSION"): pull first"; exit 1; } ;;
  *) echo "usage: scripts/update_both.sh [--local|--check]"; exit 2 ;;
esac
/bin/launchctl kickstart -k "$MENU_JOB"
arg() { /usr/bin/python3 -c "import plistlib,sys;a=plistlib.load(open(sys.argv[1],'rb'))['ProgramArguments'];print(a[a.index(sys.argv[2])+1] if sys.argv[2] in a else '')" "$PLIST" "$1"; }
bash "$ROOT/mobile/install.sh" "$(arg --cron-db)" "$(arg --session-db)" "$(arg --interface)" "$(arg --port)" "$(arg --metrics-dir)"
sleep 3
check
