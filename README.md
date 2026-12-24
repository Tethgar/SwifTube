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

- **Home** with an *All* mix of Music, Gaming, News and Sports, Explore category chips and dedicated Explore pages for Music, Gaming, News, Sports, Live, Fashion & Beauty and Learning. Pull down to refresh or press `⌘R` to load fresh recommendations. The refresh pill sits beneath the category chips, stays above feed thumbnails, keeps a stable width across *Pull*, *Release* and *Refreshing* states, and animates with a springy scale/slide transition. Signed in, *Home* is your own YouTube Home feed; signed out with local subscriptions, *All* becomes your subscription feed instead.
- **Search** with live suggestions from YouTube's suggest endpoint, recent searches, pasting/opening YouTube URLs (videos, Shorts, channels, playlists — including `watch?v=…&list=…` links with their playlist context), kind chips (All, Videos, Channels, Playlists, Movies) and a full filter popover (sort, upload date, duration, HD, subtitles, Creative Commons, live, 4K, HDR). A native **Search** menu in the macOS menu bar also offers recent searches and live suggestions.
- **Channels** with banner, avatar, handle, subscriber/video counts, expandable description, every tab YouTube returns (Home, Videos, Shorts, Live, Shows, Courses, Podcasts, Releases, Playlists, Community…), sort chips (Latest, Popular, Oldest) and local Subscribe.
- **Playlists** with header, description, playlist index, Play All, Copy Link, infinite continuation loading and per-video actions.
- **Shorts** in a 9:16 vertical player with a real Shorts sequence from YouTube, looping on by default, a scrubber, ±10 s skip, Picture in Picture, loop toggle, mute/fullscreen controls, channel panel, title, views, description, Save/Share/Download and “Watch in regular player”. Refreshing skips Shorts you've already seen. Use the arrow keys, the on-card buttons or drag/trackpad swipe to move between Shorts (drag and swipe apply in the side-by-side layout; the arrow keys and buttons always work).
- **Browser-style tabs**: each tab keeps its own navigation history, Forward stack, cached page title and scroll position, with a contextual tab strip beside the traffic lights (revealed by hovering the top band, and kept visible on Home when multiple tabs are open). Open, close, cycle and jump between tabs with `⌘T`, `⌘W`, `⌃Tab` / `⇧⌃Tab` and `⌘1`–`⌘9`, or `⌘`-click or middle-click a video to open it in a new tab — focused immediately or unfocused in the background (Settings → General → Tabs). Horizontal trackpad swipes navigate back/forward. A single shared player follows you across tabs, minimizing into the mini player when you leave a video.

### Watch

- **Native HDR playback** from YouTube's HLS manifests. SwifTube requests the visionOS client first, falls back to the iOS client, then when signed in tries its signed-in playback fallback (the authorized TVHTML5 client for TV sign-ins, or yt-dlp with the browser session's temporary cookie file for browser sign-ins when yt-dlp is installed), and finally falls back to the Android client's progressive muxed stream. Adaptive bitrate, live streams and separate audio renditions are handled by `AVPlayer`. HDR10/HLG renditions (VP9.2, HEVC Main10 and hardware-decoded AV1) are kept alongside SDR, rendered in extended dynamic range through `AVPlayerLayer` on HDR displays, and automatically tone-mapped to SDR on standard displays. Auto prefers HDR when an HDR display is connected and the Mac can decode the codec; the **HDR playback** toggle in Settings → Player can disable that preference, and HDR qualities remain selectable manually. The macOS 27+ VP9 decoder is used when available; older systems fall back to AVC/HEVC/AV1 renditions.
- **Quality menu** built from the HLS master playlist (up to 4K where offered), with separate SDR and HDR entries, an Auto mode (shown as `Auto · HDR` when HDR is active) and a preferred default quality in Settings.
- **Player controls & scrubber**: play/pause, ±10 s, a Liquid Glass control capsule and matching scrub rail with buffered range, chapters, colored SponsorBlock capsule segments and YouTube's **Most replayed** heat graph on hover/drag (toggle in Settings → Player). Volume, speed (0.25×–2.5×), captions, Picture in Picture, mini player, theater mode, fullscreen, loop and more live in the bar and its overflow menu (which also offers Copy Link at Current Time, Save to Playlist, Download and Open on YouTube). On the watch player, pinch out to enter theater mode and pinch in while in theater to leave it; switching sizes uses the same measured sliding/zooming surface morph and spring as the mini player, while the video details, comments and Up Next columns slide down into their theater positions and back. **Theater dimming** and **Dynamic Theater Mode** are toggled together by the eye button in the Watch action row (if the active mode's darkness preset is already 0%, enabling performs no dimming change); right-click that button for a popover with the active mode's strength slider and the **Dynamic Theater Mode** toggle. Settings → Player exposes separate **Windowed theater darkness** and **Full-screen theater darkness** sliders (both start at 0% black; raising either strength above zero enables dimming). In theater mode, the non-video page fades to black over 1.6 seconds whenever the pointer isn't over the page (including while the pointer is in the video or outside the window), and reveals over 0.22 seconds as soon as the pointer moves back over the page.

