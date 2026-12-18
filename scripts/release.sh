#!/bin/zsh
# Makes a release of Harbor for Apple TV on GitHub.
#
#   scripts/release.sh beta   [version] [--notes-file FILE] [--dry-run]   # pre-release vX.Y.Z-beta.N
#   scripts/release.sh public [version] [--notes-file FILE] [--dry-run]   # release vX.Y.Z, marked latest
#
# beta:   the next beta of the current version (1.3.0-beta.1 -> 1.3.0-beta.2), or 1.(minor+1).0-beta.1 after a public one.
# public: the current beta without its suffix (1.3.0-beta.2 -> 1.3.0), or the next patch after a public one.
# It bumps the version and build number in project.yml, builds dist/HarborTV.ipa (scripts/make-ipa.sh), commits the
# bump, pushes, and makes the GitHub release. The app reads releases from GitHub itself (Settings > Updates).
# Without --dry-run it only runs with HARBOR_RELEASE_OK=1 set, so nothing releases by accident.
set -euo pipefail
cd "$(dirname "$0")/.."

repo=dynnx/HarborTV
asset=HarborTV.ipa
project=HarborTV.xcodeproj
plist=HarborTV/Resources/Info.plist
# No AltStore source for the TV app.
feeds=0

usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
die() { print -u2 "release: $*"; exit 1; }

channel="" wanted="" dry=0 notes_file=""
while (( $# )); do
  case $1 in
    beta|public) channel=$1 ;;
    --dry-run) dry=1 ;;
    --notes-file) shift; notes_file=${1:-} ;;
    -h|--help) usage ;;
    [0-9]*) wanted=$1 ;;
    *) usage ;;
  esac
  shift
done
[[ -n $channel ]] || usage
if (( ! dry )) && [[ ${HARBOR_RELEASE_OK:-} != 1 ]]; then
  die "refusing to release without HARBOR_RELEASE_OK=1 (or try --dry-run)"
fi

# Prints a step; runs it unless this is a dry run.
run() {
  print -r -- "+ ${(j: :)${(q-)@}}"
  (( dry )) || "$@"
}

# --- Versions -------------------------------------------------------------------------------------------------------
setting() { sed -n "s/^    $1: \"\\(.*\\)\"\$/\\1/p" project.yml | head -1; }
marketing=$(setting MARKETING_VERSION)
build=$(setting CURRENT_PROJECT_VERSION)
current=$(setting HARBOR_VERSION)
[[ -z $current || $current == '$(MARKETING_VERSION)' ]] && current=$marketing
[[ -n $marketing && -n $build ]] || die "MARKETING_VERSION / CURRENT_PROJECT_VERSION not found in project.yml"

pattern='^([0-9]+)\.([0-9]+)\.([0-9]+)(-beta\.([0-9]+))?$'
# A sortable key: betas sort before the public version of the same number.
vkey() {
  [[ $1 =~ $pattern ]] || die "not a version: $1"
  printf '%06d.%06d.%06d.%06d' $match[1] $match[2] $match[3] ${match[5]:-999999}
}
[[ $current =~ $pattern ]] || die "current version '$current' is not X.Y.Z or X.Y.Z-beta.N"
major=$match[1] minor=$match[2] patch=$match[3] betan=${match[5]:-}

if [[ -n $wanted ]]; then
  next=$wanted
  [[ $next =~ $pattern ]] || die "not a version: $next"
  [[ $channel == beta && -z ${match[5]:-} ]] && die "a beta version needs -beta.N"
  [[ $channel == public && -n ${match[5]:-} ]] && die "a public version has no -beta suffix"
elif [[ $channel == beta ]]; then
  if [[ -n $betan ]]; then next="$major.$minor.$patch-beta.$((betan + 1))"; else next="$major.$((minor + 1)).0-beta.1"; fi
else
  if [[ -n $betan ]]; then next="$major.$minor.$patch"; else next="$major.$minor.$((patch + 1))"; fi
fi
[[ $(vkey $next) > $(vkey $current) ]] || die "$next is not newer than $current"
[[ $next =~ $pattern ]]
next_marketing="$match[1].$match[2].$match[3]"
next_build=$((build + 1))
tag="v$next"
today=$(date +%Y-%m-%d)

