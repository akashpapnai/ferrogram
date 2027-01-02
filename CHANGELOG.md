# Changelog

## Unreleased

## 1.2.8 - 2027-01-02

### Added

- Added resumable chunked uploads backed by a SQLite `pending_uploads` table
  (schema v9) and `PendingUpload` checkpoints keyed by channel, encryption mode,
  chunk size, file size, and SHA-256 hash. Multi-chunk uploads persist progress
  after each committed chunk, resume automatically on retry or relaunch, surface
  interrupted jobs in a **Resumable Uploads** section inside Transfers with
  **Resume** and **Discard** actions, and clean up orphaned chunks on explicit
  cancel or discard.
- Upgraded cached content search with a SQLite **FTS5** virtual table
  (`cached_content_fts`, with backfill on upgrade and automatic `LIKE`
  fallback when FTS5 is unavailable), quoted-phrase and prefix query parsing,
  BM25 ranking, and highlighted match snippets displayed in Drive list rows.
- Expanded `CachedContentSearchService` to extract searchable text from cached
  `.docx`, `.xlsx`/`.xlsm`, `.pptx`, and `.pdf` files (up to 25 MB source files,
  120 PDF pages, and 500 KB extracted text) alongside plain text, code,
  Markdown, CSV, and TSV files.
- Added Markdown `[[wikilink]]` support (`[[Note]]`, `[[Note|Alias]]`,
  `[[Note#Heading]]`) with interactive preview rendering, syntax tinting for
  `[[...]]` / `![[...]]` in the raw editor, note creation prompts for unresolved
  links, a **Links & Backlinks** sheet (with badge count and line excerpts), an
  **Insert wikilink** picker, and immediate content indexing on note load/save.
- Added Markdown image insertion and cross-platform clipboard image paste
  (`Ctrl/Cmd+V` with clean plain-text fallback) via `ClipboardImageService`
  (Linux `wl-paste`/`xclip`, macOS `pngpaste`/`osascript`, Windows PowerShell,
  and a native Android `clipboard_image` channel in `MainActivity`), plus
  `ferrogram://item/<id>` Drive-hosted image rendering and `data:image/...`
  support.
- Added video player polish in `VideoPlayerView` and `MediaViewerScreen`:
  - Automatic discovery and background loading of sidecar `.srt`/`.vtt`
    subtitles from the same Drive folder (exact stem and language-suffixed
    variants like `movie.en.srt`).
  - A **Subtitles & style** sheet with track selection, timing offset (`-5.0s`
    to `+5.0s` in `0.25s` steps with Reset), font size (`12–30 px`), and
    background opacity (`0–95%`).
  - An **Auto-play next** toggle with a 5-second countdown overlay (**Play
    next** / **Cancel**).
  - Picture-in-Picture (`PipService`, `P` shortcut, and PiP-aware chrome hiding)
    for compact screens (`width < 960`): native Android
    `enterPictureInPictureMode` (with `android:supportsPictureInPicture="true"`)
    and compact always-on-top mini-window mode on Linux, macOS, and Windows.
- Added offline **very-long-press text copy (OCR)** in the image viewer
  (`ImageOcrService`: Linux `tesseract`, Windows `Windows.Media.Ocr.OcrEngine`,
  macOS Apple Vision with `tesseract` fallback, and optional native mobile
  channel). Holding on text for `750 ms` highlights detected lines directly over
  the photo and surfaces compact **Copy**, **Copy all**, **Select**, and
  **Dismiss** actions (with no cluttered top-bar OCR button).
- Added a left-edge press-and-hold sidebar peek hint (`DrawerEdgePeek`) on
  small screens: holding near the left edge reveals a subtle accent glow and
  peek handle that tracks your finger, and dragging right opens the navigation
  drawer without interfering with vertical scrolling.
- Added keyboard shortcuts for the mini audio player (`Space`/`K`, `J`/`L`/`←`/
  `→`, `N`/`P`/`Shift+←`/`Shift+→`, `↑`/`↓` volume, `M` mute, `S` shuffle, `R`
  repeat, `[`/`]` speed, plus hardware media keys), active only when no text
  field is focused, along with updated hover tooltips and `AudioPlaybackService`
  volume/speed helpers.
