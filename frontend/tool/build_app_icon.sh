#!/usr/bin/env bash
# Regenerates the Android launcher resources from the SVGs in tool/app_icon/.
# Needs rsvg-convert (librsvg). Run from anywhere; writes into android/app/src/main/res.
#
#   adaptive-foreground.svg  cover gradient mark, raised 3.5 dp, 108 dp canvas
#   notification-mono.svg    white silhouette for the status bar (24 dp)
#   launcher-squircle.svg    legacy (pre Android 8) tile
#
# The themed (monochrome) layer is the foreground with the gradient swapped for
# white, so it shares the foreground's silhouette and raise exactly.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
res="$here/../android/app/src/main/res"
src="$here/app_icon"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

sed -E 's/fill="url\(#ag\)"/fill="#fff"/' "$src/adaptive-foreground.svg" > "$tmp/monochrome.svg"

render() { rsvg-convert -w "$2" -h "$2" "$1" -o "$3"; }

# Android reads only the alpha of the themed and status-bar layers, and the
# status bar requires pure white. Antialiasing leaves near-white fringes, so
# force every non-transparent pixel to exactly #FFFFFF (needs Pillow).
whiten() {
  python3 -I - "$@" <<'PY'
import sys
from PIL import Image
for path in sys.argv[1:]:
    alpha = Image.open(path).convert("RGBA").getchannel("A")
    white = Image.new("RGBA", alpha.size, (255, 255, 255, 255))
    white.putalpha(alpha)
    white.save(path)
PY
}

for d in mdpi:1 hdpi:1.5 xhdpi:2 xxhdpi:3 xxxhdpi:4; do
  name="${d%%:*}"; scale="${d##*:}"
  mkdir -p "$res/drawable-$name" "$res/mipmap-$name"
  px() { awk -v s="$scale" -v b="$1" 'BEGIN { printf "%d", b * s + 0.5 }'; }
  render "$src/adaptive-foreground.svg" "$(px 108)" "$res/drawable-$name/ic_launcher_foreground.png"
  render "$tmp/monochrome.svg" "$(px 108)" "$res/drawable-$name/ic_launcher_monochrome.png"
  render "$src/notification-mono.svg" "$(px 24)" "$res/drawable-$name/ic_stat_tempo.png"
  render "$src/launcher-squircle.svg" "$(px 48)" "$res/mipmap-$name/ic_launcher.png"
  whiten "$res/drawable-$name/ic_launcher_monochrome.png" "$res/drawable-$name/ic_stat_tempo.png"
done
