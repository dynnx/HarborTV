#!/bin/zsh
# Puts the logo everywhere in the Apple TV app: app icon layers, App Store icon, Top Shelf, in-app mark, README icon.
#   brand/apply-icon.sh <mark.svg> <icon.svg>
# mark.svg: one white shape, viewBox 0 0 512 512, clear background. icon.svg: 1024 square, filled to the edges.
# Needs Google Chrome and Python with Pillow. NAME=... changes the word on the Top Shelf.
set -euo pipefail
[[ $# == 2 && -f $1 && -f $2 ]] || { sed -n '2,5s/^# \{0,1\}//p' $0; exit 2 }
exec python3 "${0:A:h}/apply_icon.py" "${1:A}" "${2:A}" "${0:A:h:h}" "${NAME:-Pier}"
