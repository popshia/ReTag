#!/bin/sh
# Builds Retag (Release) and installs it to /Applications.
# A running Retag keeps its old code until you reopen it; if it isn't running, the new build is opened.
set -e
cd "$(dirname "$0")/.."
xcodebuild -project Retag.xcodeproj -scheme Retag -configuration Release -derivedDataPath build -quiet build
APP=/Applications/Retag.app
ditto build/Build/Products/Release/Retag.app "$APP.new"  # copied aside, then swapped in
rm -rf "$APP"
mv "$APP.new" "$APP"
echo "Installed $APP ($(git rev-parse --short HEAD))"
if pgrep -xq Retag; then
    osascript -e 'display notification "Reopen Retag to use the new build." with title "Retag updated"' || true
else
    open "$APP"
fi
