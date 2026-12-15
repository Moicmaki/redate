<div style="font-size: 14px; line-height: 1.6;">

# ReDate

**macOS utility** to fix file dates — locally, with no account and no network.

ReDate changes the **creation date** and **modification date** shown in the Finder. On request, it can also align **embedded dates** in supported formats (EXIF, XMP, QuickTime). All processing stays on your Mac: no telemetry, no metadata upload.

| | |
|---|---|
| **Version** | 1.0.0 |
| **Platform** | macOS 14+ · Apple Silicon (arm64) |
| **UI** | SwiftUI, French · Liquid Glass on macOS 26, system fallback on 14–15 |
| **Engine** | Bundled ExifTool 13.68 (`/usr/bin/perl`) |

---

## What it does

When photos or videos show the wrong date in the Finder (import, copy, time zone, camera), ReDate lets you:

1. **Fix Finder dates** — creation, modification, or both
2. **Optionally align embedded metadata** — so photo / video apps see the same date
3. **Keep a safety net** — backups of originals before embedded writes, Finder date restore during the session

---

## Build from source

**Requirements:** macOS 14 or later, Apple Silicon Mac, Xcode.

1. Clone this repository
2. Open `ReDate.xcodeproj` in Xcode
3. Scheme **ReDate** · **Debug** configuration · run with ⌘R

The project can be regenerated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) if you change the source layout.

### Tests

```bash
xcodebuild -project ReDate.xcodeproj -scheme ReDate -configuration Debug \
  -destination 'platform=macOS,arch=arm64' test -only-testing:ReDateTests
```

---

## How to use

1. **Select** — drop files or a folder, or use **Choisir des fichiers…** (⌘O) / **Choisir un dossier…** (⇧⌘O). Nothing is written at this step.
2. **Review** — each file shows its type, current dates, and embedded compatibility. You can remove items or clear the list.
3. **Choose dates** — enable creation and/or modification; one shared date or two distinct dates; **Maintenant** freezes the current time. The time zone is shown.
4. **Embedded dates (optional)** — enable **Harmoniser également les dates internes**. The preview lists formats that will be updated, Finder-only files, and ignored fields. **Conserver une copie des originaux** is on by default.
5. **Save** — watch progress (you can stop), then per-file results: show in Finder, open backups, copy the summary, restore Finder dates only, or finish.

**Annuler** (or Escape) before saving leaves files untouched.

---

## Supported formats

| Formats | Finder dates | Embedded dates |
|---|---|---|
| JPEG, JPG, TIFF, TIF | Yes | EXIF and XMP (standard EXIF fields created if missing) |
| PNG | Yes | Existing EXIF/XMP and `PNG:ModifyDate` if present |
| HEIC, HEIF, WebP | Yes | Existing EXIF/XMP |
| MP4, MOV, M4V | Yes | QuickTime (tracks / media in UTC), plus Keys/XMP when present |
| GIF | Yes | Existing XMP only; otherwise Finder only |
| RAW (DNG, CR2, CR3, NEF, ARW…) | Yes | Finder only |
| AVI, MKV, WebM | Yes | Finder only |
| Other regular local files | Yes, if the volume allows | Finder only |

**Embedded write skipped** (Finder only): signed C2PA/JUMBF provenance, content that does not match the extension.

**Rejected with an explanation:** symbolic links, aliases, hard links, packages (`.app`, photo libraries…), special files, network volumes, undownloaded iCloud placeholders, and off-volume items when scanning a folder.

Batch limit: **1,000 files**.

---

## Backups and restore

### Persistent backup

On by default for embedded writes. Typical folder:

`~/Documents/ReDate Sauvegardes/ReDate-YYYYMMDD-HHmmss-<id>/`

Each original is copied (SHA-256 verified). A `manifeste.json` stores name, paths, original Finder dates, digest, and status. Another folder can be chosen via **Modifier…**.

### Temporary rescue copy

Always created during an embedded write, even without a persistent backup:

`~/Library/Application Support/ReDate/Secours/<id>/`

Removed after final verification.

### Restore

- **Finder only, during the session** — **Restaurer les dates** on the result screen (verified; refused if the file changed).
- **Embedded dates** — recover the original from the backup folder and `manifeste.json`, then put it back in place.
- **Interrupted run** — on next launch, ReDate reports the unfinished operation and rescue copies; nothing is restored automatically.

A **Finder-only** operation never copies the file.

---

## Limitations

- Really tested on **macOS 26.1** (Apple Silicon). macOS 14 and 15 are supported in code (including UI fallback) but not validated on device.
- Embedded dates require `/usr/bin/perl`. If it is missing, the embedded option is blocked; Finder mode still works.
- Verification tolerance: 1 s, or 2 s on FAT/exFAT. A date the volume cannot represent fails explicitly.
- Embedded write needs free space of at least **2 × file size + 16 MB** (more if the rescue copy is on the same volume).
- Embedded write changes the overall digest, inode, and ctime — expected. Pixels and audio/video streams are verified identical.
- Not a provenance / evidence tool: access time, ctime, and out-of-scope proprietary metadata are not modified.

---

## Project layout

```
ReDate/           SwiftUI app (models, services, views)
ReDateTests/      Unit tests and fixtures
ReDateUITests/    UI tests
ReDate.xcodeproj  Xcode project
project.yml       XcodeGen definition (optional)
```

---

## Third-party licenses

ExifTool is bundled under the Perl terms (Artistic / GPL). Details: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

---

## Author

**Rajohnson Mihajaniaina**

ReDate 1.0.0 — © 2026 Rajohnson Mihajaniaina. All rights reserved.

</div>
