# Archive Explorer

A native SwiftUI Mac app that scans a folder tree for archives, lists them in a File
Explorer screen, and extracts any selection into your **Archival Playground**, each
archive in its own uniquely named folder (`photos_ab3k9/`).

## Requirements

- macOS 13 Ventura or newer
- Xcode 15 or newer (for the Swift toolchain). Nothing else to install: extraction
  uses tools that ship with macOS (`tar`/libarchive, `ditto`, `unzip`, `hdiutil`).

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

## Using the app

1. **First launch:** choose the Archival Playground folder. This is remembered and can
   be changed in Settings (⌘,).
2. **Scan Folder** (⌘O): pick any folder. Every subfolder is walked in the background
   with live progress. Recent scan folders are listed for quick reuse.
3. **Explorer screen:** sort by any column, search by name or path, filter by type,
   multi-select with ⌘/⇧-click or Select All (⌘A).
4. **Extract** (⌘E, or double-click): each selected archive is extracted into
   `Playground/<name>_<code>/`. A summary lists successes and failures with a
   Show-in-Finder button for each.

## Supported formats

zip, zipx, jar/war/ear, ipa/apk, rar (v4 and v5), 7z, tar, tar.gz/tgz, tar.bz2,
tar.xz, tar.zst, gz, bz2, xz, zst, lzma, lz4, iso/img, dmg/sparseimage/sparsebundle,
cpio, xar, pkg/mpkg, ar/deb, cab, lha/lzh, warc.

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

Encrypted zips and dmgs can be retried with a password from the results screen.
Encrypted rar and 7z archives are listed but cannot be extracted with the built-in
tools; the results screen explains this per archive.

## Project layout

```
Package.swift                      Swift Package (macOS 13+, SwiftUI)
Sources/ArchiveExplorer/
  ArchiveExplorerApp.swift         App entry, menus, Settings scene
  Models/ArchiveKind.swift         Format catalog, extension + signature detection
  Models/ArchiveItem.swift         Scan result, extraction result, access problem
  Services/ArchiveScanner.swift    Recursive background scanner (actor)
  Services/Extractor.swift         Per-format extraction via bundled macOS tools
  Services/PlaygroundStore.swift   Playground + recent folders (security-scoped bookmarks)
  Services/PermissionsHelper.swift Full Disk Access check, permission normalization
  Services/UniqueName.swift        name_<random> folder naming
  ViewModels/ExplorerViewModel.swift
  Views/                           Onboarding, Explorer table, results, settings
Resources/Info.plist, .entitlements
Scripts/build-app.sh               Builds and signs Archive Explorer.app
```
