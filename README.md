<div align="center">
  <img src="Retag/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="128" height="128" alt="ReTag icon">
  <h1>ReTag</h1>
  <p><b>Japanese and Taiwanese songs in Apple Music, back in their own words.</b></p>
  <p><a href="https://github.com/popshia/ReTag/releases/latest">Download for macOS</a></p>
  <p><a href="https://github.com/popshia/ReTag/releases/download/v2.7.5/ReTag-launch.mp4"><img src="docs/launch.gif" width="720" alt="Apple Music shows 呼吸のように as Like Breathing; ReTag puts the original names back"></a></p>
  <p><sub>Click the preview for the version with sound.</sub></p>
</div>

A macOS app that gives Japanese and Taiwanese songs in Apple Music their song, artist and album names back in the original language. It works on playlist songs (Favourite Songs and others), not just library songs.

## Using ReTag

### Install and update

Download the `.dmg` from the [latest release](https://github.com/popshia/ReTag/releases/latest), open it and drag ReTag to Applications. Or install it with [Homebrew](https://brew.sh):

```sh
brew install --cask popshia/tap/retag
```

ReTag is ad-hoc signed, not notarized: if macOS blocks the first launch, open System Settings → Privacy & Security and click Open Anyway.

ReTag checks for a new version at launch and in Settings → About, shows what's new, and installs it in place.

Requires macOS 14 or later. Liquid Glass styling needs macOS 26.

### How it works

- The first launch walks through setup: interface language, access to Music, sources, which songs to fix, where their names come from, writing mode and auto run. Settings → Advanced → Set Up Again runs it again.
- ReTag reads the playlists and folders you choose under Sources on the Deck. Songs in a playlist such as Favourite Songs are checked even if they aren't in your library. Playlists you follow (Apple's or other people's) aren't offered: Music doesn't let apps rename their songs.
- It finds each album in the Apple Music catalog and compares the Japanese and Taiwanese store names to tell Japanese songs from Taiwanese ones.
- It writes the Taiwan store's names by default, or each song's own store's names (Japan for Japanese songs) if you choose that in Settings → Albums.
- It writes a whole album or none of it, library copies included, so albums don't split in Music.

### The window

- **Deck**: Run, the writing mode, Sources, auto run, and two counts: albums pending review and albums written automatically. The gear at the top right opens Settings.
- **Albums**: every album from the last checks. Changes with strong evidence can be written automatically; the rest wait under Pending review. Select albums and use the bar at the bottom to write them or keep their current names. Albums that didn't take the new names are marked Not written, with Music's reason. Clear Finished takes written and unchanged albums off the list.
- **Split albums**: albums Music shows as two, given one name again. When an album is in your library twice (your own files and Apple Music), ReTag can delete one set of copies.
- **History**: every write, by write or by album. Green writes stuck, red ones didn't, with the reason. Restore puts back the old names for a whole write or one album.
- Drag songs or albums from Music onto the window to check just those.

### Settings

- **General**: theme (Classic, Midnight or Lagoon), interface language, start at login, Dock icon.
- **Automation**: check when the library changes or on a schedule, and whether background checks write.
- **Albums**: which store the names come from, and which albums Albums and the Deck show.
- **Advanced**: debug report, start over, and the albums you chose to keep, which you can forget to review them again.
- **About**: version, updates and what's new in each release.

On the Deck, Sources → Songs to fix → My own upload songs includes songs you uploaded, matched or imported yourself. It's off by default and needs iCloud Music Library to tell them apart.

### Troubleshooting

Settings → Advanced → Debug report → Export… saves a text file with the app, macOS and Music versions, your settings, split albums and recent activity, to send to whoever is helping you. It includes album and song names.

## Developing ReTag

```sh
open Retag.xcodeproj            # build and run the Retag scheme
cd RetagCore && swift test      # matcher tests (RETAG_LIVE=1 adds live catalog tests)
python3 scripts/palette.py      # checks the theme colors for contrast and color blindness
```

- `Retag/`: the SwiftUI app (deck, albums, history, settings, Music bridge, background engine).
- `RetagCore/`: a Swift package with catalog lookup, matching and planning, plus its tests.
- The source keeps the old `Retag` spelling for the project, scheme, folders and package. Only the app and repository are named ReTag.
- `Retag.xcodeproj` is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). After changing `project.yml` or adding files, run `xcodegen`.
- The app icon is drawn by `swift scripts/make-icon.swift`.

### Strings

The app is in English and Traditional Chinese. Its text lives in `Retag/Localizable.xcstrings` (and `InfoPlist.xcstrings`). Xcode adds new strings when you build in Xcode. From the command line, build the Debug configuration, then run `xcrun xcstringstool sync Retag/Localizable.xcstrings --stringsdata build/Build/Intermediates.noindex/Retag.build/Debug/Retag.build/Objects-normal/*/*.stringsdata` and fill in the `zh-Hant` values.

### Releasing

1. Set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` and run `xcodegen`.
2. Write `release-notes/<version>.md`: what changed for people using ReTag, not how it was built. These notes show in the update prompt and in Settings → About.
3. Commit, then run `scripts/release.sh`. It builds the dmg, tags the commit `v<version>`, creates the GitHub release with `gh` and points the Homebrew cask in [popshia/homebrew-tap](https://github.com/popshia/homebrew-tap) at the new dmg.
