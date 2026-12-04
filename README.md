# ReTag

A macOS app that gives Japanese and Taiwanese songs in Apple Music their song, artist and album names back in the original language. It works on playlist songs (Favourite Songs and others), not just library songs.

## How it works

- The first launch walks through setup: interface language, access to Music, sources, which songs to fix and where their names come from (the Taiwan store by default, or each song's own store), writing mode and auto run. Settings → Advanced can run it again.
- Reads songs from the playlists and folders you choose under Sources on the Deck, through Music's scripting interface. Songs in a playlist such as Favourite Songs are checked even if they aren't in your library. Playlists you follow (Apple's or other people's) aren't offered as sources: Music doesn't let apps rename their songs. Songs that earlier versions picked up from followed playlists are taken out of Pending review and Kept after each run.
- Finds each album in the Apple Music catalog by the names Music shows now (trying the account's store, then the US store), then compares the JP and TW storefront names for each track to decide whether it's Japanese or Taiwanese.
- Writes the Taiwan store's names for every song by default, or each song's own store's names (Japan for Japanese songs) if you choose that.
- Writes a whole album or none of it, library copies included, so albums don't split in Music. While it writes, the window and the Deck show the album being written, how many songs are done and a progress bar.
- The Split albums pane finds albums that are already split and gives them one name. When an album is in your library twice, once as your own files and once from Apple Music, it offers to delete one set of copies.
- Changes with strong evidence can be written automatically. Everything else waits in Albums → Pending review, next to the full results of the last run. Every write saves a backup that History can restore.
- Drag songs or albums from Music onto ReTag's window to check just their albums. The drag only carries Music's own IDs, so ReTag reads what's selected in Music, which is what you dragged.
- Settings → Sources → Skip songs you added yourself leaves uploaded, matched and imported files alone (needs iCloud Music Library to tell them apart).
- Settings → Advanced → Albums to show hides Japanese, Taiwanese, other-language or not-found albums from Albums and the Deck's counts. They are still checked.
- Settings → General → Theme switches between Midnight (violet, the default), Lagoon (teal) and Classic (coral).
- Background checks run when the Music library changes or on a schedule, and only look at songs ReTag hasn't seen yet.

## Troubleshooting

ReTag keeps an activity log of runs, writes, deletes and errors. Settings → Advanced → Debug report → Export… saves a text file with the app, macOS and Music versions, your settings, split albums and recent activity. It includes album and song names.

## Build

Requirements: macOS 14 or later. Liquid Glass styling needs macOS 26.

```sh
open Retag.xcodeproj            # build and run the Retag scheme
scripts/install.sh              # Release build into /Applications/ReTag.app
cd RetagCore && swift test      # matcher tests (RETAG_LIVE=1 adds live catalog tests)
```

The source keeps the old `Retag` spelling for the project, scheme, folders and package. Only the app and repository are named ReTag.

## Releases

Every GitHub release has a `.dmg`: open it and drag ReTag to Applications. ReTag checks for a newer release at launch (and from Settings → About), shows its notes, and can download and install it in place. The app is ad-hoc signed, not notarized: if macOS blocks the first launch, open System Settings → Privacy & Security and click Open Anyway. To publish one, set `MARKETING_VERSION` in `project.yml`, commit, then run `scripts/release.sh`. It builds the dmg, tags the commit `v<version>` and creates the release with `gh`.

To reinstall automatically after every commit, run `git config core.hooksPath scripts/git-hooks` once. The hook runs `scripts/install.sh` in the background and logs to `build/install.log`.

The app is in English and Traditional Chinese. Its text lives in `Retag/Localizable.xcstrings` (and `InfoPlist.xcstrings`). Xcode adds new strings to the catalog when you build in Xcode; from the command line, build once, then run `xcrun xcstringstool sync Retag/Localizable.xcstrings --stringsdata build/Build/Intermediates.noindex/Retag.build/*/Retag.build/Objects-normal/*/*.stringsdata` and fill in the `zh-Hant` values.

`Retag.xcodeproj` is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). After changing `project.yml` or adding files, run `xcodegen`. The app icon is drawn by `swift scripts/make-icon.swift`.

## Layout

- `Retag/`: the SwiftUI app (deck, review, settings, Music bridge, background engine)
- `RetagCore/`: a Swift package with catalog lookup, matching and planning, plus its tests
