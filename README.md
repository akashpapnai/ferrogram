# FerroGram

A **serverless, pure-Flutter/Dart personal cloud drive** backed by your own private Telegram channel.

No backend server. No subscriptions. Your files stay between your device and Telegram, with optional **client-side AES-256-GCM encryption** and a local SQLite index that can sync across devices via a pinned snapshot message.

## Features

- **100% Pure Dart / Flutter** — Android, iOS, Linux, macOS, and Windows from one codebase (no Rust/C++ toolchain required).
- **Direct MTProto 2.0** — Powered by [`tg`](https://pub.dev/packages/tg) + [`t`](https://pub.dev/packages/t) (Layer 237). Bring your own `api_id` and `api_hash` from [my.telegram.org](https://my.telegram.org).
- **Full Auth Flow** — Handles DC migration (`PHONE_MIGRATE_X`), OTP login, and 2FA cloud passwords (SRP).
- **Chunked Transfers & Rate-Limit Backoff** — Splits large files into 100 MB chunks, automatically uses Telegram big-file uploads (`>10 MB`), tracks live progress, and retries on `FLOOD_WAIT_X`.
- **Optional AES-256-GCM Encryption** — Encrypts chunks and pinned index snapshots locally using PBKDF2-HMAC-SHA256 derived keys (`FGEM` binary envelope) before uploading.
- **Local SQLite Index** — Fast folders, nested moves, renaming, search, and storage totals (`sqflite` on mobile, `sqflite_common_ffi` on desktop).
- **Serverless Multi-Device Sync** — Backup and restore your full metadata index as a pinned message inside the same private Telegram channel.
- **Adaptive Material 3 UI** — Dark/light themes, desktop sidebar + mobile drawer, grid/list views, and live transfers queue.

## Getting Started

### 1. Get Telegram API Credentials
1. Visit [my.telegram.org](https://my.telegram.org) and sign in.
2. Open **API development tools** and create an app.
3. Copy your `api_id` and `api_hash` (entered inside the app during onboarding; stored only in your OS keychain/keystore).

### 2. Run Locally
```bash
flutter pub get
flutter run
```

### 3. Build Release Artifacts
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

## Project Structure

```text
lib/
├── main.dart                     # Entry point, SQLite FFI init, theme/provider setup
├── theme/app_theme.dart          # Material 3 dark & light themes
├── models/
│   ├── drive_item.dart           # Folder/file node + chunk metadata
│   ├── telegram_session.dart     # Persisted credentials, DC info, storage channel
│   └── transfer_task.dart        # Upload/download queue item
├── services/
│   ├── crypto_service.dart       # AES-256-GCM + PBKDF2 + SHA-256/MD5
│   ├── database_service.dart     # Cross-platform SQLite metadata index
│   ├── secure_prefs_service.dart # OS keychain/keystore wrapper
│   ├── telegram_socket.dart      # dart:io Socket adapter for tg
│   ├── telegram_service.dart     # MTProto client (auth, channels, uploads, index sync)
│   └── format_utils.dart         # Byte/date/MIME helpers
├── state/drive_controller.dart   # App state & workflow coordinator
├── screens/
│   ├── onboarding_screen.dart    # API keys -> phone -> OTP -> 2FA -> storage channel
│   ├── drive_home_screen.dart    # Main drive browser (adaptive desktop/mobile)
│   ├── transfers_sheet.dart      # Live upload/download progress panel
│   └── settings_screen.dart      # Encryption, index sync, channel picker, theme, logout
└── widgets/
    ├── drive_item_tile.dart      # Folder/file list row & grid card
    └── empty_state.dart          # Empty folder / search placeholder
```

## Important Caveats

- **Backups:** Do not rely on Telegram as the *sole* copy of irreplaceable data—account bans or policy changes can cause data loss.
- **Encryption passphrase:** If you enable AES-256-GCM encryption and forget your passphrase, your encrypted files cannot be recovered.
- **Not affiliated with Telegram:** FerroGram is an independent open-source project.

## License

MIT — see [LICENSE](LICENSE).
