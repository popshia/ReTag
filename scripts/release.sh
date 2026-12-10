#!/bin/sh
# Builds Sleeve (Release) into a .dmg, tags the commit v<version> and publishes a GitHub release with the dmg.
# Usage: scripts/release.sh            (version = MARKETING_VERSION in project.yml)
# Before releasing: bump MARKETING_VERSION and CURRENT_PROJECT_VERSION in project.yml, run xcodegen, write
# release-notes/<version>.md, and commit.
set -e
cd "$(dirname "$0")/.."
VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)
TAG="v$VERSION"
[ -z "$(git status --porcelain)" ] || { echo "Commit your changes first."; exit 1; }
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && { echo "$TAG already exists; bump MARKETING_VERSION in project.yml."; exit 1; }
# Release notes (also shown in the app's update prompt and in Settings → About), written for people using Sleeve:
# what changed for them, not how. One "- " line per change under "## What's new".
NOTES="release-notes/$VERSION.md"
[ -f "$NOTES" ] || { echo "Write $NOTES first (see release-notes/ for examples)."; exit 1; }


xcodebuild -project Sleeve.xcodeproj -scheme Sleeve -configuration Release -derivedDataPath build -quiet build
STAGE=build/dmg
DMG="build/Sleeve-$VERSION.dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto build/Build/Products/Release/Sleeve.app "$STAGE/Sleeve.app"
ln -s /Applications "$STAGE/Applications"  # drag-to-install target
hdiutil create -volname "Sleeve $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
# shortcut: ReTag (3.3.5 and older) updates from ReTag-<v>.dmg holding ReTag.app, and the Homebrew cask still
# installs that. Ship the same app under the old names too; drop this once no ReTag is left and the cask is renamed.
LEGACY="build/ReTag-$VERSION.dmg"
rm -rf "$STAGE/Sleeve.app" "$LEGACY"
ditto build/Build/Products/Release/Sleeve.app "$STAGE/ReTag.app"
hdiutil create -volname "Sleeve $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$LEGACY" >/dev/null
hdiutil verify "$LEGACY" >/dev/null

# the release creates the tag on GitHub, so a release that fails halfway can simply be run again
git push -q origin HEAD
gh release create "$TAG" "$DMG" "$LEGACY" --target "$(git rev-parse HEAD)" --title "Sleeve $VERSION" --notes-file "$NOTES"
git fetch -q origin tag "$TAG"
echo "Released $TAG with $DMG"

# Point the Homebrew cask (brew install --cask popshia/tap/retag, still under the old name) at the new ReTag dmg.
CASK=repos/popshia/homebrew-tap/contents/Casks/retag.rb
SHA=$(shasum -a 256 "$LEGACY" | cut -d' ' -f1)
gh api "$CASK" --jq .content | base64 -d \
  | sed -E "s/^(  version ).*/\1\"$VERSION\"/; s/^(  sha256 ).*/\1\"$SHA\"/" > build/sleeve.rb
gh api -X PUT "$CASK" -f message="chore: update Sleeve to $VERSION" -f content="$(base64 -i build/sleeve.rb)" \
  -f sha="$(gh api "$CASK" --jq .sha)" -f "author[name]=Noah lin" -f "author[email]=popshia@icloud.com" >/dev/null
echo "Updated the Homebrew cask to $VERSION"
