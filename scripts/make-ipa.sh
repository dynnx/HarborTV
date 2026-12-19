#!/bin/zsh
# Builds dist/Pier-AppleTV.ipa without a signature, for Sideloadly and atvloadly, which sign it themselves.
set -e
cd "$(dirname "$0")/.."
xcodebuild -quiet -project HarborTV.xcodeproj -scheme HarborTV -configuration Release -destination 'generic/platform=tvOS' \
  -derivedDataPath build/ipa CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM= build
stage=$(mktemp -d)
mkdir -p dist $stage/Payload
rsync -a build/ipa/Build/Products/Release-appletvos/Harbor.app $stage/Payload/
# Debug info names the folders of the Mac that built it.
strip -S $stage/Payload/Harbor.app/Harbor
(cd $stage && zip -qry Pier-AppleTV.ipa Payload)
mv -f $stage/Pier-AppleTV.ipa dist/
ls -l dist/Pier-AppleTV.ipa
