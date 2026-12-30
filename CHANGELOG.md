# Changelog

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
