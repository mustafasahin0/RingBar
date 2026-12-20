# Changelog

All notable changes to **RingBar** are documented in this file.

## [1.3.0] - 2026-12-20

### VoIP Calls, Privacy & Everyday Polish
- **Android VoIP incoming calls (`CallStyle` & `CATEGORY_CALL`)**: Incoming calls from WhatsApp, Telegram, Signal, Google Meet, Discord, Slack, and other VoIP apps now trigger the floating macOS Call Banner (showing caller name + `<App> Call` / `<App> Video`) and auto-dismiss immediately when answered or ended.
- **Privacy Mode on Call Banner & Copy Number**: **Hide Notification Previews** now also masks the caller's name and phone number on the floating macOS call banner during screen sharing (`Caller hidden`), and a lazy inline **Copy Number** button appears on phone calls when previews are visible.
- **Direct-click copy & opt-in Auto-Copy Verification Codes**: Clicking a macOS OTP or Missed Call notification banner directly now copies the code/number immediately. Added an opt-in **Auto-Copy Verification Codes** toggle (default OFF) using `org.nspasteboard.TransientType` / `ConcealedType` markers with 2-minute auto-clear, plus language-agnostic `G-XXXXXX` and international OTP keyword detection.
- **Option-click pause & presets on macOS**: `⌥`-click or right-click the menu bar icon to toggle Pause/DND instantly without opening the menu, plus **Pause Alerts** presets (`30 Minutes`, `1 Hour`, `4 Hours`, or `Until Resumed`) sharing the single one-shot timer.
- **Android Quick Settings Tile & Material You Icon**: Added a native `TileService` for one-tap Pause/Resume from the Quick Settings shade (`0` idle RAM when closed), a synced **Pause All Forwarding** switch in the app, and an XML-only `<adaptive-icon>` with Android 13+ `<monochrome>` themed icon support.
- **Group chat sender attribution**: Extracts the sender from `EXTRA_MESSAGES` in MessagingStyle group chats so notifications display `Sender: Message` without duplication.

### Reliability, Battery & Hardening
- **~70% faster, lower-battery BLE fallback**: Cuts BLE scan grace time from `1,200 ms` to `300 ms` once the unique 128-bit RingBar service UUID is detected (and `0 ms` on cached-address match), and skips BLE fallback completely for `"removed"` notification dismissals to stop BLE storms on Clear All.
- **Android noise filter & zero-wakeup early exits**: Filters media playback controllers (`CATEGORY_TRANSPORT` / `EXTRA_MEDIA_SESSION`), progress bars (`CATEGORY_PROGRESS` / `EXTRA_PROGRESS_MAX`), and background system categories; caches all 7 setting booleans in `volatile` fields; skips `CallStateReceiver` wakeups when unpaired, paused, or call forwarding is off.
- **macOS network & memory hardening**: Added passive `nw_path_monitor_t` Wi-Fi recovery, a 4-client socket cap with kernel TCP keepalive in `RBLanServer`, a fix for the 75s banner safety timeout clearing active call state & green icon, immediate menu item release in `menuDidClose:`, and `malloc_zone_pressure_relief` after update alerts (`12.2 MB` measured physical footprint, `0.0%` idle CPU).

**Assets**: `RingBar-1.3.0-universal.dmg` (macOS 13+ Apple Silicon & Intel, 1.7 MB) · `RingBar-1.3.0.apk` (Android 8.0+, 48 KB) · `SHA256SUMS.txt`

## [1.2.0] - 2026-12-20

### Efficiency, Battery & Reliability
- **macOS out-of-process chimes (`/usr/bin/afplay`)**: Replaced `NSSound` with `posix_spawn("/usr/bin/afplay", ...)` so playing ringtone previews or call chimes never loads `CoreAudio.component` or AudioUnits into RingBar's RAM (`~12.3 MB` physical footprint / `0.1%` MEM, `0.0%` idle CPU).
- **macOS deterministic LAN port & wake recovery**: Derives a stable high LAN port (`49152–59151`) from `macId` (with automatic ephemeral fallback if busy) for instant Wi-Fi reconnects across Mac reboots, plus `NSWorkspaceDidWakeNotification` LAN/BLE recovery and post-banner / post-menu `malloc_zone_pressure_relief`.
- **Android 0 idle worker threads**: Collapsed background executors into timeout worker pools so zero RingBar threads linger at idle (**5.9 MB total PSS**, **872 KB Java Heap**, **0.0% idle CPU**, **35% less active CPU** on Android 15).
- **Android hot-path & battery backoff**: Cached unwrapped pairing keys in RAM (eliminating per-alert `AndroidKeyStore` IPC), moved allowlist/lock-state/silent checks before notification `Bundle` parsing, and added a 25s away-from-Mac backoff on notification bursts (incoming calls and Wi-Fi reconnects always bypass).