**Dynamic Theater Mode** is a windowed-only option. While enabled and the inline Watch player is settled, moving the pointer off the details/page area (or over the video) waits 2 seconds and then shrinks the window's bottom edge to the bottom of the video viewport—cropping the last pixel at the border to prevent an alignment seam—while keeping the top edge and width unchanged. Placing the pointer near that bottom boundary smoothly expands the window again (immediately while focused, after a 1-second dwell while unfocused); the expansion zone is ignored when another app window covers it. The pre-shrunken window size, position, minimum size and saved frame are restored on disable, quit, close, native full-screen entry and round-trip, mini-player engagement, and route teardown, so the collapsed video viewport never becomes the persisted window size.

On macOS 26+ the player chrome and scrubber use Liquid Glass; older systems get a translucent fallback.
- **Mini player**: leaving a playing or paused Watch page shrinks the video into a floating mini player in the bottom-right corner while you browse other tabs and pages. A single persistent player surface morphs its actual frame, corner shape, shadow and chrome between the Watch player and the mini dock instead of swapping layers, so playback, HDR and audio continue through the transition. Minimize with the player button, `I`, or scrolling up past the top of the Watch page. If you just reached the top within the last half second, a first pull arms the action and bounces back with a hint and a second pull confirms, so page momentum can't accidentally dock the player; from an idle top a single upward scroll minimizes immediately. Scroll gestures drive the shrink continuously and commit or spring back using distance and release velocity; compact mouse wheels accumulate steps and idle to release. In the mini player, click the video to play/pause, use the hover controls to expand or close, or restore the full Watch page by clicking expand or scrolling down. Restore previews a small lift while tracking, then waits for the destination Watch page to report its measured player anchor and springs into it, preserving gesture velocity. Expanding returns you to the video in its original tab (or a new tab if that tab was closed), leaving the tab you are currently browsing untouched, and browser Forward history is preserved through skipped Watch/Shorts routes while minimized. The restored page starts at the player, sidebar layout is stabilized before flight, and theater mode is restored when returning from the mini player if it was on before minimizing. When the mini player engages, a shrunken Dynamic Theater window immediately restores its pre-shrink frame before navigation settles. When macOS Reduce Motion is enabled, programmatic minimize/restore and close collapse to immediate state changes while gesture tracking stays direct.
- **Captions** in a clean overlay with selectable tracks (including auto-generated tracks) and a preferred language setting.
- **Chapters** from YouTube's player markers or timestamped description lines, with thumbnails and the active chapter highlighted.
- **Up Next** with infinite related continuations and an Autoplay switch that continues through playlists or recommendations.
- **Playlist queue panel** when a video is opened from a YouTube playlist.
- **Comments** with Top/Newest sorting, infinite pages, pinned/creator/hearted markers, attachments and expandable reply threads with “Load more replies” (and “Read more” for long comments).
- **Resume and history**: when **Save watch history** is enabled, progress is saved locally every ten seconds while playing, and on pause or when leaving the player; videos resume where you left off (configurable).
- **SponsorBlock**: per-category actions (Auto skip, Ask, Mark on seek bar, Off), minimum duration, custom server, skip/ask banner with Undo, colored seek-bar markers and anonymous viewed reporting for skipped segments when skip notifications are enabled.
- **DeArrow**: community titles and representative thumbnails from [dearrow.ajay.app](https://dearrow.ajay.app) replace clickbait across Home, Search, Up Next, channel tabs, playlists, history and the watch page. Answers are fetched lazily per card, cached for the session, and update the UI as they arrive; DeArrow frames fall back to YouTube's thumbnail when there is no image. On the watch page the creator's original title stays visible beneath a replaced title, and *Copy Title* copies the DeArrow title. Options in Settings → SponsorBlock & DeArrow: DeArrow titles, DeArrow thumbnails, show original title, cached-video count, Clear cache and a link to dearrow.ajay.app.
- **Return YouTube Dislike**: like and dislike counts in the metadata row.
- **Picture in Picture, Now Playing and media keys** via `AVPictureInPictureController`, `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`. Optional **auto-PiP** floats playback into a PiP window when you switch desktop Spaces or leave the app, and docks it back into the window when you return to its desktop (even if SwifTube isn't the focused app) or refocus the app (Settings → Player: Off / Space switch / Focus loss / Both). While a video is playing (including in PiP), SwifTube prevents macOS from putting the display to sleep.
- **Keyboard shortcuts** for playback, seeking, volume, speed, jumps, captions, theater, fullscreen, PiP and the mini player.

### YouTube account (optional)

- **Sign in with Google** from Settings → General → Account (also offered from the Subscriptions empty state and `swiftube://account`). SwifTube offers two sign-in options: sign in on Google's page in an in-app browser window (SwifTube keeps the resulting YouTube session and cookies locally on this Mac, so it survives app restarts), or use YouTube's TV sign-in which opens `youtube.com/activate` in your default browser with the code already filled in. Your password is entered only on Google's page. Sign-ins are stored locally under Application Support (not in the macOS Keychain, so launching never prompts for Keychain access) and are removed when you sign out. Existing Keychain grants from older builds are not read or deleted; sign in once again after upgrading. Multiple accounts can stay signed in and are switched from Settings → General → Account.
- **Signed-in playback fallback**: age-restricted or bot-check videos that the anonymous Apple HLS clients refuse are retried with the active account's own session — the authorized TVHTML5 bearer client for TV sign-ins, or yt-dlp with a temporary cookie file for browser sign-ins when yt-dlp is installed — before falling back to Android.
- **Personal Home feed** (YouTube's own recommendations) and **account subscriptions feed** when signed in, with continuation loading.
- **Subscriptions sync**: your YouTube subscriptions are copied into the local list on sign-in and refreshed with *Sync now*; channels followed locally stay put when switching accounts. **Subscribe / Unsubscribe** and **Like / Dislike** on the watch page (and Subscribe in Shorts and channels) act on your account.
- **YouTube playlists** on the Playlists page, including private ones such as *Watch later* and *Liked videos*, and saving to/removing from account playlists in the Save to Playlist sheet. While signed in, the sidebar's **Watch later** and **Favorites** shortcuts open your YouTube account's Watch later and Favorites playlists when available.
- **Watch-history sync**: your YouTube watch history is imported on sign-in and via History → *Sync from YouTube*. While **Save watch history** is enabled (Settings → General → Privacy), both sign-in types also report playback progress back to your account's YouTube watch history while you watch (TV activation-code grants use the TVHTML5 bearer pings; browser-window sessions use the WEB player and cookie-authenticated stats pings), so other devices and youtube.com see what you watched and resume where you left off.
- **Recent searches** made on other devices are merged into local search history on sign-in and *Sync now*.

### Library & personal data

- **Local subscriptions** built from each channel's YouTube RSS feed — no account needed. The subscription strip shows avatars; the Subscriptions page has a Refresh button and fetches channel feeds in parallel.
- **History** grouped into Today, Yesterday, This week and Earlier, with progress bars, resume position, remove-one and clear-all. Signed in, History can sync from your YouTube account and repairs older imported timestamps automatically.
- **Favorites**, **Watch Later** and custom local playlists (create, rename, delete, Play All or Shuffle). The Save to Playlist sheet is reachable from every video's ⋯ menu and the player's more menu, and can also add or remove videos in your YouTube playlists when signed in. Local Favorites and custom playlists remain available on the Playlists page under *On this Mac* when signed in; local Watch Later is used when signed out.
- **Search history**, stored in the same SQLite database.
- **Content filters**: hide Shorts, live streams, upcoming premieres, members-only videos, watched videos, view counts or comments, and block keywords across titles and channel names in feeds, search, channels, playlists, Up Next and the Shorts feed (History and the watch page's playlist queue are not filtered).
- **Downloads** through yt-dlp with live progress, cancel, Reveal in Finder, open, trash, Open Folder, Clear Finished, and a persistent Completed list with quality badges, channel, size, relative date and file path. Without ffmpeg, SwifTube asks yt-dlp for single-file muxed streams (usually up to 360p). When ffmpeg is installed, adaptive high-resolution video and audio are merged automatically; the **Best (HDR)** quality merges an HDR video stream (AV1/HEVC/VP9 HDR when offered) with AAC audio, falling back to SDR when no HDR stream is available.
- **Settings** for appearance (Dark/Light/System, seven accent colors, AMOLED true-black dark theme, Liquid Glass controls where available), branding (SwifTube or a YouTube look-alike on the About page and window title), dock icon (SwifTube or YouTube's app-icon style, drawn in-app), start page, interface language, content region, sidebar icons-only mode, playback defaults (quality, HDR, autoplay, resume, Most replayed graph, auto-PiP, speed, volume, windowed and full-screen theater darkness), tabs, privacy (watch/search history toggles and clearing), captions, SponsorBlock categories/server/minimum duration, DeArrow/RYD, content filters, yt-dlp path/installation, download folder/default quality, a keyboard-shortcut reference and Reset All Settings.
- **Safari extension**: the embedded *SwifTube* Safari Web Extension sends YouTube links opened from Safari straight to SwifTube as new tabs in the existing window instead of opening another window, leaving your other tabs open. Clicked links on other websites are intercepted and opened in the app, and direct navigations to YouTube video (including embeds), Shorts, live, playlist, channel, handle or legacy `/c/` `/user/` pages are redirected there too. SwifTube runs as a single instance: relaunching the same app brings the existing window forward, while launching a copy from a different location replaces the running copy. Enable the extension in Safari → Settings → Extensions and allow access on the websites you browse.
- **Native macOS chrome**: the app always uses its minimal title-bar layout — no full-size toolbar; the floating top row holds the browser tab strip and compact search, with page content extending underneath and traffic lights aligned to the tab row. The top band reveals the contextual tab strip and compact search on hover (the tab strip stays visible on Home when multiple tabs are open); in windowed mode traffic lights show beside the sidebar and hide when it collapses on Watch (or when the app opens directly into Shorts), revealing on top-band hover, and in native full screen they stay visible on Home with the sidebar and reveal on hover elsewhere. The full-height sidebar supports icons-only mode (expandable to labels) with sliding hover labels, soft scroll-edge fades, draggable windows, menu-bar commands (including the native Search menu with recent searches and live suggestions), URL scheme, and a clean dark/light design built with Liquid Glass on macOS 26+.

### Optional: install yt-dlp for downloads

SwifTube never bundles or silently installs external tools. From **Settings → Downloads** you can install yt-dlp with Homebrew or point SwifTube at an existing binary; the **Downloads** page also offers Homebrew installation and a link to Download Settings. yt-dlp is also used for the browser-session signed-in playback fallback when it is installed. For higher-resolution merged downloads, install ffmpeg too:

```bash
brew install yt-dlp ffmpeg
```

SwifTube checks for `yt-dlp` in the custom path, bundle resources, `~/Library/Application Support/SwifTube/bin/`, Homebrew's prefixes, `/usr/local/bin`, `/opt/local/bin`, Nix (`/run/current-system/sw/bin`), `~/.local/bin` and `/usr/bin`. It looks for `ffmpeg` next to the found `yt-dlp` and in `/opt/homebrew/bin`, `/usr/local/bin` and `/opt/local/bin`.

---

## Build & run

Requirements:

- macOS 15 or newer
- Xcode 26 or newer (developed with Xcode 27.3 / Swift 6.4 in Swift 6 language mode)
- No third-party Swift packages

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

The app is ad-hoc signed for local development. Set a development team in Xcode if you want to distribute a signed build.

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
| `-` / `+` | Decrease/increase speed in 0.25× steps |
| `M` | Mute |
| `C` | Toggle captions |
| `P` | Picture in Picture |
| `I` | Minimize to the mini player |
| `T` | Theater mode (wide Watch page) |
| `F` | Fullscreen video overlay |
| `Fn+F` | Toggle native app-window full screen (does not toggle the video overlay) |
| `Esc` | Exit fullscreen |
| `↑` / `↓` on Shorts | Previous/next Short (instead of volume) |

Menu shortcuts: `⌘T` new tab, `⌘W` close tab/window, `⌃Tab` / `⇧⌃Tab` next/previous tab, `⌘1`–`⌘9` show tab, `⌘F` focus search, `⌘[` / `⌘]` back/forward, `⌘,` Settings, `⌘R` reload, `⇧⌘H` Home, `⇧⌘S` Subscriptions, `⌥⌘S` toggle sidebar. The Navigate menu also has History, Playlists and Downloads, the View menu toggles Sidebar Icons Only, and a native Search menu in the menu bar offers recent searches and live suggestions.

---

## Architecture

| Path | Purpose |
| --- | --- |
| `SwifTube/App/` | App entry point, single-instance guard and window routing, browser tabs and navigation stack, settings, theme, menu commands and menu-bar search |
| `SwifTube/Models/` | Codable feed/library models, search-filter protobuf encoding, time helpers |
| `SwifTube/Services/InnerTubeClient.swift` | Async anonymous Innertube client (search, browse, next, comments, Shorts, resolve URL, suggestions) |
| `SwifTube/Services/InnerTubeParser.swift` | Schema-free parsing of YouTube renderers, lockups, TV tiles, channels, playlists, comments and chapters |
| `SwifTube/Services/AccountManager.swift` | Google TV device sign-in and in-app browser sign-in, local credential storage and refresh, multi-account switching, TV/web Innertube account calls, playback auth, feeds/playlists/subscriptions/likes/history sync |
| `SwifTube/Services/AccountParsing.swift` | Pure account parsing/planning: device codes, tokens, profile, subscriptions plan, playlists, history page, stats ping URLs |
| `SwifTube/Services/WatchHistoryReporter.swift` | Playback and watchtime pings to the signed-in account's YouTube watch history (TV bearer and browser cookie sessions) |
| `SwifTube/Services/JSONValue.swift` | Lightweight dynamic JSON tree and parser helpers |
| `SwifTube/Services/StreamResolver.swift` | visionOS → iOS → signed-in TV/yt-dlp fallback → Android player requests, HLS master parsing, caption/metadata extraction, stream cache |
| `SwifTube/Services/Services.swift` | SponsorBlock, DeArrow, Return YouTube Dislike, channel RSS, bounded concurrent helpers |
| `SwifTube/Services/ContentFilter.swift` | Shared title/channel/content filter matching |
| `SwifTube/Services/LibraryStore.swift` | Observable SQLite-backed subscriptions, history, playlists, search history, seen Shorts and download records |
| `SwifTube/Services/DownloadManager.swift` | yt-dlp discovery/installation, process management, progress parsing, ffmpeg-aware format selection |
| `SwifTube/Services/CaptionParser.swift` | WebVTT to overlay cues |
| `SwifTube/Player/PlayerController.swift` | `AVPlayer` lifecycle, resume, SponsorBlock, captions, Now Playing, PiP, history and watch-history reporting |
| `SwifTube/Player/PlayerSurface.swift` | Player chrome, custom scrub bar, control bar, mini-player chrome, skip banner |
| `SwifTube/Player/PlayerSurfacePortal.swift` | Single persistent `AVPlayerLayer` owner and inline, Shorts and stage portal host views |
| `SwifTube/Player/PlayerPresentationCoordinator.swift` | Measured mini-player transition phases, interactive progress, spring driver and restore-anchor handshake |
| `SwifTube/Player/PlayerTransitionModel.swift` | Pure surface geometry, corner interpolation, spring solver, gesture trackers and release projection |
| `SwifTube/Player/PlayerStageOverlay.swift` | Root stage overlay hosting the shared surface, shadow, mini chrome and fullscreen chrome |
| `SwifTube/Views/Components/InputMonitors.swift` | Scroll, swipe, pull-to-refresh, right-click and Dynamic Theater window monitors plus continuous mini-player gesture monitors |
| `SwifTube/Views/` | SwiftUI screens: Home, Search, Watch, Comments, Channel, Playlist, Library, Shorts, Downloads, Settings, Account/sign-in, top bar and menu-bar Search, tabs and sidebar |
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
| Settings | `UserDefaults` (`com.tethgar.swiftube`), encoded as one versioned JSON blob |
| Signed-in Google accounts (TV grants and browser sessions) | `~/Library/Application Support/SwifTube/account.json` (owner-only permissions; no Keychain access) |
| Single-instance lock | `~/Library/Application Support/SwifTube/instance.lock` |
| Download folder | `~/Downloads/SwifTube` (configurable) |
| HTTP/image cache | System `URLCache` plus an in-memory image dictionary |

Without an account nothing in the library is uploaded anywhere; the only outbound requests are to YouTube/Google (including sign-in and suggestion fallback), SponsorBlock/DeArrow, Return YouTube Dislike, and yt-dlp when downloading or playing a signed-in browser-account fallback. When signed in, the account's YouTube data (Home feed, subscriptions, playlists, likes, search history, watch history import and playback/watchtime reporting for both TV and browser sign-ins) is exchanged with YouTube only.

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
- In-app updater and tray/minimize-to-tray behavior (macOS menu bar extras are a future enhancement)

Downloads require an external yt-dlp binary and are therefore optional; high-resolution merged downloads also need ffmpeg. Browser-session signed-in playback fallback also uses yt-dlp when it is installed; TV sign-ins use the authorized TV client instead. YouTube's internal web endpoints and stream manifests change from time to time, so parser and client versions may need refreshing when YouTube changes them.

The optional YouTube branding and dock icon are programmatic look-alikes drawn inside the app — no Google assets are bundled, the installed app remains SwifTube, and this is for personal use only. SwifTube is not affiliated with YouTube or Google.

The original upstream Stream Tube project (Windows, Linux and Android) is available at [Avaneesh-Inamdar/Stream-Tube-Desktop](https://github.com/Avaneesh-Inamdar/Stream-Tube-Desktop); this repository contains the Swift SwifTube client.

---

## Credits & license

- **Stream Tube** by Avaneesh Inamdar and contributors — the original native Rust/GPUI desktop client and Android app, whose API strategy, parser behavior, SponsorBlock/DeArrow integration and local-first design directly informed this Swift rewrite.
- **SponsorBlock**, **DeArrow**, and **Return YouTube Dislike** — community services used through their public APIs.
- **yt-dlp** — optional external downloader.

SwifTube is open source under the [MIT License](LICENSE), the same license as Stream Tube. This project is not affiliated with YouTube or Google.