- Added a mobile-friendly **Copy text from PDF** button and sheet inside
  `MediaViewerScreen` supporting both cached and streamed PDFs with **Page N**
  and **All pages** tabs, native `SelectableText`, and one-tap copy.
- Added **Continue Reading** for PDFs via `PdfReadingPositionService`, saving
  the last-read page locally (debounced), resuming automatically on reopen with
  a **Resumed on page N · Start over** pill, and clearing state on page 1 or
  the final page.
- Added unit tests in `test/new_features_test.dart`,
  `test/drawer_edge_peek_test.dart`, `test/image_ocr_service_test.dart`, and
  `test/pdf_reading_position_test.dart`.

### Improved

- Redesigned `VideoPlayerView` with a modern glassmorphic UI: soft edge-to-edge
  top and bottom gradient scrims, frosted-glass center transport controls with
  high-contrast dark glass backing and soft shadows (visible on bright/white
  frames), a slim expanding scrubber with tabular timestamps, and a floating
  frosted-glass pill control dock.
- Replaced the generic video options and playback speed dropdowns with compact
  anchored frosted-glass popovers positioned directly above their buttons
  (including a speed slider, `−`/`+` nudge controls, **Reset**, and preset
  pills).
- Updated the image viewer top bar to toggle smoothly on single tap with a
  fade + vertical slide animation (`220 ms`, `Curves.easeOutCubic`) and ignored
  pointer events on hidden nav arrows.

### Fixed

- Fixed multiple FerroGram instances and duplicate system tray icons on Linux
  by replacing `G_APPLICATION_NON_UNIQUE` with `G_APPLICATION_DEFAULT_FLAGS`
  (with `G_APPLICATION_FLAGS_NONE` fallback for GLib `< 2.74`) and updating
  `my_application_activate` to restore and focus the existing window instead of
  creating a new window, Flutter engine, and tray icon.
- Added single-instance protection on Windows via a named mutex
  (`Local\FerroGramSingleInstanceMutex`) that restores and focuses the existing
  window when re-launched.
- Guarded `DesktopBackgroundService.initialize()` against duplicate
  initialization, cleared stale tray indicators on Dart hot restart before
  re-creating the icon, and ensured **Quit FerroGram** removes listeners,
  disables `setPreventClose(false)`, and destroys both the tray icon and
  window cleanly.
- Fixed horizontal (`16–36 px`) and vertical (`29 px`) `RenderFlex` overflows in
  compact `DriveItemTile` grid cards by scaling trailing icons down via
  `FittedBox`, adapting icon size/title lines/gaps via `LayoutBuilder`, and
  keeping compact card tags on a single non-wrapping row.
- Fixed the invisible black three-dots overflow icon in the compact video
  player controls bar by rendering it in crisp white.
- Removed the Picture-in-Picture button and `P` shortcut on larger screens
  (`width >= 960`).
- Stopped firing **"Upload complete"** OS notifications when saving updates to
  an existing file inside the in-app document editors.

### Packaging

- Updated application, Snap, and MSIX versions to 1.2.8.

## 1.2.7 - 2027-01-01

### Added

- Added on-demand HTTP Range streaming for remote PDFs (both unencrypted and
  AES-256-GCM encrypted) via `MediaStreamServer` and `PdfViewer.uri` with
  progressive loading, removing the 25 MB preview cap for streamable PDFs while
  keeping instant `PdfViewer.file` playback for offline/cached copies.

### Fixed

- Fixed Android crashing with a TDLib `SIGABRT` when sharing files from apps
  like Telegram while FerroGram is already open by routing `ACTION_SEND` and
  `ACTION_SEND_MULTIPLE` through a zero-UI `ShareReceiverActivity` trampoline
  that strips `FLAG_ACTIVITY_MULTIPLE_TASK` / `FLAG_ACTIVITY_NEW_DOCUMENT` and
  forwards cleanly into the single `MainActivity` task with URI permissions
  preserved.

