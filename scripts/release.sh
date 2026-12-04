#!/bin/sh
# Builds Retag (Release) into a .dmg, tags the commit v<version> and publishes a GitHub release with the dmg.
# Usage: scripts/release.sh            (version = MARKETING_VERSION in project.yml)
# Bump MARKETING_VERSION and CURRENT_PROJECT_VERSION in project.yml, run xcodegen and commit as
# "build: release <version>" (left out of the notes, like chore: commits) before releasing a new version.
set -e
cd "$(dirname "$0")/.."
VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)
TAG="v$VERSION"
[ -z "$(git status --porcelain)" ] || { echo "Commit your changes first."; exit 1; }
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && { echo "$TAG already exists; bump MARKETING_VERSION in project.yml."; exit 1; }

xcodebuild -project Retag.xcodeproj -scheme Retag -configuration Release -derivedDataPath build -quiet build
STAGE=build/dmg
DMG="build/Retag-$VERSION.dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto build/Build/Products/Release/Retag.app "$STAGE/Retag.app"
ln -s /Applications "$STAGE/Applications"  # drag-to-install target
hdiutil create -volname "Retag $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null

# Release notes (also shown in the app's update prompt): every commit subject since the previous release.
PREV=$(git describe --tags --abbrev=0 2>/dev/null || true)
NOTES=build/release-notes.md
{
  echo "## What's new"
  # "feat(deck): tilt the cover" -> "- Tilt the cover"
  git log --no-merges --format='%s' ${PREV:+"$PREV..HEAD"} \
    | grep -v -E '^build: release [0-9.]+$|^chore(\([^)]*\))?!?: ' \
    | sed -E 's/^[a-z]+(\([^)]*\))?!?: //' | awk '{ print "- " toupper(substr($0, 1, 1)) substr($0, 2) }'
} > "$NOTES"  # changes only; installing is in the README

git tag -a "$TAG" -m "Retag $VERSION"
git push -q origin "$TAG"
gh release create "$TAG" "$DMG" --title "Retag $VERSION" --notes-file "$NOTES"
echo "Released $TAG with $DMG"
