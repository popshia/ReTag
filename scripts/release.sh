#!/bin/sh
# Builds ReTag (Release) into a .dmg, tags the commit v<version> and publishes a GitHub release with the dmg.
# Usage: scripts/release.sh            (version = MARKETING_VERSION in project.yml)
# Before releasing: bump MARKETING_VERSION and CURRENT_PROJECT_VERSION in project.yml, run xcodegen, write
# release-notes/<version>.md, and commit.
set -e
cd "$(dirname "$0")/.."
VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)
TAG="v$VERSION"
[ -z "$(git status --porcelain)" ] || { echo "Commit your changes first."; exit 1; }
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && { echo "$TAG already exists; bump MARKETING_VERSION in project.yml."; exit 1; }
# Release notes (also shown in the app's update prompt and in Settings → About), written for people using ReTag:
# what changed for them, not how. One "- " line per change under "## What's new".
NOTES="release-notes/$VERSION.md"
[ -f "$NOTES" ] || { echo "Write $NOTES first (see release-notes/ for examples)."; exit 1; }


xcodebuild -project Retag.xcodeproj -scheme Retag -configuration Release -derivedDataPath build -quiet build
STAGE=build/dmg
DMG="build/ReTag-$VERSION.dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto build/Build/Products/Release/ReTag.app "$STAGE/ReTag.app"
ln -s /Applications "$STAGE/Applications"  # drag-to-install target
hdiutil create -volname "ReTag $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null

git tag -a "$TAG" -m "ReTag $VERSION"
git push -q origin "$TAG"
gh release create "$TAG" "$DMG" --title "ReTag $VERSION" --notes-file "$NOTES"
echo "Released $TAG with $DMG"
