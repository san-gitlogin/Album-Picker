# AI agent instructions — Album Picker

Shared brief for any AI assistant working here. Read it before changing anything.

## What this is

A native macOS app (Swift 6, SwiftUI + AppKit, SwiftPM, no Xcode project) for choosing
album photos from a photographer's camera folders. `./build.sh` builds and installs it.

## Rules that came from real mistakes

- **The originals are read only.** Nothing may write inside the photos folder. Picks live in
  `~/Library/Application Support/AlbumPicker/` (+ a copy in `Album Picker Data/` on the drive).
  Export refuses any destination inside the photos folder (`Exporter.validate`).
- **AppKit never reads `@Observable` state during layout.** The grid and filmstrip read the
  `ak*` mirrors in `AppModel`. Reading tracked properties from an `NSCollectionView` data source
  crashed inside Observation; so did SwiftUI's `.searchable` toolbar item (use `GoToField`).
- **Keys and buttons act on every selected photo.** Anything that changes a mark goes through
  `AppModel.apply`/`keyTargets`, never a single `photo`. Test new UI with real clicks, not only
  the keyboard path.
- **Don't edit the saved picks file while the app runs**: it holds marks in memory and will
  overwrite it. Offer changes at launch instead (see `offerPendingShootList`).
- **No personal data in the repo**: no real photo names, folder paths, dates or people. Put
  library-specific test expectations in `selftest-expect.json` (git-ignored).

## Checking a change

`swift build -c release`, then `.build/release/AlbumPicker --selftest <photos> <scratch>`
(must print `ALL CHECKS PASSED`), then look at the running app.
