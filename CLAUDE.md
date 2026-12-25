# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Sleeve is a macOS SwiftUI app (macOS 14+, Liquid Glass on 26 with fallbacks) that rewrites Apple Music song, artist and album names back to their original language. It works on playlist songs (e.g. Favourite Songs), not just library songs. It was called ReTag (repo `popshia/ReTag`) until the rename to Sleeve; its sister app is Spine.

**Kept from the ReTag name on purpose** (renaming these loses users' data or breaks updates):
- Bundle ids `local.retag.app` and `local.retag.demo`: UserDefaults, Music automation permission and notifications are keyed to them.
- iCloud Drive `ReTag/memory.json`: Macs still on ReTag share it.
- Data folders: `Engine` moves `~/Library/Application Support/Retag` and `~/Library/Caches/Retag` to `Sleeve` once at launch (nothing inside stores its own path).
- `scripts/release.sh` also uploads `ReTag-<v>.dmg` (the same app as `ReTag.app`): ReTag's updater (3.3.5 and older) downloads that name. The new updater installs over the old path as `Sleeve.app`.

## Commands

```sh
xcodegen                                    # regenerate Sleeve.xcodeproj after editing project.yml or adding/removing files
open Sleeve.xcodeproj                        # build and run the Sleeve scheme
xcodebuild -project Sleeve.xcodeproj -scheme Sleeve -configuration Debug -derivedDataPath build build

xcodebuild -project Sleeve.xcodeproj -scheme Sleeve -derivedDataPath build test  # app tests (made-up Music, temp folders)

cd SleeveCore && swift test                  # core tests (no app, no Music needed)
cd SleeveCore && swift test --filter PlannerTests/testName   # one test
cd SleeveCore && SLEEVE_LIVE=1 swift test --filter LiveTests  # hits the real iTunes API

python3 scripts/palette.py                  # contrast and color-blindness check for the themes in Theme.swift
scripts/demo.py                             # build and open "Sleeve Demo" (see below); --data only rewrites its data
```

- `Sleeve.xcodeproj` is generated from `project.yml`. Edit `project.yml`, never the project file.
- `xcodebuild -quiet` prints a spurious "exit code 0" error; the Engine Sendable warning is pre-existing.
- The app is ad-hoc signed (`CODE_SIGN_IDENTITY: "-"`) with sandbox and hardened runtime off, so it can script Music.

## Architecture

Two parts: `SleeveCore/`, a SwiftPM library with all matching logic that builds and tests on its own, and `Sleeve/`, the app that talks to Music and holds state.

**SleeveCore** (pure logic, unit tested):
- `Catalog` (actor): iTunes Search/Lookup API client. Disk cache in `~/Library/Caches/Sleeve`, fixed ~3.1 s pacing between requests (free API limit), batched `lookup?id=a,b,c`, backoff on errors. Also a web fallback that scrapes `music.apple.com/{store}/search` to find new releases not yet in the Search API, and artist photos.
- `Matcher`: decides a song's region. There is no "original language" field: it compares the Japan, Taiwan and US store names for the same trackId. Only title/album differences count, katakana-only JP names are ignored, being sold in only one store is a signal, genre is checked first. English songs get US store names when TW shows Chinese for a Western artist.
- `Planner`: groups songs into albums, resolves them against the catalog, decides auto-write vs review, and finds split albums and duplicates. Writes are **all-or-nothing per album, library copies included**, so albums don't split in Music. That is the core design rule; keep it.
- `Artists`: artist rename/split/merge logic. Renames replace whole names only; song and album names change only in their "feat." part.
- `SharedMemory`: user decisions (dismissed, kept, artist choices) synced across Macs through iCloud Drive (`ReTag/memory.json`). Keyed by names only, because Music persistent IDs differ per Mac.

**Sleeve app:**
- `Engine` (`Engine.swift`, `Engine+Writing`, `Engine+Artists`, `EngineTypes`): the app's state and work: runs, review queue, kept/missed/seen lists, history and backups (Restore), library watcher, schedule, split albums, artists, undo. Persists JSON to `~/Library/Application Support/Sleeve/` (plus `History/` and `sleeve.log`).
  `Engine(paths:music:catalog:)` takes a `Paths`, a `MusicLibrary` and a `Catalog`, so `SleeveTests` can pass fakes.
  A `Backup` with `open` set is a write still in progress; the next run or launch settles it. A list that can't be read is set aside as `<name>.broken-<date>`, never overwritten.
- `MusicBridge`: all Music access, behind the `MusicLibrary` protocol. `writeJS` checks a whole album first, writes it, reads it back and rolls it back on a failure. Writes and playlist reads go through JXA via `osascript`; album IDs and covers come from `iTunesLibrary` (cheaper, prefer it for reads).
- `ContentView` (window, sidebar, bars), `DeckView`, `ReviewView`, `ArtistsView`, `SplitsView`, `HistoryView`, `SettingsView`, `Onboarding`, `Theme` (8 themes, `Font.app(...)` text scaling), `Updater` (reads the GitHub releases Atom feed, not the API, which is rate-limited; downloads the dmg, checks its Ed25519 `.sig` when `SLEEVE_UPDATE_KEY` is set, and swaps itself in place).

**Demo mode:** a Debug build launched with `-SleeveDemo` uses bundle id `local.retag.demo`, its own data folder `~/Library/Application Support/Sleeve Demo`, and never touches Music. `scripts/demo.py` fills that folder from the real catalog and opens it. Use it to test UI without touching the real library or a running Sleeve.

## Music scripting gotchas

- JXA `whose` with CJK strings fails (-1700); look items up by persistent ID. Wrap playlist reads in `try` (-1728 on some playlists).
- Large Apple Events or long write streams hang Music: pause every ~20 songs and read back inside the script.
- Writes must never auto-rejoin split albums (it once made the library appear gone until Music restarted). Splits are listed for the user to act on.
- The Debug build and the installed app share a bundle id: launch the installed one with `open -a /Applications/Sleeve.app`, never `open -b`. Don't kill or restart a running Sleeve without asking.

## Strings

English and Traditional Chinese, in `Sleeve/Localizable.xcstrings` and `InfoPlist.xcstrings`. Xcode adds new strings on build. From the command line: build Debug, then

```sh
xcrun xcstringstool sync Sleeve/Localizable.xcstrings --stringsdata build/Build/Intermediates.noindex/Sleeve.build/Debug/Sleeve.build/Objects-normal/*/*.stringsdata
```

and fill in the `zh-Hant` values, keeping the file's JSON format (indent 2, `": "` separators, non-ASCII unescaped). UI terms: 唱盤 Deck, 確認 Review, 重複的藝人 Duplicate artists, 分散的專輯 Split albums, 紀錄 History, 記憶 Memory.

macOS ignores `.dynamicTypeSize`; use `Font.app(...)`. In sidebar `List` rows, set the font on the `Text`.

## Commits and releases

- Conventional Commits (`feat:`, `fix:`, `build:` …), subject under 50 chars, body lines under 72. No Claude co-author trailer. Author email must be `popshia@icloud.com`.
- Releasing: set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, run `xcodegen`, write `release-notes/<version>.md` (one `- ` line per change under `## What's new`, written for users, not about the code; shown in the update prompt and Settings → About), commit, then run `scripts/release.sh`. It needs a clean tree and a new tag, builds the Release dmg, pushes, creates the GitHub release, and updates `Casks/sleeve.rb` in `popshia/homebrew-tap` (`cask_renames.json` there maps the old `retag` cask) through `gh api`. Every release ships a dmg and a cask update. With a signing key (`swift scripts/signing.swift keygen`, private half in `~/.config/sleeve/update-key`) it also uploads `.sig` files.
