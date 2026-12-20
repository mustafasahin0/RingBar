# AGENTS.md — RingBar

Guide for coding agents and contributors working on **RingBar** — an ultra-lightweight, privacy-first **macOS (Pure Objective-C + C)** and **Android (Pure Java)** companion app that mirrors live incoming Caller ID and Android app notifications over encrypted Local Wi-Fi with automatic Bluetooth LE fallback.

---

## Non-Negotiable Engineering Guardrails

Every change MUST preserve RingBar's zero-bloat architecture (enforced in `.github/workflows/ci.yml` and `.github/workflows/release.yml`):

### macOS (`macos/`)
- **Pure Objective-C + C only** (`clang`, `-Wall -Wextra -Werror -Oz -flto -fvisibility=hidden -Wl,-dead_strip`, `minOS 13.0`, `LSUIElement = true`).
- **Forbidden**: Swift, SwiftUI, Electron, third-party dependencies, `NSURLSession` / `CFNetwork`, `NSSound`, `NSRegularExpression` (ICU tables), persistent polling timers, or Dock icons.
- **Allowed linked libraries only** (`otool -L` CI check): `AppKit`, `CoreBluetooth`, `CoreFoundation`, `Foundation`, `Network`, `QuartzCore`, `Security`, `ServiceManagement`, `UserNotifications`, `libobjc.A`, `libSystem.B`.
- **Targets & CI Caps**: Universal binary (`arm64` + `x86_64`) **≤ 500 KB** (`512,000 B`), **`0.0%` idle CPU**, **`~12 MB` idle physical footprint** (`0.1%` MEM).

### Android (`android/`)
- **Pure Java 17 + native Android Framework APIs only** (`minSdk 26`, `targetSdk 35`, R8 full mode, zero runtime dependencies in `android/app/build.gradle`).
- **Forbidden**: Kotlin stdlib, AndroidX, Material, Compose, OkHttp/Retrofit, QR/camera libraries, `QUERY_ALL_PACKAGES`, persistent foreground services, always-on BLE scanning, icon bitmaps in RAM, and non-timing-out `Executors.newSingleThreadExecutor()`.
- **Targets & CI Caps**: Signed release APK **≤ 100 KB** (`102,400 B`), **`0` idle RingBar worker threads**, **`~5.9 MB` background service PSS**, **`0.0%` idle CPU**.

---

## Repository Map

- `protocol/SPEC.md` & `protocol/test-vectors.json` — Canonical wire/crypto spec (P-256 ECDH, RFC 5869 HKDF-SHA256, 6-digit SAS, AES-256-CTR + 128-bit HMAC-SHA256, TCP framing, BLE chunking) and independent cross-runtime vectors.
- `macos/src/` — `RBCrypto`, `RBProtocol`, `RBStore`, `RBEventRouter`, `RBLanServer`, `RBBleServer`, `RBCallBanner`, `RBNotifier`, `RBPairingWindow`, `RBStatusBar`, `RBUpdater`, `RBAppDelegate`, `main.m`.
- `macos/tests/test_ringbar.m` — Unit, vector, port fallback, OTP extraction, and loopback TCP tests.
- `macos/Resources/` — `Info.plist`, official Apple `iconutil` `AppIcon.icns`.
- `android/app/src/main/java/com/ringbar/android/` — `crypto/` (`RingCrypto`, `PairingStore`), `protocol/` (`Protocol`), `transport/` (`LanTransport`, `BleTransport`, `TransportManager`), `call/` (`CallStateTracker`, `CallStateReceiver`), `service/` (`NotificationFilter`, `RingNotificationService`), `update/` (`UpdateChecker`), `ui/` (`MainActivity`).
- `android/app/src/test/java/com/ringbar/android/ProtocolAndCallTests.java` — JVM unit & shared vector tests.
- `scripts/` — `build-macos.sh`, `build-android.sh`, `verify-interop.sh`, `setup-android-env.sh`, `make_docs_assets.m`.
- `docs/` — GitHub Pages site (`index.html`, `llms.txt`, `icon.png`, `preview.png`, `robots.txt`, `sitemap.xml`).
- `CHANGELOG.md` — Source of truth for GitHub Release notes (auto-extracted by `.github/workflows/release.yml`).

---

## Runtime Pitfalls (Do Not Regress)

