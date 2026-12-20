# RingBar Wire & Cryptography Protocol Specification (v1)

RingBar uses a compact, zero-dependency binary wire protocol shared identically between the **Pure Objective-C + C macOS app** and the **Pure Java Android app**, supporting both **Local Wi-Fi (TCP + mDNS/Bonjour)** and **Bluetooth Low Energy (BLE GATT)** transports.

---

## 1. Discovery & Transport Constants

### Local Wi-Fi (mDNS / Bonjour)
- **Service Type**: `_ringbar._tcp` (Android `NsdManager`: `_ringbar._tcp.`)
- **TXT Record Keys**:
  - `v`: `"1"` (protocol version)
  - `id`: 16-character lowercase hex Mac device ID (8 random bytes)
  - `name`: UTF-8 Mac display name (truncated to 48 bytes if longer)

### Bluetooth Low Energy (BLE GATT)
- **Service UUID**: `7B3F4A10-9C2E-4D85-B1A4-6E2F90C15201`
- **RX Characteristic (Android → Mac, Write / WriteWithoutResponse)**: `7B3F4A10-9C2E-4D85-B1A4-6E2F90C15202`
- **TX Characteristic (Mac → Android, Notify)**: `7B3F4A10-9C2E-4D85-B1A4-6E2F90C15203`
- **Client Characteristic Configuration Descriptor (CCCD)**: `00002902-0000-1000-8000-00805F9B34FB`
- **Advertised Local Name**: `RB-<first 8 hex chars of macId>` (e.g., `RB-a1b2c3d4`)
  - *Note*: macOS rotates its BLE Resolvable Private Address (RPA) every ~15 minutes and strips `CBAdvertisementDataServiceDataKey`. Advertising the Service UUID + `RB-<shortMacId>` allows Android to find the paired Mac reliably via hardware-offloaded `ScanFilter` even across RPA rotations.

---

## 2. Transport Framing

### TCP Framing
Each logical packet is prefixed with a 4-byte big-endian unsigned length:
```text
+--------------------+-------------------------+
| uint32_be length   | wire packet (length B)  |
+--------------------+-------------------------+
```
- Valid length range: `2 <= length <= 65536` (64 KiB cap protects memory).

### BLE GATT Chunking
Every packet sent over `RX` (Write) or `TX` (Notify) is split into chunks of at most `maxPayload = max(16, negotiatedMtu - 3 - 4)` bytes:
```text
+---------+------------+-------------+-------+------------------------+
| msgSeq  | chunkIndex | totalChunks | flags | chunk payload (<=N B)  |
| (1 B)   | (1 B, 0..) | (1 B, 1..64)| (1 B) |                        |
+---------+------------+-------------+-------+------------------------+
```
- `msgSeq`: 0–255 wrapping counter incremented per logical message.
- `chunkIndex`: 0-based index (`0 <= chunkIndex < totalChunks`).
- `totalChunks`: `1 <= totalChunks <= 64`.
- `flags`: `0x00` (reserved).
- At negotiated MTU 517, `maxPayload = 510` bytes, so typical call/notification packets fit in **1 single BLE chunk**.

---

## 3. Wire Packet Envelope

All packets begin with a 2-byte prefix:
- `byte 0`: `version` = `0x01`
- `byte 1`: `msgType`:
  - `0x01` — `PAIR_HELLO` (Android → Mac, plaintext JSON)
  - `0x02` — `PAIR_CHALLENGE` (Mac → Android, plaintext JSON)
  - `0x03` — `PAIR_RESULT` (Mac → Android, encrypted envelope)
  - `0x10` — `ENCRYPTED_EVENT` (Android → Mac, encrypted envelope)
  - `0x11` — `ENCRYPTED_ACK` (Mac → Android, encrypted envelope)

### Plaintext Pairing Packets (`0x01`, `0x02`)
```text
+---------+---------+---------------------------+
| 0x01    | msgType | UTF-8 JSON bytes          |
+---------+---------+---------------------------+
```
- `PAIR_HELLO` (`0x01`):
  ```json
  {"deviceId":"1122334455667788","deviceName":"Pixel 9","pubKey":"<base64 of 65B X9.63 P-256 pubkey>"}
  ```
- `PAIR_CHALLENGE` (`0x02`):
  ```json
  {"deviceId":"a1b2c3d4e5f60708","deviceName":"MacBook Pro","pubKey":"<base64 of 65B X9.63 P-256 pubkey>"}
  ```

