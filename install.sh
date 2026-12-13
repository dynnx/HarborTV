#!/bin/zsh
# Builds Harbor TV and puts it on your Apple TV, signed with your own Apple account (a free one works).
#   ./install.sh                 find the Apple TV, build, install, open
#   ./install.sh --device NAME   choose one when there are several
#   ./install.sh --build-only    stop after building
#   ./install.sh --reset         forget the saved team and name (Config/Local.xcconfig)
set -e
self=${0:A}
cd "${self:h}"
PROJECT=HarborTV; SCHEME=HarborTV; PLATFORM=tvOS; KIND="Apple TV"; SUFFIX=tv
say() { print -P "%F{yellow}==>%f $1" }
stop() { print -P "\n%F{red}$1%f" >&2; shift; for l in "$@"; do print -r -- "  $l" >&2; done; exit 1 }

want=""; build_only=0
while [ $# -gt 0 ]; do
  case "$1" in
    --device) want="$2"; shift 2 || stop "--device needs a name." ;;
    --build-only) build_only=1; shift ;;
    --reset) rm -f Config/Local.xcconfig; shift ;;
    -h|--help) sed -n '2,6s/^# \{0,1\}//p' "$self"; exit 0 ;;
    *) stop "Unknown option: $1" "Try ./install.sh --help" ;;
  esac
done

# 1. Xcode
xcodebuild -version >/dev/null 2>&1 || stop "Xcode isn't ready." \
  "1. Install Xcode from the App Store and open it once." \
  "2. If it is installed already, run:  sudo xcode-select -s /Applications/Xcode.app"
major=$(xcodebuild -version | sed -n '1s/[^0-9]*\([0-9]*\).*/\1/p')
[ "$major" -ge 27 ] || stop "Harbor needs Xcode 27 or newer (this is $major)." "Update Xcode in the App Store."

# 2. Whose signature
if ! grep -q '^DEVELOPMENT_TEAM' Config/Local.xcconfig 2>/dev/null; then
  teams=$(defaults export com.apple.dt.Xcode - 2>/dev/null | python3 -c '
import plistlib, sys
try: found = plistlib.loads(sys.stdin.buffer.read()).get("IDEProvisioningTeamByIdentifier", {})
except Exception: found = {}
seen = {}
for group in found.values():
    for t in group:
        if t.get("teamID"): seen[t["teamID"]] = (bool(t.get("isFreeProvisioningTeam")), t.get("teamName", ""))
for k, (free, name) in sorted(seen.items(), key=lambda i: i[1][0]): print(k + "\t" + name + (" (free account)" if free else ""))')
  [ -n "$teams" ] || stop "Xcode doesn't know your Apple account yet." \
    "1. Open Xcode, then Settings > Accounts (Apple Accounts)." \
    "2. Press +, choose Apple Account and sign in. A free account works." \
    "3. Run ./install.sh again."
  lines=("${(@f)teams}"); pick=1
  if [ ${#lines} -gt 1 ]; then
    say "Which Apple team should sign Harbor?"
    for i in {1..${#lines}}; do print -r -- "  $i) ${lines[$i]#*$'\t'}"; done
    read "pick?  Number [1]: "; pick=${pick:-1}
    [[ "$pick" == <1-> && "$pick" -le ${#lines} ]] || stop "That isn't one of the numbers."
  fi
  team=${lines[$pick]%%$'\t'*}
  # Apple lets one account own a name, so yours has your team id in it.
  print "DEVELOPMENT_TEAM = $team\nHARBOR_BUNDLE_ID = harbor.${(L)team}.$SUFFIX" > Config/Local.xcconfig
  say "Saved your signing choice in Config/Local.xcconfig"
fi

# 3. The device
if [ $build_only = 0 ]; then
  json=$(mktemp); trap 'rm -f $json' EXIT
  xcrun devicectl list devices --json-output $json >/dev/null 2>&1 || true
  found=$(WANT="$want" python3 - $json $PLATFORM <<'PY'
import json, os, sys
try: devices = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception: devices = []
want = os.environ["WANT"].lower()
for d in devices:
    h, p, c = d.get("hardwareProperties", {}), d.get("deviceProperties", {}), d.get("connectionProperties", {})
    if h.get("platform") != sys.argv[2] or h.get("reality") == "simulated" or not h.get("udid"): continue
    if c.get("pairingState") != "paired" or c.get("tunnelState") == "unavailable": continue
    name = p.get("name", h.get("marketingName", ""))
    if want and want not in (name.lower(), h["udid"].lower()): continue
    print(h["udid"] + "\t" + name + " (" + h.get("marketingName", "") + ")")
PY
)
  [ -n "$found" ] || stop "No $KIND found." "Put the Mac and the Apple TV on the same network, then pair them once:" \
    "1. Apple TV: Settings > Remotes and Devices > Remote App and Devices. Leave that screen open." \
    "2. Mac: Xcode > Window > Devices and Simulators. Pick the Apple TV, press Pair, type the code." \
    "3. Run ./install.sh again."
  lines=("${(@f)found}"); pick=1
  if [ ${#lines} -gt 1 ]; then
    say "Which $KIND?"
    for i in {1..${#lines}}; do print -r -- "  $i) ${lines[$i]#*$'\t'}"; done
    read "pick?  Number [1]: "; pick=${pick:-1}
    [[ "$pick" == <1-> && "$pick" -le ${#lines} ]] || stop "That isn't one of the numbers."
  fi
  udid=${lines[$pick]%%$'\t'*}
  say "Installing on ${lines[$pick]#*$'\t'}"
  destination="platform=$PLATFORM,id=$udid"
else
  destination="generic/platform=$PLATFORM"
fi

# 4. Build
say "Building. The first time also downloads the video player, so give it a while."
mkdir -p build
if ! xcodebuild -project $PROJECT.xcodeproj -scheme $SCHEME -configuration Release -destination "$destination" \
  -derivedDataPath build/install -allowProvisioningUpdates -allowProvisioningDeviceRegistration build > build/install.log 2>&1; then
  grep -E 'error:' build/install.log | sort -u | head -8 >&2
  stop "The build failed. The whole story is in build/install.log" \
    "Signing errors: open $PROJECT.xcodeproj, pick your team under Signing & Capabilities, then try again." \
    "Download errors: run ./install.sh again."
fi
app=build/install/Build/Products/Release-appletvos/Harbor.app
[ -d $app ] || stop "The build finished, but $app isn't there." "See build/install.log"
[ $build_only = 1 ] && { say "Built $app"; exit 0 }

# 5. Install
xcrun devicectl device install app --device $udid $app > build/device.log 2>&1 \
  || { tail -5 build/device.log >&2; stop "Couldn't install." "Is the $KIND awake, unlocked, and is Developer Mode on (Settings > Privacy & Security)?" }
id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' $app/Info.plist)
if xcrun devicectl device process launch --device $udid $id > build/device.log 2>&1; then say "Done. Harbor is open on your $KIND."
else
  say "Installed. Open Harbor on your $KIND."
  print "  If it says the developer isn't trusted: Settings > General > Profiles & Device Management, then trust yourself."
fi
