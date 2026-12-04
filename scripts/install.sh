#!/bin/sh
# Builds ReTag (Release) and installs it to /Applications.
# A running ReTag keeps its old code until you reopen it; if it isn't running, the new build is opened.
set -e
cd "$(dirname "$0")/.."
xcodebuild -project Retag.xcodeproj -scheme Retag -configuration Release -derivedDataPath build -quiet build
APP=/Applications/ReTag.app
ditto build/Build/Products/Release/ReTag.app "$APP.new"  # copied aside, then swapped in
rm -rf "$APP"
mv "$APP.new" "$APP"
echo "Installed $APP ($(git rev-parse --short HEAD))"
pgrep -ixq ReTag || open "$APP"
