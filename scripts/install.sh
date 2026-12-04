#!/bin/sh
# Builds Retag (Release) and installs it to /Applications. Quit Retag first.
set -e
cd "$(dirname "$0")/.."
xcodebuild -project Retag.xcodeproj -scheme Retag -configuration Release -derivedDataPath build -quiet build
rm -rf /Applications/Retag.app
cp -R build/Build/Products/Release/Retag.app /Applications/
echo "Installed /Applications/Retag.app"