### Packaging

- Updated application, Snap, and MSIX versions to 1.2.7.

## 1.2.6 - 2027-01-01

### Added

- Added internal long-press drag-and-drop on Android to move single or multiple
  selected files and folders into folder tiles or ancestor breadcrumbs, with
  drop-target highlights and edge auto-scrolling.
- Added a navigable hierarchical folder picker for incoming Android shares,
  supporting nested folders, breadcrumbs, subfolder counts, **Upload here**,
  and **New folder** creation inside the currently browsed folder.
- Added native Android video thumbnail extraction (`MediaMetadataRetriever` on
  a bounded background thread pool) and upload-time JPEG video thumbnail
  generation on Android and Linux so Telegram stores server-side thumbnails for
  all devices.
- Added **All / Photos / Videos** filter chips, progressive pagination (120
  items per batch), and multi-select with Move to Trash to the **Photos &
  videos** timeline.

### Fixed

- Fixed Android crashing when changing the accent theme in Settings by
  deferring launcher `<activity-alias>` updates until `onStop()`, enabling the
  target alias before disabling others, and skipping redundant updates.
- Fixed Android crashing with a TDLib `SIGABRT` when reopening the app after a
  theme change and minimize by routing all launcher aliases through a zero-UI
  `LauncherActivity` trampoline to a single `MainActivity` task.
- Fixed Android crashing or ANRing when sharing files into an already-open
  FerroGram by copying content URIs and extracting video metadata off the main
  thread, handling `ClipData` and virtual documents, preserving clean filenames
  under `ferrogram_shares/`, catching `Throwable` across API levels, queuing
  overlapping shares instead of dropping them, and preserving shares received
  while App Lock is active.
- Fixed video thumbnails not showing in **Photos & videos** on Android, added
  Android frame-capture fallback (local cache first, then stream URI), and
  avoided black intro-frame thumbnails on Linux by seeking to ~1 second when
  capturing frames.
- Fixed severe mouse marquee selection glitching/oscillation by keeping
  **Continue Watching** visible during selection, matching selection app bar
  height to the normal app bar, keeping list-row trailing width constant,
  isolating marquee overlay repaints via `ValueNotifier`, and locking scroll
  physics while dragging.
- Fixed stale temp files left behind by cancelled or interrupted shares, drops,
  and thumbnail staging by always cleaning share temp files on completion or
  cancellation and sweeping entries older than 24 hours on startup.

### Improved

- Moved **Sync conflicts** from the Drive sidebar/drawer to **Settings →
  Multi-device Sync & Backups** using a shared `SyncConflictReviewSheet`, while
  keeping a subtle conflict count badge on **Settings** when conflicts exist.
- Added bounded retry (up to 2 attempts) and `debugPrint` diagnostics for
  transient thumbnail fetch failures instead of permanently caching `null`.
- Updated `MediaTimelineScreen` to trigger thumbnail fetches post-frame,
  removed synchronous `existsSync()` checks from `build()`, and added
  `cacheWidth`, `gaplessPlayback`, and `errorBuilder`.
- Removed the stale `applicationId` template `TODO` comment in
  `android/app/build.gradle.kts`.

### Documentation

- Added Android emulator launch and build commands (including AMD Vulkan
  pinning for hybrid AMD/NVIDIA Linux systems) to `README.md`.

### Packaging

- Updated application, Snap, and MSIX versions to 1.2.6.

## 1.2.5 - 2027-01-01

### Added

- Added review and resolution choices for conflicting offline file edits.
- Added opt-in full-text search across cached files without downloading
  uncached content, plus a date-grouped Photos & videos timeline.
- Added Android launcher shortcuts for uploading a file and opening starred
  folders, and completion notifications with Open transfers and Dismiss actions.

### Fixed

- Prevented Android from creating duplicate FerroGram tasks when reopening the
  app or receiving another share intent.
- Made the Android launcher icon follow the selected accent theme.
- Fixed Android file sharing crashing on scoped-storage content URIs by copying
  shared files into the app cache and safely handling unreadable video metadata.

