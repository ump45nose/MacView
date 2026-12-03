# MacView

MacView 是 Mac 上的看图与漫画阅读器。整幅看《神奈川冲浪里》时，富士山藏在浪下。放大同一张图，浪尖的线条、飞沫和纸纹才分开。收起两侧面板，把屏幕留给画。

MacView is an image and comics reader for Mac. Fit Hokusai’s Great Wave to the window and Mount Fuji sits beneath the swell. Zoom in and the lines of the crest separate into spray and paper grain. Fold away the sidebars to give the print the screen.


[简体中文](README.zh-CN.md)

MacView is a fast, native macOS image browser inspired by [NeeView](https://github.com/neelabo/NeeView), built with Swift 6 and AppKit. It is made for reading comics, browsing large photo libraries, and viewing folders on a NAS or local drive that mix images and videos.

## Highlights

### Fast to open, smooth on huge images

Folders and high-resolution images open without making you wait, and cached libraries come back almost instantly. Very large images load in tiles as you pan and zoom instead of decoding the entire canvas at once, so memory stays low even on massive files.

On an Apple M1 Pro with test fixtures, opening an uncached 3600×5400 JPEG takes **88 ms (P95)**, returning to a cached 10,000-item folder fills the first screen of 60 thumbnails in **26 ms (P95)**, and a **20,000 × 20,000 px** image renders its first tile in **≤ 454 ms** with **88–89 MB** peak memory.

### Network drives without the freeze

Browse system-mounted SMB and NFS shares just like local folders. If a NAS slows down or disconnects, MacView keeps network reads isolated from the interface so the window stays responsive and never traps you in a force-quit. In NFS fault tests, stalled shares are flagged in **about 10 seconds**, recover within **1.1 seconds** after reconnecting, and the app still quits in **6 ms** even while a network read is hung.

Your reading history and saved page positions follow the network share itself rather than a temporary mount folder, and moving files across volumes verifies the copy before removing the original.

### Browse archives without unpacking

Open unencrypted ZIP/CBZ, TAR, TAR.GZ, and GZIP archives directly—including archives nested inside other archives—without extracting temporary folders across your disk. Archive contents stay read-only so your original comic packs and photo bundles remain untouched.

### Read comics, photo sets, and videos your way

Switch freely between single-page, double-page spreads (with right-to-left comic order, cover-page, and wide-page options), vertical strip for webtoons, horizontal strip for panoramas, and a waterfall overview. Animated images and videos play right inside the viewer, and hovering over a video thumbnail in the gallery lets you scrub through preview frames and click to start playback right from that spot.

### A workspace shaped to your habits

Dock panels to the left, right, or bottom edge, stack them in tabs or splits, or float them as separate windows—then save named layouts for organizing versus reading. Customize keyboard shortcuts (including multi-key sequences), mouse gestures, click zones, scroll wheel and trackpad actions, menus, toolbars, fonts, themes, and reusable display/color profiles. When moving to another Mac, export and import all of your MacView data in one file.

### Extend with scripts and plugins

Automate workflows with JavaScript scripts and custom shell or app commands, or add plugins for remote image sources (such as WebDAV or online galleries), custom HTML/JavaScript panels, and external image filters. Manage everything in Settings → Extensions; see [Examples/Plugins](Examples/Plugins/) for working examples and [PluginSupport/python](PluginSupport/python/) for the Python helper module.

## Full feature list

Image decoding uses ImageIO, and video playback uses AVFoundation (MP4/MOV/M4V). Files inside archives are read-only; RAR, 7z, and encrypted archives are not supported. Ratings and tags can be written to JPEG, TIFF, and HEIC files only.

<details>
<summary>Show all features</summary>

- **Folders and archives**: Browse local folders, system-mounted SMB/NFS volumes, and unencrypted ZIP/CBZ, TAR, TAR.GZ, and GZIP archives, including nested archives and optional recursive subfolder browsing.
- **Reading and zoom**: Single-page, double-page, vertical continuous, horizontal continuous, and waterfall modes; natural, Chinese pinyin, date, size, type, and random sorting; fit-to-window/width/height, fill, 1:1 device pixels, cursor-centered zoom, loupe, and keep-zoom-across-pages.
- **Media and color**: Animated GIF/APNG/WebP playback, AVFoundation video playback with hover-scrub previews in galleries and on the viewer timeline, and real-time display profiles with basic color adjustments (brightness, contrast, saturation, gamma, warmth, tint) and custom backgrounds.
- **Panels and windows**: Multiple windows and native macOS tabs with restored reading positions; dockable and floating panels (bookshelf, page list, history, bookmarks, playlists, classify, info, effects, and plugin panels) with list, table, grid, and waterfall views.
- **Organization and file operations**: Bookmarks (nested folders), browsing history, cross-book playlists viewable as virtual books, indexed search, ratings and tags, quick number-key classification, and file copy, move (with cross-volume verification and crash recovery), rename, and delete (local Trash or per-volume recycle folder on network shares).
- **Customization and data portability**: Per-book, per-path-rule, and global settings; custom shortcuts, mouse gestures, trackpad gestures, click zones, scroll wheel, menus, toolbars, fonts, light/dark themes, title-bar style, window opacity, always-on-top, named layout schemes, and one-file user data export/import.
- **Extensibility**: JavaScript scripts with event hooks, external app/shell commands, and plugins for commands, remote sources, HTML/JavaScript panels, and external-process image filters.

</details>

## System requirements

- macOS 27 or later on Apple silicon. Public builds are arm64 only.
- To build from source: Xcode with the macOS 27 SDK, and [Homebrew](https://brew.sh/) for XcodeGen.

## Download and install

1. Download the ad-hoc ZIP package from [GitHub Releases](https://github.com/ump45nose/MacView/releases) together with its matching SHA-256 checksum. To verify the download, run `shasum -a 256 -c` with the checksum filename in your download directory.
2. Extract the ZIP and move `MacView.app` into `/Applications`.
3. Public builds are ad-hoc signed, not notarized. If macOS blocks the first launch, try opening the app from Finder's right-click menu, or remove the download quarantine attribute:

   ```sh
   xattr -dr com.apple.quarantine /Applications/MacView.app
   ```

   Open MacView normally afterward.

## Build from source

Clone the repository and build the app:

```sh
git clone https://github.com/ump45nose/MacView.git
cd MacView
brew install xcodegen
make build
```

The Debug app is built under `build/DerivedData/Build/Products/Debug/MacView.app`. Launch it with `make run`.

To run the test suite:

```sh
make test
```

### Local signing and installation

Development builds and Debug self-tests remain ad-hoc signed. Rebuilding them may cause macOS to ask for network-volume access again.

For a stable local installation identity, create the local self-signed certificate once, then build and install a fresh local package:

```sh
scripts/setup-signing.sh
scripts/install.sh local --build
```

The first command may request Keychain authorization. The local installation channel reuses the same `MacView Local Development` identity across builds so network-volume permissions persist across reinstalls, separate from the ad-hoc public distribution channel. You can also package builds directly with `scripts/package.sh --local` (local) or `scripts/package.sh --adhoc` (public).

### Contributing

Keep personal paths, network addresses, and credentials out of the repository. Optional local network test settings are described in [Fixtures/environment.example.json](Fixtures/environment.example.json).

Run the generic privacy check before submitting changes:

```sh
scripts/privacy-check --staged --generic-only
```

CI checks generic privacy rules. OCR of changed screenshots runs only in the local pre-push hook, because Vision text recognition is unavailable on GitHub's macOS runners. If you maintain a private, nonempty exact-pattern file at `~/.config/macview/privacy-patterns.txt`, install the repository's pre-push hook:

```sh
scripts/install-hooks.sh
```

The hook checks the history root and outgoing commits and requires the private pattern file. Contributors without that file should use `--generic-only` explicitly for local checks.

## License

MacView is available under the [MIT License](LICENSE). See [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES) for the licenses of bundled third-party software.
