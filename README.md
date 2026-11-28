<p align="center">
  <img alt="Album Picker" src="docs/assets/icon.png" width="128">
</p>

# Album Picker

**A fast Mac app for choosing the photos that go into a printed album: thousands of
camera files in, a clean list or folder of picks out. The originals are never touched.**

A photographer hands over a drive with 3,000 photos from two cameras and asks you to
choose 400. Finder and Preview make that slow: no keyboard culling, no RAW + JPG pairing,
no way to note a choice without writing file numbers down. Album Picker is built for
exactly that job.

```
   camera folders (DCIM, cards,      Album Picker            picks
   RAW + JPG, several cameras)  ──▶  keyboard culling  ──▶   CSV / TXT list of names
        read only                    Family / Couple         verified copies in folders
```

It is a native macOS app (Swift, SwiftUI + AppKit). Previews come from the camera JPG
instantly; RAW files are rendered by macOS's own RAW engine when you ask for them.

---

## What it does

- **One photo per shot.** A RAW and its in-camera JPG with the same name are one photo.
  Folders like `DCIM/100CANON` and `Card 01` are understood; you never browse them.
- **Cull from the keyboard.** `P` pick, `X` reject, `U` clear, `1`–`5` stars, `←` `→` move,
  auto-advance after each decision, `⌘Z` undo.
- **Two albums.** Picks go into *Family* or *Couple* (`T` switches), with live counters
  against your targets (e.g. 200–250 family, 400–450 in total).
- **Grid, Loupe, Compare.** 100 % zoom with pan (click, Space or pinch), side by side
  compare with linked zoom, filmstrip, histogram, EXIF, jump to a photo by its number.
- **Match: traditional ↔ candid.** For the photo you are on, the other photographer's
  shots from the same moment, with both camera times and the real gap. Camera clocks
  that were set wrong are **detected automatically** by lining up when both photographers
  shot, and can be nudged by hand.
- **Multi-select.** `⌘`-click, `⇧`-click, `⇧`+arrows, `⌘A`; every key and button then
  applies to all selected photos as one undo step.
- **View-only rotation** (`[` `]`) for photos a camera saved sideways.
- **Couple shoot tag** (`S`) for frames that should not be shared with family.
- **Saved after every change**, to `~/Library/Application Support/AlbumPicker/` and a copy
  in `Album Picker Data/` at the top of the photo drive. Nothing is written into the
  photos folder.
- **Export** (`⌘E`): a CSV + TXT list of the picks, and/or copies of the JPG (and RAW) in
  `Family/` and `Couple/` folders. Each copy is checked against its original with
  SHA-256; re-running skips files that are already there and identical.
- **Import** (`⇧⌘I`): the photographers' own list (names or numbers) or a folder of their
  chosen photos, marked as picks.
- **Drive disconnects** are shown, not hidden: a banner while the drive is gone, full
  quality back by itself when it returns.

Press `?` in the app for every key.

---

## Build and run

Needs macOS 14 or later and Swift 6 (the Command Line Tools are enough; Xcode is not
required).

```sh
./build.sh          # builds "Album Picker.app" and installs it to ~/Applications
```

`build.sh` signs with a local certificate named *Album Picker Local Signing* when it is in
your keychain, so macOS remembers "Allow access to removable volumes" across rebuilds.
Without it the app is signed ad hoc and macOS asks again after each build.

### Self-test on real files

```sh
.build/release/AlbumPicker --selftest "/path/to/photos" /tmp/albumpicker-selftest
```

Scans the library, reads every photo's metadata, decodes samples (JPG, full resolution,
RAW), checks orientation, import matching, multi-select, clock detection, and a full
export with verification, and proves the originals are byte-identical afterwards.
Photo-specific expectations for your own library can go in
`<scratch folder>/selftest-expect.json`, which is never committed.

---

## Tools

Optional scripts in `tools/`, used once for a real album:

| Script | What it does |
|---|---|
| `drive_export.py` | A flat, upload-ready copy of every JPEG, one folder per event, named in capture order (clock-corrected). Lossless `jpegtran` re-pack (about 9 % smaller), every copy's pixels compared with the original, the app's rotations written as the EXIF orientation tag. |
| `people.swift` | Counts faces and people per photo with Apple's Vision framework, to find couple and individual photoshoot sessions. |
| `exif_orient.py` | Sets a JPEG's EXIF orientation in place (2 bytes); pixels untouched. |
| `icon.swift` | Draws the app icon. |

---

## License

[PolyForm Noncommercial 1.0.0](LICENSE.md). Free for personal and noncommercial use.
