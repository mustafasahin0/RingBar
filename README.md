<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="RingBar App Icon" />
</p>

<h1 align="center">RingBar</h1>

<p align="center">
  A free, open-source, ultra-lightweight native macOS menu bar &amp; Android companion app for live incoming Caller ID and app notification mirroring.<br/>
  Pure Objective-C + Pure Java · 12 MB macOS RAM · 0.0% idle CPU · 48 KB Android APK (0 idle threads) · Encrypted Wi-Fi + Bluetooth LE fallback · Zero dependencies.
</p>

<p align="center">
  <a href="https://github.com/mustafasahin0/RingBar/releases/latest/download/RingBar-1.3.0-universal.dmg"><strong>Download macOS DMG (Universal)</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/mustafasahin0/RingBar/releases/latest/download/RingBar-1.3.0.apk"><strong>Download Android APK (48 KB)</strong></a>
  &nbsp;·&nbsp;
  <a href="https://mustafasahin0.github.io/RingBar/"><strong>Live Website &amp; Interactive Demo</strong></a>
  &nbsp;·&nbsp;
  <a href="https://mustafasahin0.github.io/RingBar/llms.txt"><strong>llms.txt</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/mustafasahin0/RingBar/actions/workflows/ci.yml"><img src="https://github.com/mustafasahin0/RingBar/actions/workflows/ci.yml/badge.svg" alt="CI" valign="middle" /></a>
</p>

<p align="center">
  <img src="docs/preview.png" width="760" alt="RingBar macOS floating incoming call HUD and mirrored Android notification preview" />
</p>

---

## Why RingBar?

Most phone-to-Mac mirroring tools pull in Electron, cloud relay servers, background polling daemons, or bloated 30–50 MB Android apps. **RingBar** is built in **Pure Objective-C + C** on macOS and **Pure Java** on Android to sit right at each platform's native floor — ideal if you just want to see who is calling your Android phone and mirror notifications from the exact apps you care about, with zero accounts, zero telemetry, and near-zero resource usage:

| Metric | RingBar | Typical Mirroring / Electron Bridge |
| :--- | :---: | :---: |
| **macOS Physical Memory (`footprint`)** | **~12 MB** (measured) | 80 – 300+ MB |
| **macOS Idle CPU** | **0.0%** (measured) | 0.5% – 4.0% |
| **macOS Binary Size** | **193 KB** `arm64` / **401 KB** Universal | 20 – 180 MB |
| **Android Signed APK Size** | **48 KB** (Pure Java + R8) | 15 – 50 MB |
| **Android Background RAM / Threads** | **5.3 MB PSS** / **0 idle workers** (Android 15) | 80 – 250 MB / Persistent services |
| **Third-Party Dependencies / Cloud Servers** | **0** | Many / Cloud relay |
| **Dock Icon / Polling Daemons** | **None** (`LSUIElement`) | Often present |

### How It Stays Ultra-Light
- **Pure Objective-C + C on macOS (Zero Swift / SwiftUI / `CFNetwork` / `CoreAudio` in RAM)**: Links only Apple's core OS frameworks (`AppKit`, `Network`, `CoreBluetooth`, `UserNotifications`, `Security`, `ServiceManagement`, `QuartzCore`). Both the floating call `NSPanel` and pairing `NSWindow` are **created lazily on demand and fully deallocated on close**, menu items are released after `menuDidClose:`, ringtone chimes play out-of-process via `/usr/bin/afplay` (so `CoreAudio.component` & AudioUnits never load into RAM), and `malloc_zone_pressure_relief` reclaims transient pages after every banner, menu close, pairing, or update alert.
- **Pure Java + R8 Full Mode on Android (Zero Kotlin / AndroidX / Compose)**: Uses only native Android Framework APIs (`NotificationListenerService`, `TileService`, `NsdManager`, `BluetoothGatt`, `javax.crypto`, `org.json`). Pairing keys and setting toggles stay cached in memory (no per-alert Keystore IPC or prefs lock contention), a single timeout worker collapses idle background threads to **0**, and the searchable **Choose Apps** picker is text-only with zero bitmaps.
- **100% Event-Driven Radio & Early Filtering**: No polling loops, no persistent foreground service, and no always-on BLE scanning. Unselected apps, media controllers, progress bars, unlocked-phone alerts, and silent channels are dropped in `O(1)` inside Android's `NotificationListenerService` **before** parsing notification `Bundle` extras, encrypting, or waking Wi-Fi/BLE. Notification dismissals never trigger BLE scans, and a 25s away-from-Mac backoff suppresses redundant radio scans on notification bursts while **incoming cellular & VoIP calls always bypass immediately**.
- **Zero-Overhead Update Check**: macOS runs a single out-of-process `/usr/bin/curl` strict-HTTPS `HEAD` check (never loads `CFNetwork` into RAM); Android runs a matching `HEAD`-only check on-demand inside the setup screen.

