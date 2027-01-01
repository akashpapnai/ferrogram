# Changelog

## Unreleased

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