1. **Never use `NSSound` on macOS**: Calling `[NSSound soundNamed:]` dynamically `dlopen`s `CoreAudio.component`, AudioUnits, and HAL threads permanently into RingBar's process (~10–15 MB dirty RAM). Always play system sounds out-of-process via `posix_spawn("/usr/bin/afplay", ...)` in `RBCallBanner.m`, using `waitid(WEXITED | WNOWAIT)` before clearing `_activeSoundPid` and reaping via `waitpid` (zero zombies, zero PID-reuse race).
2. **Never load `CFNetwork` on macOS**: Update checks run out-of-process via `posix_spawn("/usr/bin/curl", ["--proto", "=https", "--max-redirs", "0", "-sI", ...])` in `RBUpdater.m`.
3. **Keep UI lazy and trim heap**: `RBCallBanner` and `RBPairingWindow` must be created lazily and fully released on dismiss/close followed by `malloc_zone_pressure_relief(NULL, 0)` (also call after `menuDidClose:`, `NSAlert`, and update checks).
4. **Never hand-pack `AppIcon.icns`**: Finder List View (16px/32px) renders black without Apple ARGB PackBits (`ic04`/`ic05`). Always generate `macos/Resources/AppIcon.icns` via `scripts/make_docs_assets.m` + `iconutil -c icns`.
5. **Android hot-path order & zero idle threads**:
   - Keep `PairingStore`'s `PairedMac` and `androidId` cached in memory (`volatile`) to avoid per-alert `AndroidKeyStore` Binder IPC + AES-GCM unwrapping.
   - In `RingNotificationService.onNotificationPosted()`, run dialer `CATEGORY_CALL`, `O(1)` allowlist, ongoing flags, unlocked-phone (`isInteractive() && !isKeyguardLocked()`), and importance checks **before** extracting notification `Bundle` extras.
   - Guard `importance < 0` (`IMPORTANCE_UNSPECIFIED = -1000`) so unspecified channels are never wrongly suppressed.
   - Use `allowCoreThreadTimeOut(true)` on every Android `Executor` (`TransportManager.worker`, `MainActivity.updateExecutor`) so idle RingBar worker threads drop to `0`.
   - Keep `ReachabilityBackoff` (25s away-from-Mac backoff) bypassed for high-priority events (calls & manual pings) and reset on Wi-Fi reconnect.
6. **Protocol & deduplication identity**: Keep `id` (`eventId`) unique per packet and `notifKey` stable per notification thread so repeated messages in the same SMS/chat thread and removal sync aren't dropped by `RBEventRouter`'s 128-item dedupe LRU. Never break bit-exact compatibility with `protocol/test-vectors.json`.
7. **macOS BLE & notify-only scope**: macOS rotates BLE RPA and may advertise its hostname instead of `RB-<shortMacId>` — preserve the unique 128-bit `BLE_SERVICE_UUID` scan fallback in `BleTransport.java`. RingBar is strictly **notify-only**; never add persistent reverse Mac→Phone sockets or imply call-answering control in UI/docs.

---

## Build, Test & Verification Commands

```bash
# macOS unit, vector, port fallback & loopback TCP tests
make -C macos test

# macOS universal app bundle + DMG + library check
./scripts/build-macos.sh --universal --dmg
otool -L dist/RingBar.app/Contents/MacOS/RingBar

# Android JVM unit tests + R8-minified signed release APK
./scripts/build-android.sh

# Live Objective-C (macOS) <-> Pure Java (Android) encrypted TCP interop test
./scripts/verify-interop.sh
```

For macOS RAM/CPU checks after UI/chime changes, measure a settled process via `vmmap -summary <pid>` (`Physical footprint`) and `ps -o pid,pcpu,pmem,rss -p <pid>`, confirming zero `CoreAudio.component` regions.

---

## Release & Documentation Checklist

1. Bump version in **both** `macos/Resources/Info.plist` (`CFBundleShortVersionString` / `CFBundleVersion`) and `android/app/build.gradle` (`versionName` / `versionCode`).
2. Add a matching `## [X.Y.Z] - YYYY-MM-DD` section at the top of `CHANGELOG.md` (auto-published by `.github/workflows/release.yml`).
3. Update download links, version strings, and strictly measured metrics in `README.md`, `docs/index.html`, and `docs/llms.txt` — keep zero drift on capabilities and sizes.
4. For user-facing changes, build and test locally on macOS + Android before committing, pushing, and tagging (`git tag -a vX.Y.Z -m "RingBar vX.Y.Z" && git push origin main vX.Y.Z`).