### macOS Features & Polish
- **Call HUD polish**: Opens on the active cursor monitor, adds an inline **Mute Chime** button (`SIGTERM` stops active chime immediately), and adds selectable macOS system ringtones (`Glass`, `Ping`, `Submarine`, `Tink`, `Pop`, `Hero`).
- **Privacy & pause controls**: Added **Hide Notification Previews** (masks banners and menu history for safe screen sharing), **Pause for 1 Hour**, separate **Play Sound on App Notifications** toggle, cached menu bar icon rendering, and **Unpair Phone…** confirmation.
- **One-click Copy Code / Copy Number**: Added regex-free verification code detection with native notification actions and quick-copy menu items.

### Android Features
- Added **Only When Phone Is Locked** forwarding toggle (suppresses notifications while actively using your unlocked phone; calls still forward).
- Added **Skip Silent Notifications** toggle (skips `IMPORTANCE_LOW` / `IMPORTANCE_MIN` background clutter, enabled by default).
- Added **Unpair** confirmation dialog.

**Assets**: `RingBar-1.2.0-universal.dmg` (macOS 13+ Apple Silicon & Intel, 1.7 MB) · `RingBar-1.2.0.apk` (Android 8.0+, 43 KB) · `SHA256SUMS.txt`

## [1.1.0] - 2026-12-20

### Added & Improved
- **Per-app Android notification allowlist**: Toggle **Only Selected Apps** and pick exact apps (Messages, WhatsApp, Phone, etc.) in a fast, searchable text-only picker — zero bitmaps, scoped `<queries>` (no `QUERY_ALL_PACKAGES`), filtered in `O(1)` on Android before text parsing or networking.
- **Native RingBar menu bar logo**: Replaced the generic SF Symbol with the crisp native `NSBezierPath` RingBar logo (monochrome template when idle, diagonal slash when paused, green while ringing).
- **Apple `iconutil` Retina `.icns`**: Generated official Apple `ic04`/`ic05` 16px/32px ARGB chunks so `RingBar.app` renders cleanly in both Finder List View and Gallery View.
- **Documentation & demo accuracy**: Clarified notify-only call banner behavior across README and GitHub Pages.

**Assets**: `RingBar-1.1.0-universal.dmg` (macOS 13+ Universal, 1.7 MB) · `RingBar-1.1.0.apk` (Android 8.0+, 42 KB) · `SHA256SUMS.txt`

## [1.0.0] - 2026-12-20

### Initial Release
- **Pure Objective-C + C macOS menu bar app (`LSUIElement`)**: Floating non-activating incoming call HUD (`NSPanel`) with Caller ID, native macOS Notification Center alerts with dismissal sync and missed-call notices, lazy UI teardown, and out-of-process `/usr/bin/curl` GitHub Releases update checker (zero Swift, SwiftUI, or `CFNetwork` in RAM).
- **Pure Java Android companion app (`38 KB` APK)**: Zero third-party dependencies, R8 full mode, Android 9–16 double `RINGING` broadcast & on-device Contacts lookup, `NotificationListenerService` mirroring, and `HEAD`-only update checker.
- **Encrypted Local Wi-Fi + Automatic Bluetooth LE Fallback**: Ephemeral P-256 ECDH + RFC 5869 HKDF-SHA256 + 6-digit SAS pairing + Encrypt-then-MAC (`AES-256-CTR` + 128-bit `HMAC-SHA256`) over Bonjour `_ringbar._tcp` with seamless BLE GATT fallback.

**Assets**: `RingBar-1.0.0-universal.dmg` (macOS 13+ Universal) · `RingBar-1.0.0.apk` (Android 8.0+, 38 KB) · `SHA256SUMS.txt`