### Packaging

- Updated application, Snap, and MSIX versions to 1.2.5.

## 1.2.4 - 2027-01-01

### Added

- Added a **Continue Watching** section on the home screen with resume progress
  for up to 10 videos.
- Added a confirmed **X** action to remove a video from Continue Watching
  without deleting the file; the cleared resume state syncs to other devices.
- Added themed thumbnails for Continue Watching videos, including Linux frame
  capture for videos without a Telegram thumbnail and videos in nested folders.
- Added accent-colored launcher icons for supported Debian Linux installs
  through a user-local desktop-entry override.

### Fixed

- Made the playback-progress database migration tolerate columns that already
  exist, avoiding duplicate-column startup errors.
- Fixed Android **Until Screen Lock** app locking so reopening the app does not
  lock it unless the device was actually locked.
- Fixed replaying the currently selected audio track so it starts from the
  beginning instead of resuming its previous position.

### Packaging

- Updated application, Snap, and MSIX versions to 1.2.4.

## 1.2.3 - 2026-12-31

### Added

- Added desktop system-tray support so closing the window can keep FerroGram
  running for background transfers and MCP access.
- Added a local, authenticated, read-only MCP server for searching files,
  listing folders, and retrieving file metadata.
- Added Markdown reading preferences and controls.
- Added screen-lock-aware app-lock handling.

### Improved

- Improved music playback handoff, mini-player controls, and direct access to
  the expanded player.
- Improved cover-art matching by honoring movie and album hints in filenames,
  avoiding unrelated artwork and album labels.
- Improved media streaming and playback-session coordination.
- Improved secure preference handling and desktop lifecycle behavior.

### Packaging

- Updated Linux release build and package dependencies for AppIndicator tray
  support.
- Updated application, Snap, and MSIX versions to 1.2.3.

## 1.2.2 - 2026-12-30

### Added

- Added Android media-session integration for system playback controls.

### Improved

- Refined audio, video, and image viewing interfaces, including expanded
  playback controls and the mini-player.
- Parallelized Apple platform release builds in CI.

## 1.2.1 - 2026-12-29

### Added

- Added Android drag-and-drop support and Android release signing configuration.
- Added protected vault folders, biometric unlock, and desktop notifications.
- Added audio mini-player playback and subtitle parsing for video playback.
- Added Windows video playback.
- Added Find and Replace to the Word, spreadsheet, and Markdown editors.
- Added bandwidth limits for uploads and downloads.

### Fixed

- Fixed Windows video texture registration and related linker errors.

## 1.2.0 - 2026-12-28

### Added

- Added inline audio and video playback, including advanced video controls and
  streaming encrypted video without downloading the full file.
- Added text and code previews, ZIP browsing, and folder-to-ZIP export.
- Added tags, folder colors, and support for multiple Telegram workspaces.

### Improved

- Improved media previews, transfer handling, and application shutdown speed.

## 1.1.0 - 2026-12-28

### Added

- Added sorting and filtering, Starred, Recent, and Offline views, plus storage
  breakdown and duplicate detection.
- Added smart index merging, file version history, PIN app lock, and automatic
  Trash cleanup.
- Added selectable accent themes, themed logos and desktop icons, and startup
  preference preloading.

### Improved

- Improved large-library responsiveness and database performance for libraries
  containing 10,000 or more items.
- Refined shared dropdown and app-lock interfaces.

## 1.0.0 - 2026-12-27

### Added

- First release of FerroGram, a cross-platform personal drive backed by a
  private Telegram channel.
- Added Telegram sign-in, file and folder management, chunked transfers, a
  local SQLite index, and pinned-index backup and restore.
- Added optional client-side encryption and adaptive dark/light themes.
- Added Markdown viewing and Word, Excel, and PowerPoint document support.
- Added Linux and Windows desktop builds and automated release workflows.

### Improved

- Improved transfer speed, OTP flow, and stability with fixes for crashes,
  large file lists, and files that failed to open.
