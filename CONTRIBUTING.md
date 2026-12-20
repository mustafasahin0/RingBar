# Contributing to RingBar

Thanks for your interest in contributing to **RingBar**!

## Design Philosophy

RingBar is intentionally engineered to stay at each platform's native resource floor:

- **macOS**: Pure Objective-C + C (`LSUIElement`, no Swift, no SwiftUI, no Electron, no `CFNetwork` or `NSSound`/`CoreAudio` in RAM, universal binary ≤ 500 KB, `0.0%` idle CPU).
- **Android**: Pure Java 17 + native Android Framework APIs only (no Kotlin stdlib, no AndroidX/Compose, no third-party dependencies, APK ≤ 100 KB, `0` idle worker threads).
- **Scope**: Strictly **notify-only** and local-only (encrypted Wi-Fi + Bluetooth LE fallback, zero cloud servers).

Before writing code, please read [AGENTS.md](AGENTS.md) for the complete CI guardrails, allowed libraries, and runtime pitfalls.

---

## Before Opening a Pull Request

- For bug fixes and small improvements, feel free to open a PR directly.
- For new features or wire-protocol changes (`protocol/SPEC.md`), please open an issue first so we can align on scope and resource impact.
- Keep PRs focused and make sure docs (`README.md`, `docs/`) stay truthful if user-facing behavior changes.

---

## Local Development & Verification

Prerequisites: macOS 13+ with Xcode Command Line Tools (`clang`), plus OpenJDK 17 and Android SDK 35 (run `./scripts/setup-android-env.sh` once on macOS).

Run all checks locally before submitting a PR:

```bash
# macOS unit, crypto vector, port fallback & loopback TCP tests
make -C macos test

# macOS universal app bundle + library check
./scripts/build-macos.sh --universal
otool -L dist/RingBar.app/Contents/MacOS/RingBar

# Android JVM unit tests + R8-minified signed APK (<= 100 KB)
./scripts/build-android.sh

# Live Objective-C (macOS) <-> Pure Java (Android) encrypted TCP interop test
./scripts/verify-interop.sh
```

Every PR must pass `.github/workflows/ci.yml` (`-Wall -Wextra -Werror`, `otool -L` allowlist, binary/APK size caps, unit tests, and live interop).

---

## Reporting Bugs & Security Issues

- **Bugs**: Open a GitHub Issue with your macOS version, Android device & OS version, RingBar version, transport (`Wi-Fi` or `Bluetooth`), and clear reproduction steps.
- **Security vulnerabilities**: Please report privately via [SECURITY.md](SECURITY.md) instead of opening a public issue.
