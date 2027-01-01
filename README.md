# FerroGram

A **serverless, cross-platform personal cloud drive** built with Flutter and backed by your own private Telegram channel.

No backend server. No analytics. No ads. Your files stay between your device and Telegram, with optional **client-side AES-256-GCM encryption** and a local SQLite index that merges cleanly across devices via a pinned snapshot message.

## Features

- **Cross-Platform Flutter App** — Android, iOS, Linux, macOS, and Windows from one codebase.
- **Direct Telegram Integration via TDLib** — Powered by [`tdlib`](https://pub.dev/packages/tdlib) (`libtdjson`). Bring your own `api_id` and `api_hash` from [my.telegram.org](https://my.telegram.org).
- **Full Auth Flow** — Supports phone number, OTP verification, 2FA cloud passwords, and private storage channel selection.
- **Chunked Transfers & Background Support** — Uploads unencrypted files natively up to Telegram's per-document limit (splitting larger files into chunks), chunks encrypted uploads at 32 MB, tracks live progress, deduplicates by SHA-256, uses a foreground service on Android (`flutter_foreground_task`), and keeps desktop transfers active when the window is closed to the system tray.
- **Optional AES-256-GCM Encryption & App Lock** — Encrypts chunks and synced index snapshots locally using PBKDF2-HMAC-SHA256 derived keys (`FGEM` binary envelope), with optional PIN-based app lock.
- **Rich Media & File Previews** —
  - **Images** with cached thumbnails, pinch/double-tap zoom, and swipe gallery navigation.
  - **Inline Video Player** on Android, iOS, macOS (`video_player`), and Linux (native GStreamer `playbin` + `appsink` pixel-buffer texture), with **HTTP Range streaming for both unencrypted and AES-256-GCM encrypted videos**, playback speed (`0.5×`–`2×`), −10s/+10s seeking, buffered scrubber bar, volume slider, loop, aspect ratio modes, resume playback position, fullscreen mode, video info overlay, and keyboard shortcuts.
  - **Inline Audio Player** (`audioplayers`) with direct streaming (unencrypted & encrypted), seek, skip ±10s, mute, and speed control.
  - **PDF & Spreadsheet Previews** (`pdfrx` up to 25 MB, `.xlsx`/`.xlsm`/`.csv`/`.tsv` with size & decompression guards).
  - **Text & Code Viewer** with syntax tinting, line numbers, word wrap, copy, in-file Find, binary rejection, and range-sliced previews for files > 5 MB.
  - **ZIP Archive Browser & Folder-as-ZIP Export** built on `archive`, with path-traversal and ZIP-bomb safety guards plus streaming disk-to-disk folder zipping.
- **Built-In Office Suite** — Create and edit Markdown (`.md`), Word (`.docx`), Excel (`.xlsx`), and PowerPoint (`.pptx`) files in-app.
- **Drive Organization & Safety** — Folders, nested moves, renaming, search, filters, sorting, **Starred**, **Offline pinning**, **Recent**, **Trash** with retention, **Version history** (`FileRevision`), **Storage breakdown & duplicate finder**, drag-and-drop (`desktop_drop`), share-in (`receive_sharing_intent`), and multi-select marquee on desktop.
- **Serverless Multi-Device Sync** — 2-way timestamp-based merge with deletion tombstones, backed by a pinned snapshot message in your Telegram channel plus manual JSON index export.
- **Adaptive Material 3 UI** — Dark/light themes, selectable accent themes, desktop sidebar + mobile drawer, grid/list views, and live transfers queue.

## Desktop MCP Integration

FerroGram can expose a local, read-only MCP server to compatible AI clients on Linux, macOS, and Windows:

1. Open **Settings → MCP Integration** and enable the server.
2. Configure your MCP client to use the Streamable HTTP endpoint shown in Settings and send the copied token as an `Authorization: Bearer <token>` header.
3. Keep FerroGram running while using the connection. Closing its desktop window hides it to the system tray, so MCP remains available.

The server listens only on `127.0.0.1`. It provides `search_files`, `list_folder`, and `get_file_metadata`; it does not expose file contents or write/delete operations. Requests are denied while FerroGram is app-locked, and contents within locked vault folders are hidden. The bearer token is stored in OS secure storage (with the app's existing Linux secure-preferences fallback). Treat it as a password and do not share it.

To revoke a token, use **Revoke bearer token** in **Settings → MCP Integration** and confirm. FerroGram immediately invalidates the old token and generates a replacement; update your MCP client using the new token.

On desktop, closing the window keeps FerroGram running in the system tray so transfers and MCP can continue. Select **Open FerroGram** from the tray menu to restore the window, or **Quit FerroGram** to stop the app and its background services. Tray icons on Linux GNOME require the AppIndicator extension.

## Getting Started

### 1. Get Telegram API Credentials
1. Visit [my.telegram.org](https://my.telegram.org) and sign in.
2. Open **API development tools** and create an app.
3. Copy your `api_id` and `api_hash` (entered inside the app during onboarding; stored locally in your OS secure storage).

### 2. Prerequisites (Linux Desktop)
Linux builds require GTK 3, Ayatana AppIndicator, and GStreamer 1.0 development headers for system-tray support, native inline video playback, and `audioplayers_linux`:

```bash
sudo apt install libgtk-3-dev libayatana-appindicator3-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev
```

### 3. Run Locally
```bash
flutter pub get
flutter run
```

#### Android Emulator
```bash
# List available AVDs
~/Android/Sdk/emulator/emulator -list-avds

# Start the emulator (on hybrid AMD/NVIDIA Linux laptops, pin Vulkan to AMD
# to avoid a cross-GPU Vulkan/OpenGL ES segfault)
rm -f ~/.android/avd/*.avd/*.lock /run/user/$(id -u)/avd/running/pid_*.ini
VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/radeon_icd.json \
  ~/Android/Sdk/emulator/emulator -avd Medium_Phone_API_37.0 -no-snapshot-load &

# Run with hot reload
~/develop/flutter/bin/flutter run -d emulator-5554

# Or build & install the debug APK
~/develop/flutter/bin/flutter build apk --debug && \
~/Android/Sdk/platform-tools/adb -s emulator-5554 install -r build/app/outputs/flutter-apk/app-debug.apk
```

> If `emulator-5554` stays `offline` due to an interrupted `/data` encryption boot, launch the emulator once with `-wipe-data`.

### 4. Build Release Artifacts
```bash
# Linux desktop
flutter build linux --release

# Windows desktop (run on Windows)
flutter build windows --release

# macOS desktop (run on macOS)
flutter build macos --release

# Android APK
flutter build apk --release

# iOS (run on macOS with Xcode)
flutter build ios --release
```

On Linux Debian package installs, the GNOME launcher icon follows the selected
accent theme through a user-local desktop-entry override. Other Linux package
formats keep their bundled launcher icon; the running window icon can still
follow the accent theme.

## Project Structure

```text
lib/
├── main.dart                         # Entry point, SQLite FFI init, crash log, theme/provider setup
├── theme/app_theme.dart              # Material 3 dark/light & accent themes
├── models/
│   ├── country_dial_code.dart        # Phone dial codes for onboarding
│   ├── drive_item.dart               # Folder/file node, chunks, revisions, tombstones
│   ├── storage_breakdown.dart        # File classification, storage stats, duplicate groups
│   ├── telegram_session.dart         # Persisted credentials & storage channel metadata
│   └── transfer_task.dart            # Upload/download queue task & pause/cancel control
├── services/
│   ├── app_icon_service.dart         # Dynamic theme app icon helper
│   ├── background_transfer_service.dart # Android foreground service for active transfers
│   ├── crypto_service.dart           # AES-256-GCM + PBKDF2 + PIN hashing + streaming SHA-256
│   ├── database_service.dart         # Cross-platform SQLite metadata index
│   ├── desktop_video_controller.dart # Linux native GStreamer video controller
│   ├── docx_codec.dart               # .docx read/write codec
│   ├── format_utils.dart             # Byte/date/MIME icon helpers
│   ├── index_merge_service.dart      # 2-way merge with deletion tombstones
│   ├── media_stream_server.dart      # Loopback HTTP Range streaming (plain + encrypted)
│   ├── office_file_utils.dart        # Shared Office XML/ZIP helpers
│   ├── playback_position_service.dart # Local per-video resume timestamps
│   ├── pptx_codec.dart               # .pptx read/write codec
│   ├── secure_prefs_service.dart     # OS keyring/keystore wrapper (with Linux chmod 600 fallback)
│   ├── spreadsheet_parser.dart       # Safe .xlsx/.xlsm/.csv/.tsv preview reader
│   ├── telegram_service.dart         # TDLib client (auth, channels, uploads, block streaming)
│   ├── text_preview_service.dart     # Text/code preview with binary & large-file range guards
│   ├── thumbnail_service.dart        # Local thumbnail generation & lookup
│   ├── xlsx_codec.dart               # .xlsx read/write codec
│   └── zip_service.dart              # Safe ZIP listing & extraction (traversal/bomb guards)
├── state/
│   └── drive_controller.dart         # App state, transfer queue, sync, folder ZIP export
├── screens/
│   ├── onboarding_screen.dart        # API keys -> phone -> OTP -> 2FA -> storage channel
│   ├── drive_home_screen.dart        # Main drive browser (adaptive desktop/mobile)
│   ├── media_viewer_screen.dart      # Unified viewer (image/video/audio/PDF/sheet/text/ZIP)
│   ├── markdown_editor_screen.dart   # In-app Markdown editor
│   ├── docx_editor_screen.dart       # In-app Word document editor
│   ├── xlsx_editor_screen.dart       # In-app spreadsheet editor
│   ├── pptx_editor_screen.dart       # In-app presentation editor
│   ├── storage_screen.dart           # Storage breakdown & duplicate cleanup
│   ├── transfers_sheet.dart          # Live upload/download progress panel
│   └── settings_screen.dart          # Encryption, app lock, index sync/export, cache, theme
└── widgets/
    ├── app_lock_screen.dart          # Local PIN lock gate
    ├── audio_preview.dart            # Inline audio player
    ├── code_preview.dart             # Read-only text/code viewer with syntax tinting & Find
    ├── context_menu.dart             # Cascading context menus
    ├── drive_item_tile.dart          # Folder/file list row, grid card, item actions
    ├── empty_state.dart              # Empty folder / search placeholder
    ├── ferro_dropdown.dart           # Styled dropdown widget
    ├── ferrogram_logo.dart           # App logo widget
    ├── spreadsheet_preview.dart      # Tabular spreadsheet preview widget
    ├── styled_paragraph_controller.dart # Rich text controller for DOCX editor
    ├── text_input_dialog.dart        # Reusable input dialog
    ├── video_player_view.dart        # Unified video player (speed, resume, shortcuts, fullscreen)
    └── zip_preview.dart              # In-app ZIP browser & safe extractor

linux/runner/
├── desktop_video_player.h            # Native GStreamer video player registration header
└── desktop_video_player.cc           # Triple-buffered FlPixelBufferTexture GStreamer backend
```

## Privacy

FerroGram has no developer-operated servers, collects no analytics, and shows no ads. See [PRIVACY_POLICY.md](PRIVACY_POLICY.md) for full details.

## Important Caveats

- **Backups:** Do not rely on Telegram as the *sole* copy of irreplaceable data—account bans or policy changes can cause data loss.
- **Encryption passphrase:** If you enable AES-256-GCM encryption and forget your passphrase, your encrypted files cannot be recovered.
- **Not affiliated with Telegram:** FerroGram is an independent open-source project.

## License

MIT — see [LICENSE](LICENSE).
