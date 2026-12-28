# Privacy Policy for FerroGram

**Effective Date:** December 28, 2026  
**Last Updated:** December 28, 2026

FerroGram ("the App") is an open-source, client-side personal cloud drive application backed by the user's own private Telegram channel. Your privacy is central to how FerroGram is built: **FerroGram has no backend servers, collects no analytics, shows no ads, and does not sell, share, or transmit your personal data to the developer or any advertising/tracking third party.**

## 1. Data We Collect
**The developer of FerroGram does not collect, receive, or store any of your personal data.**

Specifically, FerroGram does **not** include:
- Analytics or usage telemetry SDKs
- Advertising or tracking identifiers
- Remote crash-reporting services (crash logs remain strictly on your device)
- Developer-operated cloud servers, accounts, or databases

## 2. How FerroGram Connects to Telegram
FerroGram communicates **directly from your device to Telegram's servers** using TDLib (`libtdjson`). To authenticate and function, the App processes the credentials you enter:
- Your Telegram API credentials (`api_id` and `api_hash`, obtained from [my.telegram.org](https://my.telegram.org))
- Your phone number, login verification code (OTP), and optional two-factor authentication (2FA) password
- Your selected private Telegram channel ID and files/folders you choose to upload, download, or sync

All files and optional metadata index snapshots you upload are stored inside your own Telegram account/channel and are governed by [Telegram's Privacy Policy](https://telegram.org/privacy) and [Telegram's Terms of Service](https://telegram.org/tos).

## 3. Data Stored Locally on Your Device
FerroGram stores the following data locally on your device so the App can operate offline and remember your preferences:
- **Credentials & Settings:** Your Telegram API credentials, session marker, optional encryption passphrase, optional app-lock PIN hash, and UI preferences are stored using your operating system's secure storage (Android Keystore, Apple Keychain, Windows Credential Manager, or Linux `libsecret`/Secret Service).  
  *Linux fallback:* If the OS keyring is unavailable (for example, when the optional `password-manager-service` interface is not connected in a Snap installation), FerroGram falls back to a private, owner-only (`chmod 600`) file inside the App's sandboxed local data directory.
- **TDLib Session & Cache:** TDLib maintains its local database and file cache on your device so you stay signed in and transfers can resume.
- **Local Index & Offline Cache:** A local SQLite metadata index (`ferrogram_index.db`), cached offline files, and temporary staging files used during uploads/downloads.
- **Local Crash Log:** If an unexpected error occurs, diagnostic logs are written locally (`ferrogram_crash.log`) on your device and are never automatically uploaded.

## 4. Client-Side Encryption
FerroGram offers optional **AES-256-GCM** client-side encryption. When enabled, file chunks and synced index snapshots are encrypted locally on your device before being uploaded to Telegram, using keys derived from your passphrase. Neither Telegram nor the developer has access to your passphrase. If you forget your passphrase, encrypted data cannot be recovered.

## 5. Device Permissions & System Integration
Depending on your platform, FerroGram may request access to:
- **Network / Internet:** Required to communicate directly with Telegram servers.
- **Files / Storage / Home Directory:** Required only when you explicitly pick, drag-and-drop, share, or save files.
- **Keyring / Secret Service (Linux, optional):** Used to store credentials and settings in your desktop keyring when connected.
- **Notifications / Foreground Service (Android):** Used to show progress for active background uploads and downloads.

FerroGram never scans or uploads files without your explicit action. External links opened inside the App are handed off to your operating system's default browser.

## 6. Data Retention & Deletion
Because FerroGram stores no data on developer servers, you remain in full control of your data:
- **Log out** inside FerroGram to clear your local session.
- **Clear app data or uninstall** FerroGram to delete local databases, cached files, logs, and settings from your device.
- **Delete uploaded files or your storage channel** directly in Telegram (or inside FerroGram) to remove them from Telegram's servers, subject to Telegram's retention policies.

## 7. Children's Privacy
FerroGram is not directed to children under 13 (or the minimum age required to use Telegram in your jurisdiction) and does not knowingly collect personal information from children.

## 8. Changes to This Privacy Policy
This Privacy Policy may be updated from time to time to reflect app updates or store requirements. Any changes will be posted in the project repository with an updated "Last Updated" date.

## 9. Contact
If you have questions about this Privacy Policy or FerroGram's privacy practices, please contact:
- **Email:** akashpapnai@gmail.com
- **GitHub Issues:** https://github.com/akashpapnai/ferrogram/issues