### Encrypted Envelope (`0x03`, `0x10`, `0x11`)
Encrypt-then-MAC using **AES-256-CTR + HMAC-SHA256 (128-bit tag)**:
```text
+---------+---------+-------------+-----------+----------------+------------+
| version | msgType | senderId    | iv        | ciphertext     | tag        |
| (1 B)   | (1 B)   | (8 B raw)   | (16 B)    | (N B)          | (16 B)     |
+---------+---------+-------------+-----------+----------------+------------+
|<-------- header / AAD (10 B) --->|
```
- `senderId`: 8 raw bytes decoded from sender's 16-hex `deviceId`.
- `iv`: 16 cryptographically random bytes per packet.
- `ciphertext`: `AES-256-CTR(encKey, iv, plaintext)` using big-endian 128-bit counter increment (`kCCModeOptionCTR_BE` on macOS `CommonCrypto`; `AES/CTR/NoPadding` on Android JCA).
- `tag`: first 16 bytes of `HMAC-SHA256(macKey, header || iv || ciphertext)`.
- **Verification rule**: Receivers MUST verify `tag` in constant time (`timingsafe_bcmp` / `MessageDigest.isEqual`) strictly **before** decrypting `ciphertext`.

---

## 4. Pairing Cryptography (P-256 ECDH + HKDF-SHA256 + 6-Digit SAS)

1. Both devices generate an ephemeral NIST **P-256 (`secp256r1`)** keypair.
2. Public keys are encoded as 65-byte uncompressed ANSI X9.63: `0x04 || X (32B BE) || Y (32B BE)`.
3. Both devices compute the 32-byte raw big-endian ECDH shared secret `Z`.
4. Both devices run RFC 5869 **HKDF-SHA256**:
   - `salt` = `Q_M (65 bytes) || Q_A (65 bytes)` (130 bytes: Mac public key followed by Android public key).
   - `info` = UTF-8 bytes of `"RingBar-v1|" + macIdHexLower + "|" + androidIdHexLower`.
   - `PRK` = `HMAC-SHA256(key = salt, data = Z)`.
   - `OKM` = `HKDF-Expand(PRK, info, 68)`:
     - `encKey` = `OKM[0..31]` (32 bytes)
     - `macKey` = `OKM[32..63]` (32 bytes)
     - `sasRaw` = unsigned 32-bit big-endian integer from `OKM[64..67]`
     - `sasCode` = `sasRaw % 1_000_000`, formatted as 6 zero-padded decimal digits (`"%06u"`, displayed as `"XXX XXX"`).
5. Both screens display the 6-digit SAS code. Once the user clicks **Approve** on macOS, macOS sends `PAIR_RESULT` (`0x03`) encrypted with `(encKey, macKey)`:
   - Approved: `{"approved":true,"macId":"...","macName":"..."}`
   - Rejected: `{"approved":false,"reason":"rejected"}`
6. Both devices persist `(peerId, peerName, encKey, macKey)` securely (macOS: `0600` file in `~/Library/Application Support/RingBar/state.json`; Android: wrapped by Android `KeyStore` AES-GCM master key in `MODE_PRIVATE` SharedPreferences).

---

## 5. Event & ACK JSON Schemas

### Incoming Call (`0x10`, `type: "call"`)
```json
{
  "id": "call-1766205922000-1",
  "type": "call",
  "state": "ringing",
  "number": "+15551234567",
  "name": "Alice Smith",
  "ts": 1766205922000
}
```
- `state`: `"ringing"` | `"answered"` | `"missed"` | `"ended"`
- Multiple `"ringing"` updates may share a call session (e.g., Android 9+ initial null-number broadcast followed by enriched caller ID); macOS updates the live call banner in place.

### App Notification (`0x10`, `type: "notification"`)
```json
{
  "id": "n-a8f31c90",
  "type": "notification",
  "action": "posted",
  "app": "WhatsApp",
  "pkg": "com.whatsapp",
  "title": "Alice",
  "text": "Hey, are you free?",
  "ts": 1766205922000
}
```
- `action`: `"posted"` | `"removed"`

### Ping (`0x10`, `type: "ping"`)
```json
{
  "id": "ping-1766205922000",
  "type": "ping",
  "ts": 1766205922000
}
```

### Acknowledgement (`0x11`)
```json
{
  "ackId": "call-1766205922000-1",
  "ok": true
}
```

### Replay & Failover Deduplication
- macOS validates `|nowMs - ts| <= 300_000` (±5 minutes) and keeps a bounded 128-entry LRU set of seen `id` values. Duplicate events (such as during Wi-Fi → BLE failover when an ACK is lost) still receive an `ENCRYPTED_ACK` but are not re-displayed.
