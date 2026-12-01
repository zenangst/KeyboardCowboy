#!/bin/sh
set -eu

mode=--tap-hold
case "${1:-}" in
  --escape) mode=--escape-tap-hold ;;
  --build-only|'') ;;
  *) echo "Usage: sh $0 [--build-only | --escape]" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "Usage: sh $0 [--build-only | --escape]" >&2; exit 2; }

package=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
swift build --package-path "$package" -c release --product ModifierFlagsProbe >&2
bin=$(swift build --package-path "$package" -c release --show-bin-path)
app="$package/.build/Keyboard Cowboy Modifier Probe.app"
mkdir -p "$app/Contents/MacOS"
cp "$bin/ModifierFlagsProbe" "$app/Contents/MacOS/ModifierFlagsProbe"
cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>org.keyboardcowboy.modifier-tap-hold-probe</string>
  <key>CFBundleExecutable</key>
  <string>ModifierFlagsProbe</string>
  <key>CFBundleName</key>
  <string>Keyboard Cowboy Modifier Probe</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
</dict>
</plist>
EOF
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
printf '%s\n' "$app"
[ "${1:-}" != --build-only ] || exit 0

scratch=$(mktemp -d "${TMPDIR:-/tmp}/kc-modifier-tap.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
open_status=0
# A quick app exit can make open's wait fail even though the app wrote its result.
/usr/bin/open -n -W "$app" --args "$mode" "$scratch/result" || open_status=$?
if [ ! -f "$scratch/result" ]; then
  echo "Modifier probe exited without a result (open status: $open_status)." >&2
  exit 1
fi
cat "$scratch/result"
grep -q '^PASS: ' "$scratch/result"
