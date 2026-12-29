#!/usr/bin/env bash
# Package the checked-in HarmonyOS bird for desktop browsers and OS masks.
set -euo pipefail
cd "$(dirname "$0")/.."
media=../harmony/AppScope/resources/base/media
tmp=$(mktemp -d)
trap 'rm -f "$tmp"/{16,32,48}.png && rmdir "$tmp"' EXIT
for px in 16 32 48; do
  rsvg-convert -w "$px" -h "$px" public/finch.svg -o "$tmp/$px.png"
done
magick "$tmp"/{16,32,48}.png -strip public/favicon.ico
# Extra breathing room for circular and squircle launcher masks.
rsvg-convert --page-width 512 --page-height 512 --width 360 --height 360 \
  --left 80 --top 68 -b '#fff8e6' "$media/finch.svg" -o public/finch-maskable.png
