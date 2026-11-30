# Archive Explorer

A native SwiftUI Mac app that scans a folder tree for archives, lists them in a File
Explorer screen, and extracts any selection into your **Archival Playground**, each
archive in its own uniquely named folder (`photos_ab3k9/`).

## Requirements

- macOS 13 Ventura or newer
- To build: Xcode 15+ or just the Command Line Tools (`xcode-select --install`).
- Nothing to install on the Macs that run it. Extraction uses tools that ship with
  macOS (`tar`/libarchive, `ditto`, `unzip`, `zip`, `hdiutil`, `compression_tool`) plus
  **7-Zip (`7zz`) bundled inside the app** at `Contents/Helpers/7zz` for encrypted
  7z/RAR, AES zips, multi-part sets and `.zst`. `.lz4` is decoded by the app itself.
  If The Unarchiver's `unar` is installed it is used as an extra fallback.

The build script bundles `7zz` from Homebrew (`brew install sevenzip`), from
`$SEVENZIP_BIN`, or from PATH. Without one, the app still builds and uses a 7zz/unar
installed on the Mac at run time.

## Build and run

**Option A, from Xcode**

```
open Package.swift
```

Xcode opens the package. Pick the `ArchiveExplorer` scheme, My Mac, and press Run.

**Option B, build a `.app` from Terminal**

```
chmod +x Scripts/build-app.sh
Scripts/build-app.sh                         # ad-hoc signed, for your own Mac
Scripts/build-app.sh --sign "Developer ID Application: Name (TEAMID)"   # for sharing
open "build/Archive Explorer.app"
```

**Tests:** XCTest and Swift Testing's macros aren't usable with only the Command Line
Tools, so the app has a built-in suite (unit checks plus end-to-end extraction of sample
archives it creates in a temp folder):

```
swift build && .build/debug/ArchiveExplorer --self-test
"build/Archive Explorer.app/Contents/MacOS/ArchiveExplorer" --self-test   # uses the bundled 7zz
```

## Opening it on another Mac (ad-hoc signed builds)

The default build is ad-hoc signed, not notarized, so Gatekeeper blocks the first open
of a downloaded copy. Either:

- In Finder, **right-click (or Control-click) the app → Open → Open**. On macOS 15+, if
  there is no Open button, open it once, then go to System Settings → Privacy & Security
  and click **Open Anyway**.
- Or, in Terminal, remove the quarantine flag once:
  `xattr -dr com.apple.quarantine "/Applications/Archive Explorer.app"`

To avoid this, build with `--sign "Developer ID Application: …"` and notarize.

## Using the app

1. **First launch:** choose the Archival Playground folder. This is remembered and can
   be changed in Settings (⌘,).
2. **Scan Folder** (⌘O): pick any folder. Every subfolder is walked in the background
   with live progress. Recent scan folders are listed for quick reuse.
3. **Explorer screen:** sort by any column, search by name or path, filter by type,
   multi-select with ⌘/⇧-click or Select All (⌘A).
4. **Extract** (⌘E, or double-click): each selected (and visible: filters never let
   hidden rows be extracted) archive is extracted into `Playground/<name>_<code>/`.
   The progress panel lists every archive being extracted right now; Cancel stops the
   running tools and removes half-written folders. A summary lists each result:
   extracted, failed, cancelled, skipped (not enough space), already extracted, or
   "No media".

### What happens on each run

- **Playground check:** the Playground must exist and accept a test write. It is never
  re-created automatically, so an unplugged drive shows an alert (reconnect it or
  change the Playground) instead of filling a stray local folder.
- **Free space:** each archive needs about 3× its size free on the Playground volume
  (counting other running extractions); otherwise it is skipped with a message.
- **Network Playgrounds** (SMB/AFP/NFS) run at most 3 extractions at a time.
- **Already extracted:** `<Playground>/.archiveexplorer-index.json` records each
  success (path, size, modification date, fingerprint of the first/last 64 KB). Those
  archives get an "Already extracted" badge and are skipped (Settings, on by default).
- **Nested archives** (Settings, off by default): archives found inside are extracted
  into a sibling `name_code` folder, up to 3 levels deep; the inner archive file is
  removed once that worked.
- **Media only** (Settings, on by default): only photos, video and audio are kept. tar
  formats skip non-media entries during extraction; others are pruned afterwards. If
  nothing is left, the folder is removed and the result says "No media".
- **Manifests** (on by default): `ninaivu-manifest-<date>.json` per run in the
  Playground, and `.ninaivu.json` inside each extracted folder (source archive and
  parts, kind, date, every file with size and isMedia).