---

## Features

- **Menu bar only (`LSUIElement`)**: Renders the crisp native vector RingBar logo in your macOS menu bar (monochrome template in idle, diagonal slash when paused, vibrant green while ringing) with **`⌥`-click / right-click instant Pause toggle**, **Pause Alerts** presets (`30m` / `1h` / `4h` / `DND`), **Hide Notification Previews** (masks both notifications and the live call banner for screen sharing), **Auto-Copy Verification Codes** (opt-in, concealed/transient clipboard with 2-minute auto-clear), **Sound & Alerts** controls, and no Dock icon.
- **Live floating incoming call banner — cellular & VoIP (notify-only)**: Non-activating macOS `NSPanel` HUD opens on your **active cursor monitor** over regular and fullscreen apps without stealing keyboard focus — supporting **cellular calls AND VoIP calls** (WhatsApp, Telegram, Signal, Google Meet, Discord, Slack) with resolved Contact name, phone number or app call badge, inline **Copy Number** & **Mute Chime** buttons, selectable macOS system ringtones (`Glass`, `Ping`, `Submarine`, `Tink`, `Pop`, `Hero`), and instant auto-dismiss when answered, ended, or missed on your phone.
- **Native macOS Notification Center alerts & one-click copy**: Mirrors Android app notifications directly into macOS Notification Center grouped per app (with group-chat sender attribution), skips media controllers / progress bars / silent system clutter, posts missed-call alerts, copies verification codes (`G-XXXXXX` & international OTP keywords) or missed-call numbers with a **direct banner click** or action button, and syncs notification dismissals over Wi-Fi.
- **Smart Android forwarding filters & Quick Settings Tile**: Toggle **Pause All Forwarding** from Android's **Quick Settings Tile** or app, customize **Only Selected Apps** (searchable text-only picker), **Only When Phone Is Locked**, and **Skip Silent Notifications**, with a native Android 13+ Material You monochrome adaptive icon.
- **Instant Local Wi-Fi + fast Bluetooth LE fallback**: Binds a deterministic high LAN port per Mac (with automatic ephemeral fallback, 4-socket cap, and kernel TCP keepalive), recovers automatically on macOS sleep/wake and Wi-Fi changes (`nw_path_monitor_t`), and falls back to Bluetooth LE GATT with a 300ms UUID grace window when off Wi-Fi.
- **End-to-end local encryption**: Ephemeral P-256 ECDH + RFC 5869 HKDF-SHA256 + 6-digit SAS pairing confirmation + Encrypt-then-MAC (`AES-256-CTR` + 128-bit `HMAC-SHA256`), replay window validation, and failover deduplication — see [protocol/SPEC.md](protocol/SPEC.md).
- **Android 9–16 caller ID handling**: Handles Android 9+'s double `RINGING` broadcast seamlessly (updating the macOS call HUD in place once the number/contact resolves), ignores outgoing calls, and enriches caller names from `CATEGORY_CALL` notifications if `READ_CALL_LOG` isn't granted.
- **Zero-bloat update check**: Checks GitHub Releases (`v1.3.0 · Check for Updates…`) on both macOS and Android and opens the latest release in your browser whenever a newer version ships.

---

## Installation & Pairing

### 1. macOS (macOS 13+, Apple Silicon & Intel)
**Option A — Homebrew (Recommended for easy updates):**
```bash
brew install --cask mustafasahin0/tap/ringbar
```
Update anytime with `brew upgrade --cask ringbar`.

