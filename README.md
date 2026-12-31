<p align="center">
  <img src="docs/swiftube/logo.png" alt="SwifTube" width="112">
</p>

<h1 align="center">SwifTube</h1>

<p align="center">
  <strong>A native macOS YouTube client, written in Swift 6.</strong><br>
  AVFoundation playback, a Liquid Glass interface, browser-style tabs and a floating mini player — no Electron.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2015%2B-000000" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-6-F05138" alt="Swift 6">
  <img src="https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-0A84FF" alt="SwiftUI and AppKit">
  <img src="https://img.shields.io/badge/player-AVFoundation-34C759" alt="AVFoundation">
  <img src="https://img.shields.io/badge/Safari%20extension-included-006CFF" alt="Safari Web Extension included">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License">
</p>

SwifTube is a native macOS YouTube client built with SwiftUI, AppKit and AVFoundation. Video plays through `AVPlayer` with HLS adaptive streaming and native HDR, images are decoded and cached in-process, and the local library lives in SQLite. YouTube's web endpoints are called directly from Swift, using the same client strategy as the original Stream Tube app.

SwifTube works fully local-first and anonymously. Signing in with a Google account is optional and adds the personal Home feed, subscriptions, likes, playlists, watch-history sync and a signed-in playback fallback for videos anonymous clients refuse. A web view is only used for optional browser sign-in.

