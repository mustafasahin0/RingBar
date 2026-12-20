# RingBar

<p align="center">
  <img src="docs/preview.png" alt="RingBar macOS floating incoming call banner and notification mirror" width="100%" />
</p>

An ultra-lightweight, privacy-first **macOS + Android** companion app that notifies macOS in real time when your Android phone rings (showing caller name & phone number in a floating non-focus-stealing HUD banner) and mirrors Android app notifications into native macOS Notification Center.

- **Website & Interactive Demo**: https://mustafasahin0.github.io/RingBar/
- **Downloads (macOS Universal DMG & Android APK)**: https://github.com/mustafasahin0/RingBar/releases/latest

---

## Verified Footprint (v1.1.0)

| Platform | Implementation | Build Size | Idle RAM | Idle CPU |
| :--- | :--- | :--- | :--- | :--- |
| **macOS** (`RingBar.app`) | **Pure Objective-C + C** (zero Swift runtime, zero third-party libs, lazy UI teardown) | **158 KB** arm64 / **401 KB** CI Universal (**1.7 MB** `.dmg` w/ Retina icon) | **8.5 MB** physical footprint (measured) | **0.0%** (measured) |
| **Android** (`RingBar.apk`) | **Pure Java + Android Framework** (zero Kotlin stdlib, zero AndroidX/Compose, R8 full-mode) | **42 KB** signed release `.apk` | OS baseline (~10–18 MB PSS est., zero bitmaps/DB) | Event-driven (no idle polling) |

---

## Key Features

- **Live Incoming Call Banner on macOS (Notify-Only)**: Displays a floating non-activating HUD banner (won't steal keyboard focus or interrupt fullscreen apps) with caller name (resolved from Android Contacts), phone number, transport badge (`Wi-Fi` / `Bluetooth`), optional ring chime, and automatic dismissal the moment you answer, end, or miss the call on your phone. *(Calls are answered or declined on your phone; macOS includes a local `×` button to hide the banner.)*
- **App Notification Mirroring & Per-App Allowlist**: Forwards Android app notifications to native macOS Notification Center (grouped per app), lets you pick **only the apps you want** (e.g., Messages, WhatsApp, Phone, Slack) with zero icon/bitmap RAM overhead, filters ongoing/silent clutter, and automatically removes notifications on macOS when dismissed on Android.
- **Encrypted Local Wi-Fi + Automatic Bluetooth LE Fallback**:
  - Primary: Local Wi-Fi via Bonjour/mDNS (`_ringbar._tcp`) + short-lived on-demand TCP sockets.
  - Fallback: Automatic Bluetooth LE GATT fallback when your phone is on cellular or isolated Wi-Fi — zero idle BLE scanning.
- **End-to-End Local Security**: Ephemeral P-256 ECDH + HKDF-SHA256 + 6-digit SAS pairing confirmation + Encrypt-then-MAC (`AES-256-CTR` + `HMAC-SHA256`), replay window check, and failover deduplication. Nothing ever leaves your local Wi-Fi or Bluetooth link.
- **Zero-Bloat Update Checking**:
  - macOS checks GitHub Releases out-of-process via `/usr/bin/curl -sI` (never loads `CFNetwork` into RAM).
  - Android performs a lightweight `HEAD`-only redirect check when opened or when you tap **Check for Updates**.

---

## Quick Start

### 1. Install on macOS
1. Download `RingBar-<version>-universal.dmg` from [GitHub Releases](https://github.com/mustafasahin0/RingBar/releases/latest) and drag `RingBar.app` into `/Applications`.
2. Open `RingBar.app` (ad-hoc signed open-source build — if Gatekeeper asks, approve once in **System Settings → Privacy & Security → Open Anyway**).
3. Enable **Allow Notifications (Banners)** in **System Settings → Notifications → RingBar**, and allow Local Network & Bluetooth permissions.

### 2. Install on Android
1. Download and install `RingBar-<version>.apk` (42 KB) from [GitHub Releases](https://github.com/mustafasahin0/RingBar/releases/latest) (or `adb install dist/RingBar.apk`).
2. Complete the 5-item **Setup Checklist**:
   - **Notification Access** *(On Android 13+, tap App Info → ⋮ → Allow restricted settings first if grayed out)*
   - **Phone & Call Log** *(required on Android 9+ to read incoming caller numbers)*
   - **Contacts** *(resolves caller name on-device)*
   - **Bluetooth** *(enables automatic off-Wi-Fi fallback)*
   - **Unrestricted Battery** *(prevents Doze delays)*

### 3. Pair Mac & Android
1. On macOS, click the RingBar menu bar icon → **Pair Android Phone…**.
2. On Android, tap **Scan for Nearby Macs** (discovers via Wi-Fi and Bluetooth simultaneously) — or enter your Mac's manual `IP:Port`.
3. Verify the **6-digit code** matches on both screens and click **Approve & Pair** on macOS. You only need to pair once; both Wi-Fi and Bluetooth fallback share the same key.

> **Android 15/16 OTP Note**: Android 15+ redacts 2FA/OTP verification codes as *"Sensitive notification content hidden"* for third-party notification listeners. Normal messages show in full automatically. If you want OTPs mirrored too, run once via USB Debugging:
> ```bash
> adb shell cmd appops set --user 0 com.ringbar.android RECEIVE_SENSITIVE_NOTIFICATIONS allow
> ```

---

## Building, Testing & Releasing From Source

```bash
# 1. macOS unit & loopback TCP tests + universal .app & .dmg build
make -C macos test
./scripts/build-macos.sh --universal --dmg

# 2. One-time Android toolchain setup (OpenJDK 17 + Android CLI SDK 35 via Homebrew)
./scripts/setup-android-env.sh

# 3. Android JVM unit tests + signed R8-minified Pure Java APK build
./scripts/build-android.sh

# 4. Live cross-runtime Objective-C (macOS) <-> Pure Java (Android) TCP interop test
./scripts/verify-interop.sh
```

### Cutting a New GitHub Release
1. Update `CFBundleShortVersionString` in [macos/Resources/Info.plist](macos/Resources/Info.plist) and `versionName` / `versionCode` in [android/app/build.gradle](android/app/build.gradle).
2. Commit, tag, and push:
   ```bash
   git tag -a v1.0.0 -m "RingBar v1.0.0"
   git push origin main --tags
   ```
3. GitHub Actions automatically verifies versions, guardrails, and tests, then publishes `RingBar-<ver>-universal.dmg`, `RingBar-<ver>.apk`, and `SHA256SUMS.txt` to GitHub Releases.

*(Optional: For seamless in-place Android APK upgrades across future CI releases, add `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD` to GitHub repository secrets.)*

---

## License

MIT License — see [LICENSE](LICENSE).
