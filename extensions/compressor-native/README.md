# Compressor for Vehla

Compress images, videos, PDFs and other files from inside [Vehla](https://github.com/ibuhs/vehla-extensions), without visible quality loss. Drop files into a Liquid Glass window, pick a destination folder, and Compressor saves the compressed version next to a copy of the original.

**Author:** Ahmad Jerow

## Features

- **Drag and drop, or pick files.** Images, videos, PDFs, documents and folders, in batches. Items dragged from apps such as Photos, Mail or a browser are copied into Compressor's storage at drop time and given human names from their capture date when the sending app supplies a machine name.
- **Change your mind any time.** The ⓧ on each row removes it before, during or after compressing. During a batch it stops just that item; files already saved are kept.
- **Fast batches.** Images, PDFs and zips are compressed 2 to 4 at once, depending on the Mac's processor cores, while videos run one at a time in their own lane alongside them.
- **Folders your way.** For each folder, choose **Zip folder** (one lossless archive, the default) or **Compress each file**, which compresses every file inside and recreates the folder's structure in the destination (skipping hidden files and symbolic links, and zipping packages such as `.app` bundles whole). Your last folder-mode choice is remembered for new folders.
- **Original kept.** Every compressed file is saved in your destination folder beside an untouched copy of the original. Name clashes become `name (1).ext`, so nothing is overwritten.
- **Never bigger.** A result is kept only if it is at least 3% smaller than the original. Otherwise you get the untouched original and a note saying it is already well optimised. Already-compressed formats (such as `.zip`, `.docx`, `.mp3` and `.gif`) are copied directly without re-encoding.
- **Quality presets.** Smaller, Balanced (the default, visually lossless) and Best quality.
- **Animated progress.** Each item and the whole batch get a glowing progress bar with a slider-style thumb, with the total space saved (and any failures) shown in the header when done.
- **Fast video (optional).** Uses the Mac's hardware encoder (`hevc_videotoolbox`): about 6x faster, with files roughly 8-28% larger at the same visual quality. Falls back to the standard software encoder automatically if needed.
- **Move originals to Trash (optional, off by default).** Turning this on asks for confirmation first. After a file is compressed, its copy in the destination is checked byte for byte before the original is moved to the Trash. Originals are never trashed if the file failed, wasn't compressed, changed while being compressed (still downloading, syncing or recording), already lives in the destination folder, or was copied from another app (such as Photos). A folder compressed file by file is only trashed once nothing remains in it that wasn't copied, such as dotfiles or symbolic links (Finder's `.DS_Store` and `.localized` are ignored).
- **Clear error handling and retry.** Failed rows show the failure reason, the full, untruncated error message, a suggested fix, and a **Copy details** button. When a batch finishes with failed rows, **Retry N failed** re-runs only those failed rows with your current settings, and both the header summary and finish notification report the failure count.
- **Free-space check** before a batch starts, so a big job doesn't fail halfway.
- **Keeps your Mac awake** while a batch is running by preventing idle sleep only (closing the lid still sleeps the Mac).
- **Missing-tool check.** If a required Homebrew tool isn't installed, the window says what's missing, gives you the install command, and re-checks automatically when you switch back to Vehla.
- **Plain or tinted Liquid Glass,** switchable from the palette button in the header (plain system Liquid Glass is the default).

| Type | Method | Quality |
|---|---|---|
| JPEG, HEIC | macOS `sips` | High-quality re-encode: JPEG 75 / 85 / 92, HEIC 70 / 80 / 90 by preset |
| WebP | `cwebp` | High-quality re-encode: 75 / 85 / 92 by preset |
| PNG | `oxipng` if installed, otherwise `ffmpeg` | Lossless |
| Video (`mp4`, `mov`, `m4v`, `mkv`, `avi`, `webm`) | `ffmpeg`, H.265 | `libx265` CRF 28 / 24 / 20 by preset, or Apple's hardware encoder (`hevc_videotoolbox`) with Fast video |
| PDF | Ghostscript (`gs`) | `/ebook` (150 dpi), `/printer` (300 dpi) or `/prepress` (300 dpi, colour fidelity) by preset |
| Other files and folders | `zip -9` | Lossless |

Audio streams in `aac`, `apple_apac`, `alac`, `ac3`, `eac3` or `mp3` are copied untouched (other codecs are encoded to AAC 160 kbps). iPhone videos with spatial audio (`apple_apac`) keep that audio unchanged in a `.mov`; other videos are saved as `.mp4`.

## Requirements

- A Mac with Apple Silicon, and [Vehla](https://github.com/ibuhs/vehla-extensions).
- macOS 14 or later (macOS 26 or later for the Liquid Glass look; earlier versions fall back to frosted material).
- These tools, installed with [Homebrew](https://brew.sh):

  ```sh
  brew install ffmpeg ghostscript webp
  brew install oxipng   # optional: smaller PNGs
  ```

- To build it yourself: Xcode with Swift 6 or later.

## Download

Get the latest package from [Releases](https://github.com/aj-salafee/vehla-compressor/releases/latest): no Xcode needed. Because the bundle is ad-hoc signed and not notarised by Apple, clear macOS's quarantine flag before installing it in Vehla (see [Installing and clearing macOS quarantine](#installing-and-clearing-macos-quarantine) below).

## Build and install

To build it yourself instead:

```sh
cd compressor-native
./build.sh
```

Then, in Vehla, open **Settings → Store → Install Local Package** and choose `compressor-native/dist/CompressorGlass` (it contains only `bin/` and `extension.json`). Open **Compressor** from the palette (`compressor`, `squeeze` or `shrink`).

Compressor is a Vehla *native workspace*. It runs inside Vehla's own process with full app access, so Vehla shows a risk warning and asks for your consent the first time you open it and after every update. Vehla runs its own copy of the package, so reinstall it after any change.

## Troubleshooting

### Missing Homebrew tools

If `ffmpeg`, `ffprobe`, `gs` (Ghostscript) or `cwebp` (WebP) isn't found, Compressor shows an orange banner at the top of the window listing which formats are affected and the exact `brew install` command to run:

```sh
brew install ffmpeg ghostscript webp
```

- Use **Copy install command** to paste it into Terminal.
- If Homebrew itself isn't installed, the banner also shows a **Get Homebrew** button linking to [brew.sh](https://brew.sh).
- Once installation finishes, switch back to Vehla (Compressor re-checks automatically when Vehla becomes active) or click **Check again**.
- If only `oxipng` is missing, Compressor shows a dismissible tip banner (`brew install oxipng`); PNG compression still works losslessly using `ffmpeg` without it.
- Compressor searches `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin` and `/bin`.

### macOS privacy blocks (Desktop, Documents, Downloads)

If saving to a protected folder such as **Desktop**, **Documents** or **Downloads** fails with a **Permission denied** error ("macOS blocked access to …"):

1. Open **System Settings → Privacy & Security → Files & Folders**.
2. Find **Vehla** and allow access to the folder you want to save into.
3. Alternatively, choose a different destination folder and click **Retry N failed**.

### Items dragged in from Photos or other apps

Finder drops link to real files on disk, but apps such as **Photos**, **Mail** and web browsers hand over temporary files (under `TemporaryItems` or `NSIRD_…`) that macOS empties right after the drop finishes.

- Compressor copies those items into its own storage at drop time and labels them **copied from another app**.
- When an app supplies a machine-generated name (such as Photos' `uuid=…&code=…`), Compressor reads the capture date from the photo's EXIF or video's QuickTime metadata and names it `Photo YYYY-MM-DD at HH.MM.SS.ext` or `Video YYYY-MM-DD at HH.MM.SS.ext` (falling back to the drop time if the file has no capture date).
- Compressor deletes its temporary copy once the file finishes, when you remove the row, or when you start a new batch. If a dropped item fails, its copy is kept until you retry, remove it, or start a new batch.
- Copies imported from another app are never moved to your Trash, even when **Move originals to Trash** is turned on.
- If the sending app hadn't finished exporting the item, you may see `"The dropped file was empty. Try dragging it in again."` — wait a moment (for example, while Photos downloads from iCloud) and drag it in again.

### "Already well optimised" and "Already compressed"

Neither of these is an error:

- **Already well optimised** means the file was compressed, but the result wasn't at least 3% smaller than the original. Compressor keeps only the untouched copy of the original so you never end up with a larger or needlessly re-encoded file.
- **Already compressed** appears for formats that are already compressed (`.zip`, `.gz`, `.bz2`, `.xz`, `.7z`, `.rar`, `.dmg`, `.docx`, `.xlsx`, `.pptx`, `.mp3`, `.m4a`, `.aac`, `.flac`, `.ogg`, `.gif`). Compressor skips re-encoding and saves a copy of the original.

### Installing and clearing macOS quarantine

- Always pick `compressor-native/dist/CompressorGlass` in Vehla's **Settings → Store → Install Local Package** (not the repository root or `compressor-native/`). That folder contains only `bin/` and `extension.json`.
- If you downloaded a release zip from GitHub, macOS flags downloaded files with a quarantine attribute. Because Compressor is ad-hoc signed and not notarised by Apple, clear the flag in Terminal before installing:

  ```sh
  xattr -dr com.apple.quarantine /path/to/CompressorGlass
  ```

- Vehla copies the package into its own storage on install, so after rebuilding or downloading a newer release, reinstall `CompressorGlass` in Vehla.

### Failure messages: what each means and what to do

When a file fails, the original is never moved, deleted or sent to the Trash, and no temporary staging or `.partial` files are left in the destination. Each failed row shows its reason, full message, suggested fix, and a **Copy details** button (copies file name, reason, message and suggested fix to the clipboard).

| Reason | What it means | What to do |
|---|---|---|
| **Missing tool** | A required Homebrew tool (`ffmpeg`, `gs` or `cwebp`) isn't installed or isn't in the searched paths. | Run the `brew install` command shown in the error or top banner, switch back to Vehla, and click **Retry N failed**. |
| **Permission denied** | macOS blocked reading the source or writing to the destination folder. | Allow Vehla under **System Settings → Privacy & Security → Files & Folders**, or pick a writable destination folder, then retry. |
| **Empty or unreadable file** | The file is 0 bytes, was moved/deleted before compressing, or the tool couldn't read it (for example, a damaged file or a folder masquerading as an image). | Check that the file exists and opens normally in Preview or QuickTime. If dragged from Photos or another app, drag it in again. |
| **Tool error** | The underlying tool (`sips`, `ffmpeg`, `gs`, `cwebp`, `oxipng` or `zip`) exited with an error. | Check that the file opens normally and isn't corrupted, or try a different quality preset. Use **Copy details** if you need to inspect or share the full tool output. |
| **Destination inside source folder** | You tried to compress a folder into itself or a subfolder inside it. | Choose a destination folder outside the folder being compressed, then click **Retry N failed**. |
| **Cancelled** | You cancelled the batch while this item was running. Cancelled items return to the queue and are never counted as failed. | Click **Compress** again if you still want to run them. |
| **Error** | Another filesystem or unexpected error (such as running out of disk space while saving). | Read the full message and suggested fix on the row, free up space or pick another destination, and click **Retry N failed**. |

**Notes on retrying and partly-failed folders:**

- **Retry N failed** appears when a batch finishes with failed rows (it is hidden when there are none and unavailable while a batch is running). It re-runs only the failed rows using your current destination, quality and toggle settings, leaving already-completed rows untouched.
- If a folder set to **Compress each file** compresses some files and fails on others, its row stays completed and displays **N file(s) failed (not retried)** so Compressor doesn't re-run the successful files or create duplicate mirror folders. Up to 3 failed files are shown in the row (with `"and N more — use Copy details for the full list"` if there are more); click **Copy details** to copy every failed file's path relative to the folder along with its reason and message.
- Before a batch starts, a **Not enough free space** notice above the footer means the destination or startup disk (used for temporary working files) doesn't have enough room for the batch. Free up space, choose another destination, or split the batch into smaller runs.
- Removing every row while a batch is running stops the batch cleanly and notifies that the batch was stopped.

## Tests

```sh
cd compressor-native
swift test
```

The tests use real files and the real tools. Two are opt-in: a large-file test (`LARGE_FILE` and `LARGE_OUT`) and a screenshot test (`SNAPSHOT_DIR`).

## What's in this repo

| Folder | What it is |
|---|---|
| `compressor-native/` | The Compressor: a SwiftUI Liquid Glass workspace for Vehla |
| `sdk/` | Copies of Vehla's SDKs. `compressor-native` builds against the Swift one (`sdk/swift`) |

## Tested

Verified on real files, including a 4.5 GB video (about 12.5 minutes) and a 500-page, 1.4 GB PDF. Larger single images and very large batches have not been tested.

## Licence and credits

Compressor is released under the [MIT licence](LICENSE). Copyright (c) 2026 Ahmad Jerow.

The SDKs in `sdk/` come from [ibuhs/vehla-extensions](https://github.com/ibuhs/vehla-extensions) and are used under its MIT licence (see `sdk/swift/LICENSE`).
