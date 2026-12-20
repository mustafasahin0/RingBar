<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="RingBar App Icon" />
</p>

<h1 align="center">RingBar</h1>

<p align="center">
  A free, open-source, ultra-lightweight native macOS menu bar &amp; Android companion app for live incoming Caller ID and app notification mirroring.<br/>
  Pure Objective-C + Pure Java · 8.5 MB macOS RAM · 0.0% idle CPU · 42 KB Android APK · Encrypted Wi-Fi + Bluetooth LE fallback · Zero dependencies.
</p>

<p align="center">
  <a href="https://github.com/mustafasahin0/RingBar/releases/latest/download/RingBar-1.1.0-universal.dmg"><strong>Download macOS DMG (Universal)</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/mustafasahin0/RingBar/releases/latest/download/RingBar-1.1.0.apk"><strong>Download Android APK (42 KB)</strong></a>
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
| **macOS Physical Memory (`footprint`)** | **8.5 MB** (measured) | 80 – 300+ MB |
| **macOS Idle CPU** | **0.0%** (measured) | 0.5% – 4.0% |
| **macOS Binary Size** | **158 KB** `arm64` / **401 KB** Universal | 20 – 180 MB |
| **Android Signed APK Size** | **42 KB** (Pure Java + R8) | 15 – 50 MB |
| **Third-Party Dependencies / Cloud Servers** | **0** | Many / Cloud relay |
| **Dock Icon / Polling Daemons** | **None** (`LSUIElement`) | Often present |

### How It Stays Ultra-Light
- **Pure Objective-C + C on macOS (Zero Swift / SwiftUI / `CFNetwork`)**: Links only Apple's core OS frameworks (`AppKit`, `Network`, `CoreBluetooth`, `UserNotifications`, `Security`, `ServiceManagement`, `QuartzCore`). Both the floating call `NSPanel` and pairing `NSWindow` are **created lazily on demand and fully deallocated on close**, with `malloc_zone_pressure_relief` trimming transient pages.
- **Pure Java + R8 Full Mode on Android (Zero Kotlin / AndroidX / Compose)**: Uses only native Android Framework APIs (`NotificationListenerService`, `NsdManager`, `BluetoothGatt`, `javax.crypto`, `org.json`). Zero bitmap/icon caching — even the searchable **Choose Apps** picker is text-only and garbage-collected on close.
- **100% Event-Driven Radio & Per-App Early Filtering**: No polling loops, no persistent foreground service, and no always-on BLE scanning. Unselected apps are dropped in `O(1)` inside Android's `NotificationListenerService` before text extraction, encryption, or any Wi-Fi/BLE wakeup.
- **Zero-Overhead Update Check**: macOS runs a single out-of-process `/usr/bin/curl` strict-HTTPS `HEAD` check (never loads `CFNetwork` into RAM); Android runs a matching `HEAD`-only check on-demand inside the setup screen.

---

## Features

- **Menu bar only (`LSUIElement`)**: Renders the crisp native vector RingBar logo in your macOS menu bar (monochrome template in idle, diagonal slash when paused, vibrant green while ringing) with a lazy-built dropdown menu and no Dock icon.
- **Live floating incoming call banner (notify-only)**: Non-activating macOS `NSPanel` HUD stays visible over regular and fullscreen apps without stealing keyboard focus, showing your Android Contact name, phone number, transport badge (`Wi-Fi` / `Bluetooth`), optional soft chime, and instant auto-dismiss when you answer, end, or miss the call on your phone (plus a local `×` button to hide the banner).
- **Native macOS Notification Center alerts**: Mirrors Android app notifications directly into macOS Notification Center grouped per app, skips ongoing/silent system clutter, posts missed-call alerts, and automatically removes notifications on macOS when dismissed on Android.
- **Per-app notification allowlist**: Toggle **Only Selected Apps** on Android and pick the exact apps you want forwarded (e.g., Messages, WhatsApp, Phone, Slack, Gmail) via a fast searchable text-only picker — zero extra RAM on macOS or Android.
- **Local Wi-Fi primary + automatic Bluetooth LE fallback**: Uses Bonjour/mDNS (`_ringbar._tcp`) + short-lived on-demand TCP sockets on the same Wi-Fi, automatically falling back to Bluetooth LE GATT when your phone is on cellular or isolated Wi-Fi.
- **End-to-end local encryption**: Ephemeral P-256 ECDH + RFC 5869 HKDF-SHA256 + 6-digit SAS pairing confirmation + Encrypt-then-MAC (`AES-256-CTR` + 128-bit `HMAC-SHA256`), replay window validation, and failover deduplication — see [protocol/SPEC.md](protocol/SPEC.md).
- **Android 9–16 caller ID handling**: Handles Android 9+'s double `RINGING` broadcast seamlessly (updating the macOS call HUD in place once the number/contact resolves), ignores outgoing calls, and enriches caller names from `CATEGORY_CALL` notifications if `READ_CALL_LOG` isn't granted.
- **Zero-bloat update check**: Checks GitHub Releases (`v1.1.0 · Check for Updates…`) on both macOS and Android and opens the latest release in your browser whenever a newer version ships.

---

## Installation & Pairing

### 1. macOS (macOS 13+, Apple Silicon & Intel)
1. Download [`RingBar-1.1.0-universal.dmg`](https://github.com/mustafasahin0/RingBar/releases/latest/download/RingBar-1.1.0-universal.dmg) from [Releases](https://github.com/mustafasahin0/RingBar/releases/latest).
2. Open the DMG and drag **RingBar.app** into **Applications**.
3. Launch **RingBar** and enable **Allow Notifications (Banners)** in **System Settings → Notifications → RingBar**, plus allow **Local Network** and **Bluetooth** prompts.

> **First launch (unsigned open-source build):** Because this free project is ad-hoc signed rather than notarized with a paid Apple Developer account, macOS may ask you to approve it once via **System Settings → Privacy & Security → Open Anyway** (or right-click `RingBar.app` → **Open**).

### 2. Android (Android 8.0+ / API 26–35+)
1. Download and install [`RingBar-1.1.0.apk`](https://github.com/mustafasahin0/RingBar/releases/latest/download/RingBar-1.1.0.apk) (42 KB) from [Releases](https://github.com/mustafasahin0/RingBar/releases/latest) (or via `adb install dist/RingBar.apk`).
2. Open **RingBar** and complete the 5-item **Setup Checklist**:
   - **Notification Access** *(On Android 13+, open App Info → ⋮ → Allow restricted settings first if grayed out)*
   - **Phone & Call Log** *(required on Android 9+ to read incoming caller numbers)*
   - **Contacts** *(resolves caller name on-device)*
   - **Bluetooth** *(enables automatic off-Wi-Fi fallback)*
   - **Unrestricted Battery** *(prevents Doze delivery delays)*
3. Optionally toggle **Only Selected Apps** under **Forwarding** and tap **Choose Apps…** to mirror only chosen apps.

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
2. Commit, tag, and push (`git tag -a v1.2.0 -m "RingBar v1.2.0" && git push origin main --tags`).
3. GitHub Actions automatically verifies versions, tests, `otool -L` and size guardrails, and publishes `RingBar-<ver>-universal.dmg`, `RingBar-<ver>.apk`, and `SHA256SUMS.txt`. *(Add `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD` secrets in GitHub for consistent in-place Android upgrades across releases.)*

---

## License

MIT — see [LICENSE](LICENSE).