The project started as a native macOS rewrite of [Stream Tube](https://github.com/Avaneesh-Inamdar/Stream-Tube-Desktop). The macOS client lives in [`SwifTube/`](SwifTube), its tests in [`SwifTubeTests/`](SwifTubeTests), and the Safari Web Extension in [`SwifTubeSafariExtension/`](SwifTubeSafariExtension).

---

## Screenshots

| Home | Watch |
| --- | --- |
| ![Home feed](docs/swiftube/home.png) | ![Watch page](docs/swiftube/watch.png) |
| **Search** | **Shorts** |
| ![Search results](docs/swiftube/search.png) | ![Shorts player](docs/swiftube/shorts.png) |
| **Channel** | **Settings** |
| ![Channel page](docs/swiftube/channel.png) | ![SponsorBlock settings](docs/swiftube/settings.png) |

### Theater modes

| Theater mode — windowed | Theater mode — full screen |
| --- | --- |
| ![Windowed theater mode](docs/swiftube/theater-windowed.png) | ![Full-screen theater mode](docs/swiftube/theater-fullscreen.png) |
| **Dynamic Theater Mode — windowed** | **Dynamic Theater Mode — full screen** |
| ![Windowed Dynamic Theater Mode](docs/swiftube/dynamic-theater-windowed.png) | ![Dynamic Theater Mode in full-screen theater](docs/swiftube/dynamic-theater-fullscreen.png) |

Theater screenshots use an anonymous sample gradient clip and generic demo metadata.

---

## What it does

### Browse
- **Home & Explore**: Personalized Home feed when signed in, local subscription feed when signed out with subscriptions, or an *All* mix plus dedicated Explore pages (Music, Gaming, News, Sports, Live, Fashion & Beauty, Learning). Pull down or press `⌘R` to refresh.
- **Search**: Live suggestions, recent searches, direct YouTube URL/link resolution, kind chips (All, Videos, Channels, Playlists, Movies), and filters (sort, date, duration, HD, subtitles, Creative Commons, live, 4K, HDR). Also accessible from the macOS menu-bar **Search** menu.
- **Channels & Playlists**: Full channel headers and tabs with sorting (Latest, Popular, Oldest); playlist pages with Play All, Copy Link, and infinite scrolling.
- **Shorts**: 9:16 vertical player with looping, scrubbing, ±10 s skip, PiP, channel info, Save/Share/Download, and seen-Short deduplication on refresh (navigate with arrow keys, buttons, or drag/trackpad swipe in side-by-side layout).
- **Tabs & navigation**: Per-tab back/forward history, titles, and scroll positions with a hover-revealed tab strip (`⌘T`, `⌘W`, `⌃Tab` / `⇧⌃Tab`, `⌘1`–`⌘9`, `⌘`-click or middle-click to open in a new tab, horizontal trackpad swipe for back/forward).

### Watch
- **Native HDR playback**: Uses `AVPlayer` with HLS manifests (`visionOS` → `iOS` → signed-in TV/`yt-dlp` fallback → Android muxed stream). Keeps HDR10/HLG (VP9.2, HEVC Main10, hardware-decoded AV1) alongside SDR with EDR rendering on HDR displays and automatic SDR tone mapping.
- **Quality & controls**: Separate SDR/HDR quality menu (up to 4K) plus Auto (`Auto · HDR` when active), play/pause, ±10 s, speed (0.25×–2.5×), volume, captions (selectable + auto-generated), chapters, Up Next with Autoplay, playlist queue panel, Most Replayed heatmap, and hover/drag scrub-bar preview stills from YouTube storyboards with time and chapter labels. Liquid Glass controls on macOS 26+ (translucent fallback on older systems).
- **Theater & Dynamic Theater Mode**: Toggle wide theater with `T` or pinch gesture; the mode is remembered across launches. The eye button toggles **Theater dimming** and **Dynamic Theater Mode** together (right-click for strength sliders and toggles). Windowed **Dynamic Theater Mode** shrinks the window to the video when the pointer leaves the page; the shrunk window stays collapsed there — pointer position no longer expands it — and restores cleanly on disable, full screen, mini player, close, or quit. While shrunk, **Aspect Ratio Lock** (on by default) makes resizing QuickTime-style: the window scales while keeping the shrunk window's shape, and the new width is remembered for the next expand.
- **Floating mini player**: Leaving a Watch page (or pressing `I` / scrolling up past the top) morphs the same persistent `AVPlayerLayer` into a bottom-right mini dock without interrupting playback. A video at its end closes instead — engaging the mini player on a finished video stops it and leaves the Watch page. Expanding returns to the video's original tab (preserving other tabs and theater mode). Respects Reduce Motion.
- **Comments**: Top/Newest sorting, infinite pagination, pinned/creator/hearted badges, attachments, and expandable reply threads.
- **Community & system integration**: **SponsorBlock** (per-category Auto skip/Ask/Mark/Off, Undo, seek-bar markers), **DeArrow** (lazy cached titles/thumbnails with optional original-title display), **Return YouTube Dislike** counts, **PiP** with optional auto-PiP (Space switch / focus loss), Now Playing & media keys, and display-sleep prevention during playback.

### Account (optional)
- **Sign in with Google**: Choose between in-app browser login or TV device activation (`youtube.com/activate`). Credentials are stored in the macOS Keychain with multi-account switching.
- **Sync & fallback**: Personal Home and subscriptions feeds, account playlists (including *Watch later* and *Liked videos*), Subscribe/Like/Dislike actions, recent searches, bidirectional watch-history sync/reporting (TV bearer and browser cookie sessions), and signed-in playback fallback for age-restricted or bot-checked videos.

### Library, downloads & macOS integration
- **Local library**: SQLite-backed RSS subscriptions (no account needed), grouped watch history with progress bars and resume, Favorites, Watch Later, custom playlists, and search history.
- **Content filters**: Hide Shorts, live streams, upcoming premieres, members-only, watched videos, view counts, or comments, and block keywords across titles and channel names.
- **Downloads** (`yt-dlp`): Live progress, cancel, deduplicated queue (up to 2 concurrent), Reveal in Finder, open, move to Trash, and persistent Completed history. Add `ffmpeg` for merged high-resolution and **Best (HDR)** downloads.
- **Settings**: Theme/AMOLED/accent colors, branding & dock icon, start page, locale, icons-only sidebar, playback/HDR/theater defaults, tabs, privacy, captions, SponsorBlock/DeArrow, filters, downloads, and shortcut reference.
- **Auto-updates (Sparkle)**: Checks the signed GitHub Releases appcast daily (toggle in **Settings → About**), or on demand from the app menu's **Check for Updates…**. Sparkle verifies the update's EdDSA signature, downloads the DMG, replaces the app in place, and relaunches.
- **Safari extension & native chrome**: Minimal title-bar layout, icons-only expandable sidebar with hover labels, single-instance enforcement, `swiftube://` URL scheme, and an embedded Safari Web Extension that intercepts YouTube links (`youtube.com`, `www.youtube.com`, `m.youtube.com`, `youtu.be`, including SPA navigations) and opens them as new tabs.

### Optional: install yt-dlp (and ffmpeg)

SwifTube never bundles or silently installs external tools. Install them via Homebrew (or from **Settings → Downloads** / the **Downloads** page):

```bash
brew install yt-dlp ffmpeg
```

SwifTube searches your custom path, app bundle resources, `~/Library/Application Support/SwifTube/bin/`, `/opt/homebrew/bin`, `/usr/local/bin`, `/opt/local/bin`, `/run/current-system/sw/bin`, `~/.local/bin`, and `/usr/bin` for `yt-dlp` (and next to `yt-dlp`, `/opt/homebrew/bin`, `/usr/local/bin`, `/opt/local/bin` for `ffmpeg`).

---

## Build & run

Requirements:

- macOS 15 or newer
- Xcode 26 or newer (developed with Xcode 27.3 / Swift 6.4.4 in Swift 6 language mode)
- One third-party Swift package: [Sparkle](https://sparkle-project.org) 2.11.1 (SwiftPM), used for auto-updates

The generated `SwifTube.xcodeproj` is included in the repository, so you can open it directly:

```bash
open SwifTube.xcodeproj
```

Or build and test from the command line:

```bash
xcodebuild -project SwifTube.xcodeproj -scheme SwifTube \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath build build

xcodebuild -project SwifTube.xcodeproj -scheme SwifTube \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath build test

open build/Build/Products/Debug/SwifTube.app
```

`project.yml` describes the project. If you add or remove source files, regenerate the Xcode project with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
xcodegen generate
```

Both Release and default Debug builds are ad-hoc signed with no hardcoded development team. To keep login-keychain ACL trust across local Debug rebuilds (after clicking **Always Allow** once), create a gitignored `Local.xcconfig` at the repository root with your own signing settings — `Configs/Debug.xcconfig` includes it optionally when present:

```text
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = YOUR_TEAM_ID
```

Because each Release signature changes, macOS may ask for Keychain access to stored account credentials after installing a new release.

### Auto-updates and the appcast

SwifTube uses Sparkle 2 with an EdDSA-signed appcast at `https://raw.githubusercontent.com/Tethgar/SwifTube/main/appcast.xml`. `project.yml` carries the public key (`SUPublicEDKey`); the matching private key lives only in the login Keychain (`ed25519` account) and must be backed up — losing it means future releases cannot sign updates. Never commit or export the private key into the repository.

After bumping versions in `project.yml`, building the Release app, and packaging `SwifTube-X.Y.Z.dmg` (with the app inside carrying the same `SUPublicEDKey`), upload the DMG to the GitHub release and regenerate the feed:

```bash
scripts/update-appcast.sh path/to/SwifTube-X.Y.Z.dmg vX.Y.Z [release-notes.html]
```

The script signs the archive, writes `appcast.xml` at the repository root (a single latest-release item pointing at the GitHub release asset), and refuses to emit an unsigned feed. Commit `appcast.xml` together with the release. Sparkle requires the app bundle's public key to match the Keychain key during appcast generation; `ALLOW_UNSIGNED=1` exists only for bootstrapping a feed from older pre-Sparkle builds.

The app currently ships with App Sandbox disabled (`com.apple.security.app-sandbox` is `false`). The Downloads and user-selected file entitlements and security-scoped bookmarks for custom download folders are in place for a future sandboxed build; single-instance enforcement activates an existing copy instead of terminating it.

For the embedded Safari extension, run the built app once, then allow ad-hoc builds in Safari under **Settings → Developer → Allow unsigned extensions** (re-enable it after each Safari quit, or sign with a development team). Enable **SwifTube** in Safari → Settings → Extensions and allow access on the websites you browse.

---

## Keyboard shortcuts (watch page, Shorts and fullscreen)

| Keys | Action |
| --- | --- |
| `Space` / `K` | Play or pause |
| `←` / `→` | Seek 5 seconds |
| `J` / `L` | Seek 10 seconds |
| `↑` / `↓` | Volume up/down |
| `,` / `.` | Step 1 second backward/forward |
| `0`–`9` | Jump to 0%–90% of the video |
| `-` / `+` or `=` | Decrease/increase speed in 0.25× steps |
| `M` | Mute |
| `C` | Toggle captions |
| `P` | Picture in Picture (when ready and supported) |
| `I` | Minimize to the mini player |
| `T` | Theater mode (Watch page only) |
| `F` | Fullscreen video overlay |
| `Fn+F` | Toggle native app-window full screen (does not toggle the video overlay) |
| `Esc` | Exit fullscreen |
| `↑` / `↓` on Shorts | Previous/next Short (instead of volume) |

Menu shortcuts: `⌘T` new tab, `⌘W` close tab/window, `⌃Tab` / `⇧⌃Tab` next/previous tab, `⌘1`–`⌘9` show tab, `⌘F` focus search, `⌘[` / `⌘]` back/forward, `⌘,` Settings, `⌘R` reload, `⇧⌘H` Home, `⇧⌘S` Subscriptions, `⌥⌘S` toggle sidebar. The Navigate menu also has History, Playlists and Downloads, the View menu toggles Sidebar Icons Only, and a native Search menu in the menu bar offers recent searches and live suggestions.

---

## Architecture

| Path | Purpose |
| --- | --- |
| `SwifTube/App/` | App entry point, single-instance guard and window routing, browser tabs and navigation stack, settings, theme, menu commands, menu-bar search and Sparkle auto-update state |
| `SwifTube/Models/` | Codable feed/library models, search-filter protobuf encoding, time helpers |
| `SwifTube/Services/InnerTubeClient.swift` | Async anonymous Innertube client (search, browse, next, comments, Shorts, resolve URL, suggestions) |
| `SwifTube/Services/InnerTubeParser.swift` | Schema-free parsing of YouTube renderers, lockups, TV tiles, channels, playlists, comments and chapters |
| `SwifTube/Services/AccountManager.swift` | Google TV device sign-in and in-app browser sign-in, local credential storage and refresh, multi-account switching, TV/web Innertube account calls, playback auth, feeds/playlists/subscriptions/likes/history sync |
| `SwifTube/Services/AccountParsing.swift` | Pure account parsing/planning: device codes, tokens, profile, subscriptions plan, playlists, history page, stats ping URLs |
| `SwifTube/Services/WatchHistoryReporter.swift` | Playback and watchtime pings to the signed-in account's YouTube watch history (TV bearer and browser cookie sessions) |
| `SwifTube/Services/JSONValue.swift` | Lightweight dynamic JSON tree and parser helpers |
| `SwifTube/Services/StreamResolver.swift` | visionOS → iOS → signed-in TV/`yt-dlp` fallback → Android player requests, HLS master parsing, caption/metadata extraction, auth/locale/HDR-keyed stream cache |
| `SwifTube/Services/Services.swift` | SponsorBlock, DeArrow, Return YouTube Dislike, channel RSS, bounded concurrent helpers |
| `SwifTube/Services/ContentFilter.swift` | Shared title/channel/content filter matching |
| `SwifTube/Services/LibraryStore.swift` | Observable SQLite-backed subscriptions, history, playlists, search history, seen Shorts and download records |
| `SwifTube/Services/DownloadManager.swift` | yt-dlp discovery/installation, process management, progress parsing, ffmpeg-aware format selection |
| `SwifTube/Services/CaptionParser.swift` | WebVTT to overlay cues |
| `SwifTube/Player/PlayerController.swift` | `AVPlayer` lifecycle, resume, SponsorBlock, captions, Now Playing, PiP, history and watch-history reporting |
| `SwifTube/Player/PlayerSurface.swift` | Player chrome, custom scrub bar with preview stills, control bar, mini-player chrome, skip banner |
| `SwifTube/Player/ScrubPreviewExtractor.swift` | YouTube storyboard sprite-sheet fetching, tile cropping, and frame caching for scrub-bar previews |
| `SwifTube/Player/PlayerSurfacePortal.swift` | Single persistent `AVPlayerLayer` owner and inline, Shorts and stage portal host views |
| `SwifTube/Player/PlayerPresentationCoordinator.swift` | Measured mini-player transition phases, interactive progress, spring driver and restore-anchor handshake |
| `SwifTube/Player/PlayerTransitionModel.swift` | Pure surface geometry, corner interpolation, spring solver, gesture trackers and release projection |
| `SwifTube/Player/PlayerStageOverlay.swift` | Root stage overlay hosting the shared surface, shadow, mini chrome and fullscreen chrome |
| `SwifTube/Views/Components/InputMonitors.swift` | Scroll, swipe, pull-to-refresh, right-click and Dynamic Theater window monitors plus continuous mini-player gesture monitors |
| `SwifTube/Views/` | SwiftUI screens: Home, Search, Watch, Comments, Channel, Playlist, Library, Shorts, Downloads, Settings, Account/sign-in, top bar, tabs and sidebar |
| `SwifTubeTests/` | Swift Testing unit tests for parsers, filter encoding, HLS parsing, captions, caching, filters, tabs, gestures, transition geometry/springs and SQLite persistence |
| `SwifTubeSafariExtension/` | Safari Web Extension: content/background scripts that forward YouTube links, plus the native message handler that opens `swiftube://open` links |

### How playback works

1. `InnerTubeClient` calls YouTube's `youtubei/v1/next` endpoint to load title, channel, description, chapters, related videos, comments tokens and playlist context.
2. `StreamResolver` calls `youtubei/v1/player` as the visionOS client (`clientName: VISIONOS`), which returns an HLS master manifest that needs neither a PO token nor JavaScript signature solving. The master playlist is parsed for SDR/HDR quality entries, platform codec support, frame rates and stream markers. If visionOS fails, iOS is tried, then for signed-in accounts the authorized TVHTML5 client (TV sign-ins) or yt-dlp with a temporary browser-cookie file (browser sign-ins, when yt-dlp is installed), then Android's progressive muxed format. This is what lets signed-in accounts play age-restricted and bot-checked videos that anonymous clients refuse.
3. `PlayerController` serves a small in-memory master playlist over a custom `AVAssetResourceLoader` scheme: it keeps the selected dynamic-range pool (HDR-only or SDR-only) with the original audio renditions, limits the adaptive ladder for the requested quality, and removes `CODECS="vp09…"` from VP9 master entries that AVFoundation's master parser rejects while its media pipeline can still decode the media playlist. Auto chooses the HDR pool when HDR is enabled, the display is HDR-capable and the codec is decodable; otherwise it uses SDR. Explicit quality choices rebuild the item at the same playhead position. `AVPlayerLayer` opts into full EDR (`preferredDynamicRange = .high` on macOS 26+, legacy EDR opt-in before that) and handles SDR tone mapping automatically; speed, captions, SponsorBlock and resume are layered on top. Signed-in fallback streams can be HLS manifests or single muxed MP4 formats, and temporary browser-cookie files are removed as soon as yt-dlp returns.
4. `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` expose the current item and media keys. `AVPictureInPictureController` is created for the active `AVPlayerLayer`.

### Local data

| Data | Location |
| --- | --- |
| SQLite database | `~/Library/Application Support/SwifTube/swiftube.sqlite3` |
| Settings | `UserDefaults` (`com.tethgar.swiftube`, key `swiftube.settings.v1`), encoded as one JSON blob |
| Signed-in Google accounts (TV grants and browser sessions) | macOS Keychain generic password (service `com.tethgar.swiftube.credentials`, account `account`); legacy `account.json` is migrated and deleted on first launch |
| Single-instance lock | `~/Library/Application Support/SwifTube/instance.lock` |
| Update state | Sparkle's check preferences and timestamps in the app's `UserDefaults` (`com.tethgar.swiftube`); `autoCheckForUpdates` is in the settings JSON; the EdDSA update-signing private key lives in the login Keychain |
| Download folder | `~/Downloads/SwifTube` (configurable; custom folders are stored as security-scoped bookmarks) |
| HTTP/image cache | System `URLCache` (anonymous requests) plus an in-memory `NSCache` (up to 96 MB / 512 images); auth sessions use ephemeral cookie/cache-isolated `URLSession`s |

Without an account nothing in the library is uploaded anywhere; the only outbound requests are to YouTube/Google (including sign-in and suggestion fallback), SponsorBlock/DeArrow, Return YouTube Dislike, GitHub (`raw.githubusercontent.com` for the appcast and `github.com` release assets when Sparkle checks for or downloads an update), and yt-dlp when downloading or playing a signed-in browser-account fallback. Sparkle's optional system profiling is not enabled. When signed in, the account's YouTube data (Home feed, subscriptions, playlists, likes, search history, watch history import and playback/watchtime reporting for both TV and browser sign-ins) is exchanged with YouTube only.

### URL scheme

SwifTube registers `swiftube://`:

```
swiftube://watch?v=VIDEO_ID
swiftube://channel/CHANNEL_ID
swiftube://playlist?list=PLAYLIST_ID
swiftube://search?q=QUERY
swiftube://account
swiftube://shorts
swiftube://subscriptions
swiftube://history
swiftube://playlists
swiftube://downloads
swiftube://open?url=ENCODED_YOUTUBE_URL
swiftube://settings?section=general|appearance|player|sponsorblock|filters|downloads|about
```

---

## Scope and honest limitations

SwifTube is a complete native viewing client, and it works fully **local-first and anonymous** without any account. Signing in with a Google account is optional. The following upstream Stream Tube features are **not** ported yet, or are intentionally limited:

- Comment posting, comment likes, live chat and posting to the community tab
- Hover-to-play thumbnail previews
- Archived annotations and end-screen overlays
- Cast over LAN
- Music mode / Now Playing view for audio mixes
- Simultaneous playback from multiple tabs in one window (tabs share a single player and mini player)
- Import/export (NewPipe, FreeTube, OPML, YouTube CSV/Takeout)
- Tray/minimize-to-tray behavior (macOS menu bar extras are a future enhancement)

Downloads require an external yt-dlp binary and are therefore optional; high-resolution merged downloads also need ffmpeg. Browser-session signed-in playback fallback also uses yt-dlp when it is installed; TV sign-ins use the authorized TV client instead. YouTube's internal web endpoints and stream manifests change from time to time, so parser and client versions may need refreshing when YouTube changes them.

The optional YouTube branding and dock icon are programmatic look-alikes drawn inside the app — no Google assets are bundled, the installed app remains SwifTube, and this is for personal use only. SwifTube is not affiliated with YouTube or Google.

The original upstream Stream Tube project (Windows, Linux and Android) is available at [Avaneesh-Inamdar/Stream-Tube-Desktop](https://github.com/Avaneesh-Inamdar/Stream-Tube-Desktop); this repository contains the Swift SwifTube client.

---

## Credits & license

- **Stream Tube** by Avaneesh Inamdar and contributors — the original native Rust/GPUI desktop client and Android app, whose API strategy, parser behavior, SponsorBlock/DeArrow integration and local-first design directly informed this Swift rewrite.
- **SponsorBlock**, **DeArrow**, and **Return YouTube Dislike** — community services used through their public APIs.
- **yt-dlp** — optional external downloader.

SwifTube is open source under the [MIT License](LICENSE), the same license as Stream Tube. This project is not affiliated with YouTube or Google.
