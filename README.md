<div align="center">
  <img src="Sleeve/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="128" height="128" alt="Sleeve icon">
  <h1>Sleeve</h1>
  <p><b>Songs from any region in Apple Music, back in their own words.</b></p>
  <p><a href="https://github.com/popshia/Sleeve/releases/latest">Download for macOS</a></p>
</div>

https://github.com/user-attachments/assets/18b5cb61-309b-43a2-ab32-ae83e2fa5eb5

A macOS app that gives songs from any region in Apple Music their song, artist and album names back in the original language: Japanese and Chinese songs shown in English, and English songs shown in Chinese. It works on playlist songs (Favourite Songs and others), not just library songs.

## Using Sleeve

### Install and update

Download the `.dmg` from the [latest release](https://github.com/popshia/Sleeve/releases/latest), open it and drag Sleeve to Applications. Or install it with [Homebrew](https://brew.sh):

```sh
brew install --cask popshia/tap/sleeve
```

Sleeve is ad-hoc signed, not notarized: if macOS blocks the first launch, open System Settings → Privacy & Security and click Open Anyway.

Sleeve checks for a new version at launch and in Settings → About, shows what's new, and installs it in place.

Requires a Mac with Apple silicon and macOS 14 or later. Liquid Glass styling needs macOS 26.

### How it works

- The first launch walks through setup: interface language, access to Music, sources, which songs to fix, where their names come from, writing mode and auto run. Settings → Advanced → Set Up Again runs it again.
- Sleeve reads the playlists and folders you choose under Sources on the Deck. Songs in a playlist such as Favourite Songs are checked even if they aren't in your library. Playlists you follow (Apple's or other people's) aren't offered: Music doesn't let apps rename their songs.
- It finds each album in the Apple Music catalog and compares the Japan, Taiwan and US store names to tell Japanese, Chinese and English songs apart.
- It writes the Taiwan store's names by default, or each song's own store's names (Japan for Japanese songs) if you choose that in Settings → Sources. English songs always get the US store's names.
- It writes a whole album or none of it, library copies included, so albums don't split in Music.

### The window

- **Deck**: Run, the writing mode, Sources, auto run, and two counts: albums to review and albums written. The gear at the top right opens Settings.
- **Review**: albums with new names waiting for you. Changes with strong evidence can be written automatically; the rest wait here. Write an album or keep its current names, one at a time or several at once. Albums that didn't take the new names are marked Not written, with the reason.
- **Duplicate artists**: artists that appear under more than one name. Choose the name to use, or keep them as they are.
- **Split albums**: albums Music shows as two, given one name again. When an album is in your library twice (your own files and Apple Music), Sleeve can delete one set of copies.
- **History**: every write, by write or by album. Green writes stuck, red ones didn't, with the reason. Restore puts back the old names for a whole write or one album.
- Drag songs or albums from Music onto the window to check just those.

### Settings

- **General**: theme (Classic, Midnight, Lagoon, Ember, Forest, Sakura, Cobalt or Graphite), interface language, start at login, Dock icon.
- **Automation**: check when the library changes or on a schedule, and whether background checks write.
- **Sources**: which store the names come from, which songs to fix, and which playlists and folders to read.
- **Memory**: albums and artist names you chose to keep. Forget one to review it again.
- **Advanced**: debug report and start over.
- **About**: version, updates and what's new in each release.

On the Deck, Sources → Songs to fix → My own upload songs includes songs you uploaded, matched or imported yourself. It's off by default and needs iCloud Music Library to tell them apart.

### Troubleshooting

Settings → Advanced → Debug report → Export… saves a text file with the app, macOS and Music versions, your settings, split albums and recent activity, to send to whoever is helping you. It includes album and song names.

## Developing Sleeve

```sh
open Sleeve.xcodeproj            # build and run the Sleeve scheme
cd SleeveCore && swift test      # matcher tests (SLEEVE_LIVE=1 adds live catalog tests)
xcodebuild -project Sleeve.xcodeproj -scheme Sleeve -derivedDataPath build test  # app tests
python3 scripts/palette.py      # checks the theme colors for contrast and color blindness
```

- `Sleeve/`: the SwiftUI app (deck, review, history, settings, Music bridge, background engine).
- `SleeveTests/`: app tests against a made-up Music library. They never open Music.
- `SleeveCore/`: a Swift package with catalog lookup, matching and planning, plus its tests.
- Sleeve was called ReTag before. Settings, review lists and history carry over: the bundle id stays `local.retag.app` and the data folders move to the new name at first launch.
- `Sleeve.xcodeproj` is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). After changing `project.yml` or adding files, run `xcodegen`.

### Strings

The app is in English and Traditional Chinese. Its text lives in `Sleeve/Localizable.xcstrings` (and `InfoPlist.xcstrings`). Xcode adds new strings when you build in Xcode. From the command line, build the Debug configuration, then run `xcrun xcstringstool sync Sleeve/Localizable.xcstrings --stringsdata build/Build/Intermediates.noindex/Sleeve.build/Debug/Sleeve.build/Objects-normal/*/*.stringsdata` and fill in the `zh-Hant` values.

### Releasing

1. Set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` and run `xcodegen`.
2. Write `release-notes/<version>.md`: what changed for people using Sleeve, not how it was built. These notes show in the update prompt and in Settings → About.
3. Once, before the first signed release: run `swift scripts/signing.swift keygen`, put the public key it prints in `SLEEVE_UPDATE_KEY` in `project.yml`, and back up the private key (`~/.config/sleeve/update-key`). Without a key, updates install unsigned; with one, installed copies refuse a download that isn't signed with it.
4. Commit, then run `scripts/release.sh`. It builds the dmg, tags the commit `v<version>`, creates the GitHub release with `gh` and points the Homebrew cask in [popshia/homebrew-tap](https://github.com/popshia/homebrew-tap) at the new dmg.
