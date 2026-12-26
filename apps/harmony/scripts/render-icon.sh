#!/usr/bin/env bash
# Regenerate the packaged PNG layers and the matching square AppGallery upload.
set -euo pipefail
cd "$(dirname "$0")/.."
media=AppScope/resources/base/media
mkdir -p build/store
paper='#fff8e6'
# Keep the bird clear of the launcher mask. Both layers fill the square canvas.
canvas=(--page-width 1024 --page-height 1024)
bird=("${canvas[@]}" --width 800 --height 800 --left 120 --top 95)
rsvg-convert "${bird[@]}" "$media/finch.svg" -o "$media/finch_foreground.png"
printf '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024"/>' |
  rsvg-convert -b "$paper" -o "$media/finch_background.png"
rsvg-convert "${bird[@]}" -b "$paper" "$media/finch.svg" -o build/store/Jotfinch.png