**Option B — Download Release DMG:**
1. Download [`RingBar-1.3.0-universal.dmg`](https://github.com/mustafasahin0/RingBar/releases/latest/download/RingBar-1.3.0-universal.dmg) from [Releases](https://github.com/mustafasahin0/RingBar/releases/latest).
2. Open the DMG and drag **RingBar.app** into **Applications**.
3. Launch **RingBar** and enable **Allow Notifications (Banners)** in **System Settings → Notifications → RingBar**, plus allow **Local Network** and **Bluetooth** prompts.

> **First launch (unsigned open-source build):** Because this free project is ad-hoc signed rather than notarized with a paid Apple Developer account, macOS may ask you to approve it once via **System Settings → Privacy & Security → Open Anyway** (or right-click `RingBar.app` → **Open**).

### 2. Android (Android 8.0+ / API 26–35+)
1. Download and install [`RingBar-1.3.0.apk`](https://github.com/mustafasahin0/RingBar/releases/latest/download/RingBar-1.3.0.apk) (48 KB) from [Releases](https://github.com/mustafasahin0/RingBar/releases/latest) (or via `adb install dist/RingBar.apk`).
2. Open **RingBar** and complete the 5-item **Setup Checklist**:
   - **Notification Access** *(On Android 13+, open App Info → ⋮ → Allow restricted settings first if grayed out)*
   - **Phone & Call Log** *(required on Android 9+ to read incoming caller numbers)*
   - **Contacts** *(resolves caller name on-device)*
   - **Bluetooth** *(enables automatic off-Wi-Fi fallback)*
   - **Unrestricted Battery** *(prevents Doze delivery delays)*
3. Under **Forwarding**, customize **Only Selected Apps** (**Choose Apps…**), **Only When Phone Is Locked**, and **Skip Silent Notifications**.

> **Android 15/16 OTP Note:** Android 15+ redacts 2FA/OTP verification codes as *"Sensitive notification content hidden"* for third-party notification listeners. Normal messages show in full automatically. To mirror OTP codes too, grant once via USB Debugging:
> ```bash
> adb shell cmd appops set --user 0 com.ringbar.android RECEIVE_SENSITIVE_NOTIFICATIONS allow
> ```

### 3. Pair Once (Wi-Fi + Bluetooth)
1. On macOS, click the RingBar menu bar icon → **Pair Android Phone…**.
2. On Android, tap **Scan for Nearby Macs** (or enter the manual `IP:Port` shown on Mac).
3. Verify the **6-digit code** matches on both screens and click **Approve & Pair** on macOS. You only need to pair once — both Wi-Fi and automatic Bluetooth LE fallback share the same encrypted key.

---

## Build from Source

```bash
git clone https://github.com/mustafasahin0/RingBar.git
cd RingBar

# macOS tests + Universal app & DMG (Xcode Command Line Tools)
make -C macos test
./scripts/build-macos.sh --universal --dmg

# One-time Android CLI SDK setup (OpenJDK 17 + Android SDK 35 via Homebrew)
./scripts/setup-android-env.sh

# Android JVM unit tests + R8-minified Pure Java APK
./scripts/build-android.sh

# Live Objective-C (macOS) <-> Pure Java (Android) encrypted TCP interop test
./scripts/verify-interop.sh
```

### Cutting a New Release
1. Bump `CFBundleShortVersionString` / `CFBundleVersion` in [macos/Resources/Info.plist](macos/Resources/Info.plist) and `versionName` / `versionCode` in [android/app/build.gradle](android/app/build.gradle).
2. Commit, tag, and push (`git tag -a v1.3.0 -m "RingBar v1.3.0" && git push origin main --tags`).
3. GitHub Actions automatically verifies versions, tests, `otool -L` and size guardrails, and publishes `RingBar-<ver>-universal.dmg`, `RingBar-<ver>.apk`, and `SHA256SUMS.txt`. *(Add `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD` secrets in GitHub for consistent in-place Android upgrades across releases.)*

---

## License

MIT — see [LICENSE](LICENSE).
