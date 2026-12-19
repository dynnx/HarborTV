#!/bin/zsh
# Makes a release of Pier for Apple TV on GitHub.
#
#   scripts/release.sh beta   [version] [options]   # pre-release vX.Y.Z-beta.N
#   scripts/release.sh public [version] [options]   # release vX.Y.Z, marked latest
#     --prepare           set the version and build the files in dist/; nothing leaves this Mac
#     --prepared          publish exactly the files --prepare made (without either: both, one after the other)
#     --notes-file FILE   the release notes (else the commit titles since the last release)
#     --dry-run           only say what would happen
#
# beta:   the next beta of the current version (1.3.0-beta.1 -> 1.3.0-beta.2), or 1.(minor+1).0-beta.1 after a public one.
# public: the current beta without its suffix (1.3.0-beta.2 -> 1.3.0), or the next patch after a public one.
# Publishing commits the version, pushes the tag, makes the GitHub release with its files, and pushes main last, so
# the README never links to a file that isn't there yet. The app reads releases from GitHub itself (Settings > Updates).
# Publishing only runs with HARBOR_RELEASE_OK=1 set, so nothing releases by accident.
set -euo pipefail
cd "$(dirname "$0")/.."

repo=dynnx/pier-apple-tv
remote=origin
main=main
asset=Pier-AppleTV.ipa
# The same file under its earlier name, which the 1.3.2 app and old links ask for.
old_asset=HarborTV.ipa
project=HarborTV.xcodeproj
plist=HarborTV/Resources/Info.plist
files=(project.yml $project/project.pbxproj $plist)

usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
die() { print -u2 "release: $*"; exit 1; }

channel="" wanted="" dry=0 notes_file="" mode=both
while (( $# )); do
  case $1 in
    beta|public) channel=$1 ;;
    --dry-run) dry=1 ;;
    --prepare|--prepared)
      [[ $mode == both ]] || die "choose --prepare or --prepared"
      mode=${1#--} ;;
    --notes-file) shift; notes_file=${1:-} ;;
    -h|--help) usage ;;
    [0-9]*) wanted=$1 ;;
    *) usage ;;
  esac
  shift
done
[[ -n $channel ]] || usage
if (( ! dry )) && [[ $mode != prepare && ${HARBOR_RELEASE_OK:-} != 1 ]]; then
  die "refusing to publish without HARBOR_RELEASE_OK=1 (or try --prepare or --dry-run)"
fi

