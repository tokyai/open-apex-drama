<div align="center">
  <img src="assets/images/logo-transparent.svg" alt="ApexDrama Logo" width="160">
  <h1>ApexDrama</h1>

  An unofficial third-party short-drama client. No account required, free to use.

  English | [简体中文](README.md)

  [![Release](https://img.shields.io/github/v/release/Sxuan-Coder/open-apex-drama?style=flat&color=3DDC84&logo=github&logoColor=white&label=Latest)](https://github.com/Sxuan-Coder/open-apex-drama/releases/latest) [![Platforms](https://img.shields.io/badge/Platforms-Android%20%C2%B7%20iOS%20%C2%B7%20Windows%20%C2%B7%20macOS%20%C2%B7%20Linux-3DDC84?style=flat)](https://github.com/Sxuan-Coder/open-apex-drama/releases/latest)

  <a href="https://trendshift.io/repositories/367301?utm_source=trendshift-badge&utm_medium=badge&utm_campaign=badge-trendshift-367301" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/trendshift/repositories/367301/daily?language=Dart" alt="Sxuan-Coder%2Fopen-apex-drama | Trendshift" width="250" height="55"></a>

  [![Downloads](https://img.shields.io/github/downloads/Sxuan-Coder/open-apex-drama/total?style=flat&color=FFD559)](https://github.com/Sxuan-Coder/open-apex-drama/releases/latest)
  [![License](https://img.shields.io/badge/License-AGPL_v3-blue?style=flat)](https://www.gnu.org/licenses/agpl-3.0)
  [![Website](https://img.shields.io/badge/Website-apexdrama.sxapex.com-FF6B9D?style=flat&logo=googlechrome&logoColor=white)](https://apexdrama.sxapex.com)
  [![Telegram](https://img.shields.io/badge/Telegram-ApexDrama-26A5E4?style=flat&logo=telegram&logoColor=white)](https://t.me/ApexDrama)
</div>

## Screenshots

### Mobile

<table>
  <tr><th>Home</th><th>Watch</th><th>Detail</th><th>Player</th><th>Rankings</th></tr>
  <tr>
    <td><img src="docs/screenshots/mobile-home.jpg" width="140"></td>
    <td><img src="docs/screenshots/mobile-watch.jpg" width="140"></td>
    <td><img src="docs/screenshots/mobile-detail.jpg" width="140"></td>
    <td><img src="docs/screenshots/mobile-player.jpg" width="140"></td>
    <td><img src="docs/screenshots/mobile-rank.jpg" width="140"></td>
  </tr>
</table>

### Desktop

<table>
  <tr><th>Home</th><th>Player</th><th>Rankings</th><th>Detail</th></tr>
  <tr>
    <td><img src="docs/screenshots/macos-home.jpg" width="300"></td>
    <td><img src="docs/screenshots/macos-player.jpg" width="300"></td>
    <td><img src="docs/screenshots/macos-rank.jpg" width="300"></td>
    <td><img src="docs/screenshots/windows-detail.jpg" width="300"></td>
  </tr>
</table>

## Features

No login needed — anonymous device connects directly, browse the entire catalog without an
account. Available on Android, iOS, Windows, macOS and Linux, all sharing one Flutter
codebase, covering browsing, playback, casting, downloads and watch-data sync.
Linux support is experimental: real data works and in-app update notices are available
(web download, then replace manually); casting and WebDAV sync are not supported yet.

### Browsing

- **Home feed**: multi-channel content stream with a "shuffle" button; recent updates one
  screen away
- **Search**: search by title and watch results instantly; local search history is kept,
  multi-season titles are tagged "Season N", movies / comic dramas get their own tags
  instead of all being labeled as short dramas
- **Categories & rankings**: filter by genre with the last-used scene remembered; the
  desktop filter bar is a compact dropdown that fits on one screen; trending rankings
  update daily
- **Detail page**: synopsis, season switcher, episode grid (tap an episode number to jump
  straight into the player), one-tap favorite and system share

### Player (core)

- **Encrypted stream playback**: built-in decryption and playback protocol, handles
  signing and expiry automatically
- **Multiple quality levels**: switch on the fly during playback, no restart needed
- **Playback speed & long-press fast-forward**: speeds from 0.5x to 6x always available;
  on mobile long-press the screen to temporarily speed up, release to restore; on desktop
  hold the → key to temporarily speed up (a quick tap skips 5 seconds); mouse behavior
  unchanged
- **Episode picker & auto-next**: the episode panel is always at hand; the next episode
  starts automatically when one ends; on phones the next episode is preloaded so
  transitions are faster
- **Resume playback**: progress is saved every 5 seconds and restored automatically on
  re-entry
- **Sleep timer**: 15 / 30 / 60 / 90 minutes, or stop and exit after the current episode
- **Gestures**: single-tap play/pause, double-tap to switch in landscape, swipe to seek
- **Control-layer lock**: lockable in landscape fullscreen to prevent accidental touches;
  tap the lock icon to unlock
- **Danmaku (bullet comments)**: independent playback layer with toggles for on/off,
  font size, speed and position (scrolling / top / bottom), applied immediately

### Casting to TV

- **One-tap cast**: entry in the player top bar; cast to your smart TV / TV box at home;
  while casting you can seek, switch episodes, pause/resume and change devices; auto-next
  works and progress is still recorded to watch history
- **Encrypted shows cast too**: encrypted dramas cast directly and play normally on the TV
- **Hand back to local**: when casting ends, your phone / computer picks up from the exact
  episode and position the TV stopped at
- **Platforms**: Android / Windows / macOS enabled by default; iOS is experimental —
  enable it in settings, then add the TV manually by IP; casting is not yet available on
  Linux

### Downloads & offline playback

- **Single & batch download**: long-press an episode on the detail page to download it, or
  enter batch mode to select many at once; downloads also work from the player (mobile:
  in the "Playback settings" sheet; desktop: top-bar button)
- **Offline playback**: downloaded shows work with no network — keep watching on the road
  or on the subway
- **Download management**: the downloads page groups by drama with live progress; play
  offline or delete at any time
- **Storage location**: on phones, the app-specific directory (no storage permission
  needed); on Windows, `Videos\ApexDrama\downloads`; on macOS, `Movies/ApexDrama/downloads`;
  desktop users can change the directory in storage settings
- **Coverage**: most dramas support downloading; a few special formats are not supported
  yet and will be clearly indicated

### TV & remote control (Android TV)

- **Clear focus**: whichever item the remote points at is highlighted on screen — you
  always know what is selected
- **Back key behaves**: press back to step out gradually — out of content first, then back
  to home, and only then exit the app
- **Arrow keys everywhere**: page through home and watch screens with arrow keys; pick
  episodes in the list with up/down/left/right
- **Search on TV**: in remote mode the system input method opens with a split full-pinyin
  keyboard (typing on the left, results on the right); pressing search focuses the first
  suggestion, confirming it starts the real search
- **Long-standing TV bugs fixed**: dual audio playing at once, the same episode replaying
  its opening, leftover audio when quickly switching dramas, and similar issues

### Desktop enhancements (Windows / macOS / Linux)

- **Keyboard shortcuts**: Space play/pause, ←/→ seek ±10 s, ↑/↓ or PageUp/PageDown switch
  episodes, F fullscreen, M mute, Esc exit fullscreen or mini window
- **Mini window mode (Windows / macOS)**: keep watching in a floating mini window while
  doing other things
- **Picture rotation (Windows / macOS)**: rotate the video in the player to suit a
  portrait-oriented monitor
- **More efficient playback on Windows**: D3D11 hardware rendering, with automatic
  fallback to software decoding when hardware decode is unavailable
- **Liquid-glass sidebar & adaptive layout**: wide windows get a frosted-glass side
  navigation with "Rankings" and "Recent updates" promoted to top-level entries; narrow
  windows use bottom navigation
- **Wide two-column layout**: on wide windows the detail page shows drama info on the left
  and episodes on the right; settings is split into two columns too; search and category
  pages are wide-screen adapted as well

### Watch data & multi-device sync

- **Following / favorites / history**: stored locally, restored at launch, no login
- **WebDAV sync**: enter your own WebDAV address to sync watch data across devices;
  supports automatic sync (debounced and rate-limited) plus a daily check
- **Cover color seeds**: only a color seed is stored locally, so cover gradients can be
  rebuilt after links expire — no dependency on image URLs

### In-app updates

- **Automatic update check**: runs in the background after launch, falling back to
  China-mirror manifests when the GitHub API fails
- **Multi-mirror parallel download**: three China mirrors + the official direct link race
  at once; the fastest wins
- **Pre-download speed test**: each mirror's first-byte latency is measured in the
  background after launch; results are cached for 6 hours
- **Verify before install**: package integrity is checked before installation; a bad
  package never gets installed
- **One-tap install**: Android launches the installer directly when the download finishes;
  Windows ships an installer and a zip; iOS hands the IPA straight to SideStore / AltStore
  when installed, otherwise falls back to web download; macOS and Linux are web-download
  only, replaced manually

### Settings & privacy

- **Privacy control**: anonymous usage statistics can be disabled in settings
- **Feedback**: a direct feedback entry on the "Me" page
- **Storage & cache**: clear the cover cache in one tap without touching history or
  favorites

### Appearance

- **Light & dark themes**: follow the system; fully semantic color tokens, no hardcoded
  colors; the detail page follows the global theme, so light mode is no longer a
  full-dark page
- **Immersive covers**: cover-derived gradients and ambient glow on the detail page; an
  immersive portrait experience on mobile

## Requirements

- Android 7.0+
- Windows 10 / 11 (x64)
- iOS 15.0+
- macOS 13.0+ (Universal build, native support for Intel x86_64 and Apple Silicon arm64)
- Linux x64 (experimental, needs GTK 3 and libmpv; built on Ubuntu 24.04, verified to run
  on Ubuntu 20.04 and above)

## Download & install

Pick the package for your platform from
[Releases](https://github.com/Sxuan-Coder/open-apex-drama/releases/latest).

- **Android**: download the APK and allow installation when prompted.
- **Windows**: download the setup.exe installer, or unzip the portable zip and run.
- **iOS**: download the unsigned IPA and self-sign with AltStore, SideStore or Sideloadly.
  Playback and basic usage have been verified in an iOS simulator on a Mac.
- **macOS**: download macos-universal.zip, then drag ApexDrama.app into Applications.
  The build is ad-hoc signed and not Apple-notarized; after unzipping, keep
  ApexDrama.app and the bundled "首次打开.command" in the same folder and double-click the
  file to clear the quarantine flag and launch. If the system blocks the `.command`,
  right-click it → "Open" → "Open" again; otherwise run in a terminal:

  ```bash
  xattr -dr com.apple.quarantine /Applications/ApexDrama.app
  ```
- **Linux**: download linux-x64.tar.gz, unzip to get `bundle/`, and run `./apexduanju`
  in a terminal. GTK 3 and libmpv are required: `sudo apt install libmpv2` on
  Ubuntu 24.04 / Debian 13, or `libmpv1` on Ubuntu 20.04 / 22.04. Built on Ubuntu 24.04,
  verified to run on Ubuntu 20.04 and above.

## Build from source

```bash
flutter pub get
flutter run                            # debug run
flutter build apk --release --split-per-abi   # Android package
flutter build windows                  # Windows build
powershell -ExecutionPolicy Bypass -File tool\package_windows.ps1  # Windows packaging (zip + installer)
flutter build ios --release --no-codesign    # unsigned iOS app (build on a Mac)
./tool/package_macos.sh                     # macOS universal package (build on a Mac)
flutter build linux --release               # Linux desktop build (needs GTK 3 / libmpv / Go)
```

See [docs/build.md](docs/build.md) for environment requirements and signing configuration.

### About the SDK

The SDK is an unofficial third-party library (Apache-2.0) for the "fruit" platform's short
dramas, referenced as a git dependency pointing at a self-maintained fork (including
prebuilt native libraries and the latest playback-protocol fixes), supporting
Android / iOS / Windows / Linux; macOS talks to the same SDK Go core through a Swift
channel inside the Runner, and Linux through a native bridge generated at build time
(see the Linux desktop section of [docs/build.md](docs/build.md)).

## Community

Join the Telegram group for bug reports, feature ideas, or just to chat:

[![Telegram](https://img.shields.io/badge/Telegram-ApexDrama%20Group-26A5E4?style=flat&logo=telegram&logoColor=white)](https://t.me/ApexDrama)

## Contributing

All kinds of contributions are welcome: bug fixes, features, docs, tests. Please open an
Issue first describing what you plan to do, to avoid duplicated effort.

For the development environment, local run commands, branch and commit conventions, PR
format and merge gates, see the [contribution guide](CONTRIBUTING.md); for build, signing,
packaging and versioning rules see [docs/build.md](docs/build.md). These details are kept
in one place to avoid drift between documents.

Quick start:

```bash
git clone https://github.com/Sxuan-Coder/open-apex-drama.git
cd open-apex-drama
flutter pub get
flutter run                              # debug run; pick a device if several
flutter run --dart-define=USE_MOCK=true  # launch with built-in mock data, no real API
```

`flutter analyze` (zero issues) and `flutter test` (all passing) must pass before opening
a PR; finer verification requirements and the PR description template are in
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

This project is open source under the [GNU AGPL-3.0](LICENSE): free to use, modify and
redistribute; closed-source wrappers or network services based on it must also open
source their changes. Among third-party dependencies, `openhongguo` is Apache-2.0 with
its own notice taking effect independently.

## Disclaimer

This project is for learning and research only. Commercial use and large-scale scraping
are prohibited. The API and content belong to the original platform; use at your own
risk — if rights holders are affected, contact us for removal.

**Details:**

1. **Unofficial project**: this is a third-party client with no affiliation to the
   "fruit" platform or its affiliates, and is not authorized, endorsed or sponsored by
   them; platform names appear only to describe the data source.
2. **Learning & research only**: for technical study and exchange only; commercial use is
   prohibited, as is large-scale scraping, crawling, or any behavior that burdens the
   platform.
3. **Content copyright**: dramas, covers, danmaku and other content played through this
   project belong to the original platform and their rights holders. This project does
   not store, cache or redistribute any drama content; it only calls platform APIs to
   play on the user's device.
4. **No availability guarantee**: platform APIs may change, throttle or ban at any time;
   this project makes no promise of continued availability and is not liable for
   resulting playback failures or data errors.
5. **Use at your own risk**: users bear all risks and consequences of using this project.
   Violating the platform's terms or local laws and regulations through use of this
   project is the user's sole responsibility, unrelated to this project and its
   developers.
6. **Takedown**: if this project infringes any party's legitimate rights, contact us via
   GitHub Issue; we will handle it promptly after verification (removing content or
   stopping maintenance).

## Acknowledgements

- [openhongguo](https://github.com/beilunyang/openhongguo) — unofficial SDK for the
  "fruit" platform's short dramas (Apache-2.0); referenced as a git dependency pointing at
  the self-maintained fork [Sxuan-Coder/openhongguo](https://github.com/Sxuan-Coder/openhongguo)
  (with prebuilt native libraries and the Windows bridge)
- [media_kit](https://github.com/media-kit/media-kit) — mpv-based player
- [libheif](https://github.com/strukturag/libheif) / [libde265](https://github.com/strukturag/libde265)
  — HEIC cover decoding (LGPL-3.0; a decode-only build ships with Windows, see
  `tool/build_heic_dlls.md`)
- [Flutter](https://flutter.dev) / [Riverpod](https://riverpod.dev)
- [linux.do](https://linux.do/) — developer community

### Contributors

<!-- contributors:start -->
<a href="https://github.com/Sxuan-Coder"><img src="https://github.com/Sxuan-Coder.png?size=64" width="48" height="48" alt="Sxuan-Coder" title="Sxuan-Coder"></a>
<a href="https://github.com/Baiqibushitouxiang"><img src="https://github.com/Baiqibushitouxiang.png?size=64" width="48" height="48" alt="Baiqibushitouxiang" title="Baiqibushitouxiang"></a>
<a href="https://github.com/jsjllymxbl"><img src="https://github.com/jsjllymxbl.png?size=64" width="48" height="48" alt="jsjllymxbl" title="jsjllymxbl"></a>
<a href="https://github.com/ELDment"><img src="https://github.com/ELDment.png?size=64" width="48" height="48" alt="ELDment" title="ELDment"></a>
<a href="https://github.com/Fs2qFtoS"><img src="https://github.com/Fs2qFtoS.png?size=64" width="48" height="48" alt="Fs2qFtoS" title="Fs2qFtoS"></a>
<a href="https://github.com/tinkerbellqwq"><img src="https://github.com/tinkerbellqwq.png?size=64" width="48" height="48" alt="tinkerbellqwq" title="tinkerbellqwq"></a>
<a href="https://github.com/cqc0101"><img src="https://github.com/cqc0101.png?size=64" width="48" height="48" alt="cqc0101" title="cqc0101"></a>
<!-- contributors:end -->

---

If this project helps you, please give it a Star ⭐

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=Sxuan-Coder/open-apex-drama&type=Date)](https://star-history.com/#Sxuan-Coder/open-apex-drama&Date)
