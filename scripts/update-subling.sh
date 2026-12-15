#!/bin/zsh
# Brings Harbor's copy of Subling's JavaScript (HarborTV/Resources/Subling) up to date.
# Usage: scripts/update-subling.sh <path to Subling>
#
# Copies only what runs on Apple TV, unchanged: the background scripts in the order background.js loads them
# (so a new one comes along by itself; Anki is left out) and a few of the page's. The order goes into load.txt,
# which Services/Subling/SublingEngine.swift reads. tv-shim.js and tv-engine.js are Harbor's own and stay.
set -e
[ -n "$1" ] || { echo "Usage: $0 <path to Subling>" >&2; exit 1 }
src="${1:a}/src"
to="${0:a:h:h}/HarborTV/Resources/Subling"
[ -f "$src/bg/background.js" ] || { echo "There is no Subling at $1" >&2; exit 1 }

typeset -a files order
files=(${(f)"$(perl -0ne 'if (/importScripts\(([^)]*)\)/) { print "$_\n" for grep { !m{(^|/)anki\.js$} } $1 =~ /[\x27"]([^\x27"]+)[\x27"]/g }' "$src/bg/background.js")"})
[ ${#files} -gt 5 ] || { echo "background.js no longer says what it loads; fix this script" >&2; exit 1 }
files=(bg/${^files} content/parse.js content/tokenize.js content/kana.js content/made-lines.js bg/background.js)
for f in $files; do [ -f "$src/$f" ] || { echo "Missing: $src/$f" >&2; exit 1 }; done

# What an older copy had and this one doesn't load any more.
for old in "$to"/*.js; do [[ ${old:t} == tv-* ]] || rm "$old"; done
order=(tv-shim)
for f in $files; do cp "$src/$f" "$to/"; order+=(${${f:t}%.js}); done
cp "$src/../LICENSE" "$to/LICENSE"
order+=(tv-engine)
print -l $order > "$to/load.txt"

version=$(perl -ne 'if (/"version":\s*"([^"]+)"/) { print $1; last }' "$src/../package.json")
perl -pi -e "s/getManifest: \(\) => \(\{ version: '[^']*' \}\)/getManifest: () => ({ version: '$version' })/; s/are Subling [0-9.]+\x27s own/are Subling $version\x27s own/" "$to/tv-shim.js"
echo "Subling $version: ${#files} files"