# Prints a step; runs it unless this is a dry run.
run() {
  print -r -- "+ ${(j: :)${(q-)@}}"
  (( dry )) || "$@"
}
# A reason not to go on. A dry run only mentions it.
refuse() {
  if (( dry )); then print "warning: a real run would stop here: $*"; else die "$*"; fi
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
elif [[ $mode == prepared ]]; then
  next=$current
elif [[ $channel == beta ]]; then
  if [[ -n $betan ]]; then next="$major.$minor.$patch-beta.$((betan + 1))"; else next="$major.$((minor + 1)).0-beta.1"; fi
else
  if [[ -n $betan ]]; then next="$major.$minor.$patch"; else next="$major.$minor.$((patch + 1))"; fi
fi
[[ $next =~ $pattern ]] || die "not a version: $next"
[[ $channel == beta && -z ${match[5]:-} ]] && die "$next is not a beta; a beta version needs -beta.N"
[[ $channel == public && -n ${match[5]:-} ]] && die "$next is a beta; a public version has no -beta suffix"
next_marketing="$match[1].$match[2].$match[3]"
if [[ $mode == prepared ]]; then
  [[ $next == $current ]] || refuse "the project says $current, not $next; run --prepare first"
else
  [[ $(vkey $next) > $(vkey $current) ]] || die "$next is not newer than $current"
fi
if [[ $next == $current ]]; then next_build=$build; else next_build=$((build + 1)); fi
tag="v$next"

print "Pier for Apple TV: $current (build $build) -> $next (build $next_build), $channel"

# --- Checks ---------------------------------------------------------------------------------------------------------
tagged=$(git rev-parse -q --verify "refs/tags/$tag^{commit}" || true)
# A publish that stopped half way may be started again with --prepared.
if [[ -n $tagged && ! ( $mode == prepared && $tagged == $(git rev-parse HEAD) ) ]]; then die "tag $tag already exists"; fi
# After --prepare the version files have changed; nothing else may have.
changed=(${(f)"$(git diff --name-only HEAD --; git ls-files --others --exclude-standard)"})
[[ $mode == prepared ]] && changed=(${changed:|files})
if (( $#changed )) && [[ ${ALLOW_DIRTY:-} != 1 ]]; then
  refuse "$#changed uncommitted changes; commit them first (or ALLOW_DIRTY=1)"
fi
if [[ $mode != prepare ]]; then
  there=$(git ls-remote $remote refs/heads/$main | cut -f1)
  if [[ -z $there ]]; then refuse "can't see $main on $remote"
  elif ! git merge-base --is-ancestor $there HEAD 2>/dev/null; then
    refuse "$main on GitHub has commits this branch doesn't; merge them first"
  fi
fi

# --- Notes ----------------------------------------------------------------------------------------------------------
notes=$(mktemp -t pier-notes)
trap 'rm -f "$notes"' EXIT
if [[ -n $notes_file ]]; then
  cp "$notes_file" "$notes"
else
  last=$(git describe --tags --abbrev=0 --match 'v*' --exclude "$tag" 2>/dev/null || true)
  git log --no-merges --invert-grep --grep='^Release v' --format='- %s' ${last:+$last..}HEAD > "$notes"
  [[ -s $notes ]] || print "Small fixes." > "$notes"
fi
if [[ $mode != prepare ]]; then print "Notes:"; sed 's/^/  /' "$notes"; fi

# --- Prepare: version and files -------------------------------------------------------------------------------------
bump() {
  sed -i '' -e "s/^    MARKETING_VERSION: \".*\"\$/    MARKETING_VERSION: \"$next_marketing\"/" \
            -e "s/^    CURRENT_PROJECT_VERSION: \".*\"\$/    CURRENT_PROJECT_VERSION: \"$next_build\"/" \
            -e "s/^    HARBOR_VERSION: \".*\"\$/    HARBOR_VERSION: \"$next\"/" project.yml
  grep -q "HARBOR_VERSION: \"$next\"" project.yml || die "could not set HARBOR_VERSION in project.yml"
}
if [[ $mode != prepared ]]; then
  run bump
  run xcodegen generate --quiet
  run env HARBOR_VERSION="$next" scripts/make-ipa.sh
  run cp "dist/$asset" "dist/$old_asset"
fi

# The files are this version, made after the last change to the app.
check_files() {
  local file inside
  for file in $asset $old_asset; do
    [[ -f dist/$file ]] || { refuse "dist/$file is missing; run --prepare first"; return 0; }
  done
  cmp -s "dist/$asset" "dist/$old_asset" || refuse "dist/$asset and dist/$old_asset are not the same file"
  inside=$(unzip -p "dist/$asset" Payload/Harbor.app/Info.plist | plutil -convert json -o - - |
    python3 -I -c 'import json, sys; i = json.load(sys.stdin); print(i["HarborVersion"], i["CFBundleVersion"])')
  [[ $inside == "$next $next_build" ]] || refuse "dist/$asset holds version and build $inside, not $next $next_build"
  local -a newer
  for file in ${(f)"$(git ls-files -- HarborTV project.yml $project Config)"}; do
    [[ $file -nt dist/$asset ]] && newer+=$file
  done
  if (( $#newer )); then refuse "changed after dist/$asset was built: ${(j:, :)newer[1,5]}"; fi
}
if (( ! dry )) || [[ $mode == prepared ]]; then check_files; fi

if [[ $mode == prepare ]]; then
  if (( dry )); then print "Dry run: nothing was changed."
  else print "Ready: dist/$asset and dist/$old_asset. To publish: HARBOR_RELEASE_OK=1 scripts/release.sh $channel $next --prepared"; fi
  exit 0
fi

# --- Publish: version, tag, release, main ---------------------------------------------------------------------------
if (( dry )) || ! git diff --quiet HEAD -- $files; then
  run git add -- $files
  run git commit -m "Release $tag" -- $files
fi
[[ -n $tagged ]] || run git tag "$tag"
run git push $remote "refs/tags/$tag"
if [[ $channel == beta ]]; then flags=(--prerelease --latest=false); else flags=(--latest); fi
if (( ! dry )) && gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
  print "$tag is on GitHub already; only $main is left to push"
else
  run gh release create "$tag" "dist/$asset" "dist/$old_asset" --repo "$repo" --verify-tag --title "Pier for Apple TV $next" --notes-file "$notes" $flags
fi
run git push $remote "HEAD:refs/heads/$main"
if (( dry )); then print "Dry run: nothing was changed."; else print "Released $tag: https://github.com/$repo/releases/tag/$tag"; fi
