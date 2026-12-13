#!/bin/zsh
# Typecheck Swift sources against the tvOS simulator SDK without building the app.
# Usage: scripts/typecheck.sh [dir-or-file ...]   (no arguments = the whole app)
# Files that import Libmpv are skipped unless the MPVKit package has been resolved (then they are included).
cd "$(dirname "$0")/.." || exit 1
if [ $# -eq 0 ]; then set -- HarborTV; fi
typeset -a files
for arg in HarborTV/Core "$@"; do
  if [ -d "$arg" ]; then files+=("${(@f)$(find "$arg" -name '*.swift')}"); else files+=("$arg"); fi
done
files=(${(u)files})
typeset -a keep fw
mpvfw=$(find ~/Library/Developer/Xcode/DerivedData -maxdepth 9 -type d -path '*Libmpv.xcframework/tvos-arm64_x86_64-simulator' 2>/dev/null | head -1)
[ -n "$mpvfw" ] && fw=(-F "$mpvfw")
for f in $files; do
  [ -f "$f" ] || continue
  if [ -z "$mpvfw" ] && grep -q '^import Libmpv' "$f"; then echo "skip (needs Libmpv): $f" >&2; continue; fi
  keep+=("$f")
done
xcrun -sdk appletvsimulator swiftc -typecheck -swift-version 5 -target arm64-apple-tvos18.0-simulator \
  -module-name Harbor -parse-as-library $fw $keep 2>&1 | grep -E 'error|warning: unre|^[^ ].*error' -A3 | head -${TYPECHECK_LINES:-120}
exit ${pipestatus[1]}
