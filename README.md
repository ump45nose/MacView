<p align="center">
  <img src="App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-128x128@2x.png" width="96" alt="MacView">
</p>

<h1 align="center">MacView</h1>

<p align="center">
  <b>Fast. Beautiful. Yours.</b><br>
  A native Swift 6 &amp; AppKit image and comics viewer for Mac.
</p>

<p align="center">
  <a href="https://github.com/ump45nose/MacView/releases/tag/v0.1.0">Download v0.1.0</a> ·
  <a href="docs/promo/macview-promo.mp4">Watch 55s video</a> ·
  <a href="README.zh-CN.md">简体中文</a> ·
  macOS 27+ · Apple Silicon · MIT
</p>

[![MacView promo preview](docs/promo/macview-demo.gif)](docs/promo/macview-promo.mp4)

## Huge images, no waiting

Open high-resolution photos and massive directories without staring at a spinner. Oversized canvases decode in tiles as you pan and zoom instead of loading the entire bitmap at once, keeping memory flat even on 400-megapixel files.

On an Apple M1 Pro (test fixtures): an uncached 3600×5400 JPEG opens in **88 ms (P95)**; reopening a cached 10,000-item folder fills the first screen of 60 thumbnails in **26 ms (P95)**; a **20,000 × 20,000 px** image renders its first tile in **≤ 454 ms** at **88–89 MB** peak memory.

![Fast decoding and huge image zoom](docs/promo/section-fast.gif)

## Comics, galleries, webtoons — all beautiful

Built with native AppKit so scrolling, zooming, and window chrome feel right at home on macOS. Switch instantly across **five reading modes**: single-page, double-page spreads (with right-to-left manga order, cover-page, and wide-page options), vertical strip for webtoons, horizontal strip for panoramas, and a masonry waterfall overview.

Light and dark themes, clean or borderless title bars, adjustable window opacity, and real-time color profiles let the interface step back and leave the screen to the artwork.

![Five reading modes and light/dark themes](docs/promo/section-beautiful.gif)

## Make every part yours

Dock panels to the left, right, or bottom edge, stack them as tabs or splits, or float them as separate windows—then save named layouts like *Organize* and *Reading* for one-click switching.

Remap shortcuts (including multi-key sequences), mouse gestures, click zones, trackpad and scroll wheel actions, menus, toolbars, and fonts. Settings apply across three layers—per-book, per-path rule, and global—and everything exports into a single portable file when you move to a new Mac.

![Dockable panels, layouts, and customization](docs/promo/section-yours.gif)

## And more

| Feature | What it does |
| --- | --- |
| **Direct archive reading** | Open unencrypted ZIP/CBZ, TAR, TAR.GZ, and GZIP archives—including nested archives—read-only without unpacking temporary folders *(RAR, 7z, and encrypted archives not supported)* |
| **NAS without the freeze** | Browse system-mounted SMB/NFS shares with isolated network I/O; in M1 Pro NFS fault tests, stalls flag in **~10 s**, recover in **1.1 s**, and quit takes **6 ms** even while hung |
| **Animated images & video** | Play GIF/APNG/WebP and AVFoundation videos (MP4/MOV/M4V) inside the viewer, with hover-scrub preview frames in galleries and on the timeline |
| **Real-time color & backgrounds** | Live brightness, contrast, saturation, gamma, warmth, tint, and custom backgrounds saved as reusable display profiles |
| **Library & file management** | Nested bookmarks, history, cross-book playlists viewable as virtual books, indexed search, quick number-key classification, verified cross-volume moves, and JPEG/TIFF/HEIC ratings & tags |
| **Scripts & plugins** | Event-driven JavaScript scripts, external shell/app commands, and plugins for remote sources (e.g. WebDAV), HTML/JS panels, and external image filters ([Examples/Plugins](Examples/Plugins/), [PluginSupport/python](PluginSupport/python/)) |
| **One-file data portability** | Export and import all settings, library state, layout schemes, scripts, and plugins in a single archive |

## Install

<details>
<summary>Download from GitHub Releases (v0.1.0 · Apple Silicon)</summary>

Requires **macOS 27+** on Apple silicon (arm64).

1. Download the ad-hoc ZIP and matching `.sha256` checksum from [v0.1.0 Releases](https://github.com/ump45nose/MacView/releases/tag/v0.1.0), then verify with `shasum -a 256 -c <checksum-file>`.
2. Extract the ZIP and move `MacView.app` into `/Applications`.
3. Public builds are ad-hoc signed, not notarized. If macOS blocks the first launch, right-click `MacView.app` in Finder and choose **Open**, or remove the quarantine attribute:

```sh
xattr -dr com.apple.quarantine /Applications/MacView.app
```

</details>

<details>
<summary>Build from source</summary>

Requires macOS 27 SDK (Xcode) and [Homebrew](https://brew.sh/) for XcodeGen.

```sh
git clone https://github.com/ump45nose/MacView.git
cd MacView
brew install xcodegen
make build
make run
```

Run tests with `make test`. For local persistent signing (`scripts/setup-signing.sh`, `scripts/install.sh local --build`), packaging, privacy checks (`scripts/privacy-check`), and pre-push hooks, see [docs/development.md](docs/development.md).

</details>

## License & credits

Inspired by [NeeView](https://github.com/neelabo/NeeView). MacView is released under the [MIT License](LICENSE). Bundled third-party licenses are listed in [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES); promo imagery and audio credits are in [docs/promo/credits.md](docs/promo/credits.md).