## Supported formats

zip, zipx, jar/war/ear, ipa/apk, rar (v4 and v5), 7z, tar, tar.gz/tgz, tar.bz2,
tar.xz, tar.zst, tar.lz4, gz, bz2, xz, zst, lzma, lz4, iso/img,
dmg/sparseimage/sparsebundle, cpio, xar, pkg/mpkg, deb, cab, lha/lzh, warc.

**Multi-part sets** are shown as one row (first part, total size, "N parts" badge):
`name.part1.rar…`, `name.rar` + `.r00…`, `name.zip` + `.z01…`, `name.7z.001…` (and
any `name.ext.001` set). Only the first part is passed to the extractor.

Static libraries (`.a`) are not listed. Hidden folders are scanned, except well-known
system/junk ones (`.Trash`, `.git`, `.Spotlight-V100`, `.fseventsd`, `node_modules`…).

**Media-only filter:** archives are classified by their table of contents. Code
projects, installers and app packages (apk, ipa, deb, rpm, msi, exe, `Payload/`,
`classes.dex`, `AndroidManifest.xml`, `META-INF/`) are not media. `.ts` counts as
TypeScript, not video (`.mts`/`.m2ts` are video). Archives that can't be inspected
(encrypted, disk images) stay listed with a "Can't tell" badge unless you turn that off
in Settings.

Archives are detected by extension and, optionally, by file signature so renamed
archives are still found.

## How permission errors are avoided

- **Not sandboxed.** The app is built for direct distribution without the App Store
  sandbox, so it can read and write wherever your user account can.
- **Folder access is remembered** with security-scoped bookmarks for the Playground and
  recent scan folders.
- **Full Disk Access check.** Scanning Desktop, Documents, Downloads, Library or an
  external drive without Full Disk Access shows a banner with a one-click link to the
  right System Settings pane. Settings also shows the current status.
- **Unreadable folders never stop a scan.** They are collected into a "couldn't be
  accessed" list you can review.
- **Extracted files are normalized.** Owner read/write is forced on every extracted file
  and folder, owners are not restored from the archive, and the quarantine flag is
  removed (toggle in Settings) so Finder opens files without warnings.
- **Failed extractions are cleaned up.** A partially extracted folder is removed so the
  Playground never holds half-written results.
- **Zip-slip protection.** Entries with absolute paths or `..` are rejected before
  extraction starts.

## Password-protected archives

Only passwords you supply are used (saved list for the session, or typed on retry);
nothing is guessed. Encrypted zips try `unzip` (ZipCrypto), then libarchive (AES), then
7-Zip. Encrypted 7z and RAR (including encrypted headers) use the bundled 7-Zip. dmg
passwords go to `hdiutil` via stdin; 7zz, unar, unzip and bsdtar have no stdin/env
password option, so for those the password is passed as an argument.

## Third-party software

The app bundles 7-Zip's `7zz` (Copyright © Igor Pavlov, GNU LGPL with the unRAR
restriction). See `Resources/7-Zip-License.txt` (copied into the app) and
https://www.7-zip.org/license.txt.

## Project layout

```
Package.swift                      Swift Package (macOS 13+, SwiftUI)
Sources/ArchiveExplorer/
  ArchiveExplorerApp.swift         App entry, menus, Settings scene
  Models/ArchiveKind.swift         Format catalog, extension + signature detection
  Models/ArchiveItem.swift         Scan result, extraction result, access problem
  Services/ArchiveScanner.swift    Recursive background scanner (actor)
  Services/Extractor.swift         Per-format extraction, nested, media-only, free-space
  Services/ExternalArchiveTool.swift  Bundled 7zz / Homebrew 7zz / unar
  Services/ProcessRunner.swift     Deadlock-free tool runner + cancel registry
  Services/MultiPart.swift         Split-archive grouping
  Services/ExtractionIndex.swift   Already-extracted index in the Playground
  Services/LZ4Decoder.swift        Built-in .lz4 decoder
  Services/MediaInspector.swift    Media / code / software classification
  Services/ManifestWriter.swift    Run manifest + per-folder .ninaivu.json
  SelfTest/SelfTest.swift          `--self-test` suite
  Services/PlaygroundStore.swift   Playground + recent folders (security-scoped bookmarks)
  Services/PermissionsHelper.swift Full Disk Access check, permission normalization
  Services/UniqueName.swift        name_<random> folder naming
  ViewModels/ExplorerViewModel.swift
  Views/                           Onboarding, Explorer table, results, settings
Resources/Info.plist, .entitlements
Scripts/build-app.sh               Builds and signs Archive Explorer.app
```
