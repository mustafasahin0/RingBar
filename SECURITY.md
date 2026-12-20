# Security Policy

## Supported Versions

Security fixes are released on the latest `1.x` version of both the macOS and Android apps:

| Version | Supported |
| :--- | :---: |
| `1.2.x` (latest) | Yes |
| `< 1.2.0` | Upgrade to latest |

---

## Reporting a Vulnerability

**Please do not report security vulnerabilities through public GitHub issues.**

Instead, submit a private report through GitHub Security Advisories:

- **Private report**: https://github.com/mustafasahin0/RingBar/security/advisories/new

Please include:
- A clear description of the vulnerability and its potential impact.
- Affected platform(s) (macOS version, Android model/OS version, RingBar version) and transport (Wi-Fi or Bluetooth LE).
- Minimal reproduction steps or a proof-of-concept packet/trace if applicable.

You can expect an initial acknowledgment within **7 days** (best-effort for an open-source solo project), followed by coordinated remediation and a patched release before public disclosure.

---

## Security Architecture & Threat Model

RingBar is strictly local-only (zero cloud servers, zero accounts, zero telemetry):

- **Pairing**: Ephemeral NIST P-256 ECDH + RFC 5869 HKDF-SHA256 + 6-digit Short Authentication String (SAS) verified visually on both screens before approval (`protocol/SPEC.md`).
- **Transport Encryption**: Encrypt-then-MAC using `AES-256-CTR` + 128-bit `HMAC-SHA256`. Receivers verify the MAC in constant time (`timingsafe_bcmp` / `MessageDigest.isEqual`) strictly before decryption.
- **Replay Protection**: ±5-minute timestamp validation plus a bounded 128-entry deduplication LRU cache.
- **Local Key Storage**: macOS persists keys in `~/Library/Application Support/RingBar/state.json` with `0600` POSIX permissions; Android wraps keys using an `AndroidKeyStore` AES-GCM master key.
- **Update Checks**: Strict-HTTPS, zero-redirect `HEAD` checks against `https://github.com/mustafasahin0/RingBar/releases/latest` (out-of-process `/usr/bin/curl --proto =https --max-redirs 0 -sI` on macOS).

---

## Verifying Release Integrity

Every GitHub Release publishes a `SHA256SUMS.txt` alongside the macOS DMG and Android APK. Verify downloads locally before installing:

```bash
shasum -a 256 -c SHA256SUMS.txt
```

---

## Out of Scope

- **macOS Gatekeeper prompts**: Open-source builds are ad-hoc signed rather than notarized with a paid Apple Developer ID; macOS prompting for one-time *Open Anyway* approval is expected.
- **Compromised local user account / unlocked physical device**: RingBar relies on macOS and Android OS-level user and app sandboxing.
- **Android 15+ system OTP redaction**: Android intentionally hides sensitive 2FA notification bodies from third-party `NotificationListenerService` apps unless explicitly granted by the user via `adb`.
