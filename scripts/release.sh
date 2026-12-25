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
# a tag that is only on GitHub counts too: people already have that version
{ git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || [ -n "$(git ls-remote --tags origin "refs/tags/$TAG")" ]; } \
  && { echo "$TAG already exists; bump MARKETING_VERSION in project.yml."; exit 1; }
# Release notes (also shown in the app's update prompt and in Settings → About), written for people using Sleeve:
# what changed for them, not how. One "- " line per change under "## What's new".
NOTES="release-notes/$VERSION.md"
[ -f "$NOTES" ] || { echo "Write $NOTES first (see release-notes/ for examples)."; exit 1; }
KEY=$(sed -n 's/^ *SLEEVE_UPDATE_KEY: *"\(.*\)".*/\1/p' project.yml)
[ -n "$KEY" ] || echo "Warning: no SLEEVE_UPDATE_KEY in project.yml, so apps can't check that updates come from you (see scripts/signing.swift)."

xcodebuild -project Sleeve.xcodeproj -scheme Sleeve -configuration Release -derivedDataPath build -quiet build
STAGE=build/dmg
DMG="build/Sleeve-$VERSION.dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto build/Build/Products/Release/Sleeve.app "$STAGE/Sleeve.app"
ln -s /Applications "$STAGE/Applications"  # drag-to-install target
hdiutil create -volname "Sleeve $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
# shortcut: ReTag (3.3.5 and older) updates itself from ReTag-<v>.dmg holding ReTag.app. Ship the same app under
# the old names too; drop this once no Mac runs ReTag 3.3.5 or older.
LEGACY="build/ReTag-$VERSION.dmg"
rm -rf "$STAGE/Sleeve.app" "$LEGACY"
ditto build/Build/Products/Release/Sleeve.app "$STAGE/ReTag.app"
hdiutil create -volname "Sleeve $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$LEGACY" >/dev/null
hdiutil verify "$LEGACY" >/dev/null

# signed with your private key, and checked against the public key the app has: a release it would refuse stops here
SIGS=""
if [ -n "$KEY" ]; then
  swift scripts/signing.swift sign "$DMG" > "$DMG.sig"
  swift scripts/signing.swift verify "$DMG" "$DMG.sig" "$KEY"
  SIGS="$DMG.sig"
fi

# the release creates the tag on GitHub, so a release that fails halfway can simply be run again
git push -q origin HEAD
gh release create "$TAG" "$DMG" "$LEGACY" $SIGS --target "$(git rev-parse HEAD)" --title "Sleeve $VERSION" --notes-file "$NOTES"
git fetch -q origin tag "$TAG"
echo "Released $TAG with $DMG"

# Point the Homebrew cask (brew install --cask popshia/tap/sleeve; the tap's cask_renames.json maps retag) at the new dmg.
CASK=repos/popshia/homebrew-tap/contents/Casks/sleeve.rb
SHA=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
gh api "$CASK" --jq .content | base64 -d \
  | sed -E "s/^(  version ).*/\1\"$VERSION\"/; s/^(  sha256 ).*/\1\"$SHA\"/" > build/sleeve.rb
gh api -X PUT "$CASK" -f message="chore: update Sleeve to $VERSION" -f content="$(base64 -i build/sleeve.rb)" \
  -f sha="$(gh api "$CASK" --jq .sha)" -f "author[name]=Noah lin" -f "author[email]=popshia@icloud.com" >/dev/null
echo "Updated the Homebrew cask to $VERSION"