print "Harbor for Apple TV: $current (build $build) -> $next (build $next_build), $channel"

# --- Checks ---------------------------------------------------------------------------------------------------------
git rev-parse -q --verify "refs/tags/$tag" >/dev/null && die "tag $tag already exists"
if ! git diff --quiet HEAD -- || [[ -n $(git ls-files --others --exclude-standard) ]]; then
  if (( dry )); then print "warning: the working tree has changes; a real release refuses (ALLOW_DIRTY=1 overrides)"
  elif [[ ${ALLOW_DIRTY:-} != 1 ]]; then die "the working tree has uncommitted changes; commit them first (or ALLOW_DIRTY=1)"; fi
fi
branch=$(git branch --show-current)
[[ $branch == main ]] || print "warning: releasing from branch '$branch', not main"

# --- Notes ----------------------------------------------------------------------------------------------------------
notes=$(mktemp -t harbor-notes)
trap 'rm -f "$notes"' EXIT
if [[ -n $notes_file ]]; then
  cp "$notes_file" "$notes"
else
  last=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true)
  git log --no-merges --format='- %s' ${last:+$last..}HEAD > "$notes"
  [[ -s $notes ]] || print "Small fixes." > "$notes"
fi
print "Notes:"; sed 's/^/  /' "$notes"

# --- Bump, build ----------------------------------------------------------------------------------------------------
bump() {
  sed -i '' -e "s/^    MARKETING_VERSION: \".*\"\$/    MARKETING_VERSION: \"$next_marketing\"/" \
            -e "s/^    CURRENT_PROJECT_VERSION: \".*\"\$/    CURRENT_PROJECT_VERSION: \"$next_build\"/" \
            -e "s/^    HARBOR_VERSION: \".*\"\$/    HARBOR_VERSION: \"$next\"/" project.yml
  grep -q "HARBOR_VERSION: \"$next\"" project.yml || die "could not set HARBOR_VERSION in project.yml"
}
run bump
run xcodegen generate --quiet
run env HARBOR_VERSION="$next" scripts/make-ipa.sh
size=0
(( dry )) || size=$(stat -f%z "dist/$asset")

# --- AltStore / SideStore sources -----------------------------------------------------------------------------------
feed() {
  python3 -I - "$1" "$next" "$next_marketing" "$next_build" "$today" "$notes" "$size" "$repo" "$tag" "$asset" "$dry" <<'PY'
import json, sys
path, full, marketing, build, date, notes, size, repo, tag, asset, dry = sys.argv[1:]
text = open(notes).read().strip()
if "-beta." in full:
    text = f"Beta {full.split('-beta.')[1]} of {marketing}.\n\n{text}"
entry = {"version": marketing, "buildVersion": build, "marketingVersion": full, "date": date,
         "localizedDescription": text, "downloadURL": f"https://github.com/{repo}/releases/download/{tag}/{asset}",
         "size": int(size), "minOSVersion": "18.0"}
if dry == "1":
    print(f"  {path} gets:", json.dumps(entry, ensure_ascii=False))
    sys.exit()
source = json.load(open(path))
versions = source["apps"][0]["versions"]
versions[:] = [v for v in versions if not (v.get("version") == marketing and v.get("buildVersion") == build)]
versions.insert(0, entry)
with open(path, "w") as f:
    json.dump(source, f, indent=2, ensure_ascii=False)
    f.write("\n")
PY
}
if (( feeds )); then
  print "+ add $next to altstore-beta.json"; feed altstore-beta.json
  if [[ $channel == public ]]; then print "+ add $next to altstore.json"; feed altstore.json; fi
fi

# --- Commit, push, release ------------------------------------------------------------------------------------------
files=(project.yml $project/project.pbxproj $plist)
(( feeds )) && files+=(altstore-beta.json) && [[ $channel == public ]] && files+=(altstore.json)
run git add -- $files
run git commit -m "Release $tag"
run git push origin HEAD
if [[ $channel == beta ]]; then flags=(--prerelease --latest=false); else flags=(--latest); fi
run gh release create "$tag" "dist/$asset" --repo "$repo" --target "$branch" --title "Harbor $next" --notes-file "$notes" $flags
(( dry )) && print "Dry run: nothing was changed." || print "Released $tag: https://github.com/$repo/releases/tag/$tag"
