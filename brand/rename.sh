#!/bin/zsh
# Swaps the app's name everywhere people see it, and nowhere else.
#   brand/rename.sh <old> <new>        brand/rename.sh OldName NewName
# To undo, run it again with the two names the other way round.
# It touches whole words only. "Harbor" is refused on both sides: it still names the code, the saved data and the original project.
# The word on the Top Shelf pictures is drawn, so run brand/apply-icon.sh afterwards.
set -euo pipefail
[[ $# == 2 && -n $1 && -n $2 && $1 != $2 ]] || { sed -n '2,6s/^# \{0,1\}//p' $0; exit 2 }
cd "${0:A:h:h}"
exec python3 - "$1" "$2" <<'PY'
import re, subprocess, sys

old, new = sys.argv[1:]
for name in (old, new):
    # Anything else could break a Swift string, a shell script, the plist or a file name.
    if not re.fullmatch(r"[^\W_]+(?:[ -][^\W_]+)*", name):
        sys.exit(f'"{name}": use letters and digits, with single spaces or hyphens between words.')
    if re.search(r"harbor", name, re.I):
        sys.exit("Harbor is also the name in the code and of the original project, so it cannot be swapped safely.")

def word(name):
    return re.compile(rf"(?<!\w){re.escape(name)}(?!\w)")

listed = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], capture_output=True, check=True)
texts = {}
for path in sorted(set(listed.stdout.decode().split("\0")) - {"", "LICENSE", "brand/rename.sh"}):
    try:
        with open(path, encoding="utf-8", newline="") as file: texts[path] = file.read()
    except (UnicodeDecodeError, FileNotFoundError, IsADirectoryError):
        pass

# A word that is already there could not be told apart when swapping back.
taken = [path for path, text in texts.items() if word(new).search(text)]
if taken:
    sys.exit(f'"{new}" is already used, so this could not be undone:\n  ' + "\n  ".join(taken[:10]))

total = files = 0
for path, text in texts.items():
    text, count = word(old).subn(lambda _: new, text)
    if count:
        with open(path, "w", encoding="utf-8", newline="") as file: file.write(text)
        total += count; files += 1
if not total:
    sys.exit(f'"{old}" was not found.')
print(f"{old} -> {new}: {total} places in {files} files. Now run brand/apply-icon.sh, then build.")
articles = [path for path in texts if re.search(rf"\b[Aa]n? {re.escape(new)}(?!\w)", open(path, encoding="utf-8").read())]
if articles:
    print("Check a/an before the name in:\n  " + "\n  ".join(articles))
PY
