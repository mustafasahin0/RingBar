package com.ringbar.android.crypto;

import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.security.AlgorithmParameters;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.SecureRandom;
import java.security.interfaces.ECPublicKey;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECParameterSpec;
import java.security.spec.ECPoint;
import java.security.spec.ECPrivateKeySpec;
import java.security.spec.ECPublicKeySpec;
import java.util.Arrays;
import java.util.Locale;

import javax.crypto.Cipher;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

public final class RingCrypto {

    public static final byte WIRE_VERSION = 0x01;
    public static final int HEADER_LEN = 10; // version(1) + msgType(1) + senderId(8)
    public static final int IV_LEN = 16;
    public static final int TAG_LEN = 16;

    private static final SecureRandom RNG = new SecureRandom();
    private static final char[] HEX = "0123456789abcdef".toCharArray();

    private RingCrypto() {}

    public static final class EphemeralKeyPair {
        public final PrivateKey privateKey;
        public final byte[] publicKeyX963; // 65 bytes: 0x04 || X(32) || Y(32)

        public EphemeralKeyPair(PrivateKey privateKey, byte[] publicKeyX963) {
            this.privateKey = privateKey;
            this.publicKeyX963 = publicKeyX963;
        }
    }

    public static final class DerivedKeys {
        public final byte[] encKey;  // 32 bytes
        public final byte[] macKey;  // 32 bytes
        public final String sasCode; // 6 digits, e.g. "021050"

        public DerivedKeys(byte[] encKey, byte[] macKey, String sasCode) {
            this.encKey = encKey;
            this.macKey = macKey;
            this.sasCode = sasCode;
        }

        public String formattedSasCode() {
            if (sasCode != null && sasCode.length() == 6) {
                return sasCode.substring(0, 3) + " " + sasCode.substring(3);
            }
            return sasCode;
        }
    }

    public static final class OpenedEnvelope {
        public final byte msgType;
        public final String senderIdHex;
        public final byte[] plaintext;

        public OpenedEnvelope(byte msgType, String senderIdHex, byte[] plaintext) {
            this.msgType = msgType;
            this.senderIdHex = senderIdHex;
            this.plaintext = plaintext;
        }
    }

    private static ECParameterSpec p256Params() throws GeneralSecurityException {
        AlgorithmParameters params = AlgorithmParameters.getInstance("EC");
        params.init(new ECGenParameterSpec("secp256r1"));
        return params.getParameterSpec(ECParameterSpec.class);
    }

    public static EphemeralKeyPair generateEphemeralKeyPair() throws GeneralSecurityException {
        KeyPairGenerator kpg = KeyPairGenerator.getInstance("EC");
        kpg.initialize(new ECGenParameterSpec("secp256r1"), RNG);
        KeyPair kp = kpg.generateKeyPair();
        byte[] x963 = encodePublicKeyX963((ECPublicKey) kp.getPublic());
        return new EphemeralKeyPair(kp.getPrivate(), x963);
    }

    public static EphemeralKeyPair importKeyPairFromScalar(byte[] publicX963, byte[] privateScalar)
            throws GeneralSecurityException {
        if (publicX963 == null || publicX963.length != 65 || privateScalar == null || privateScalar.length != 32) {
            throw new IllegalArgumentException("Invalid P-256 key lengths");
        }
        ECParameterSpec spec = p256Params();
        KeyFactory kf = KeyFactory.getInstance("EC");
        PrivateKey priv = kf.generatePrivate(new ECPrivateKeySpec(new BigInteger(1, privateScalar), spec));
        return new EphemeralKeyPair(priv, Arrays.copyOf(publicX963, publicX963.length));
    }

    public static byte[] encodePublicKeyX963(ECPublicKey pubKey) {
        ECPoint w = pubKey.getW();
        byte[] x = toFixed32(w.getAffineX());
        byte[] y = toFixed32(w.getAffineY());
        byte[] out = new byte[65];
        out[0] = 0x04;
        System.arraycopy(x, 0, out, 1, 32);
        System.arraycopy(y, 0, out, 33, 32);
        return out;
    }

    public static PublicKey decodePublicKeyX963(byte[] x963) throws GeneralSecurityException {
        if (x963 == null || x963.length != 65 || x963[0] != 0x04) {
            throw new IllegalArgumentException("Invalid X9.63 P-256 public key");
        }
        byte[] xBytes = Arrays.copyOfRange(x963, 1, 33);
        byte[] yBytes = Arrays.copyOfRange(x963, 33, 65);
        ECPoint point = new ECPoint(new BigInteger(1, xBytes), new BigInteger(1, yBytes));
        KeyFactory kf = KeyFactory.getInstance("EC");
        return kf.generatePublic(new ECPublicKeySpec(point, p256Params()));
    }

    public static byte[] computeECDHSharedSecret(PrivateKey privateKey, byte[] peerPublicX963)
            throws GeneralSecurityException {
        PublicKey peerPub = decodePublicKeyX963(peerPublicX963);
        KeyAgreement ka = KeyAgreement.getInstance("ECDH");
        ka.init(privateKey);
        ka.doPhase(peerPub, true);
        byte[] raw = ka.generateSecret();
        return toFixed32(new BigInteger(1, raw));
    }

    public static DerivedKeys deriveKeys(byte[] sharedSecret,
                                         byte[] macPublicX963,
                                         byte[] androidPublicX963,
                                         String macId,
                                         String androidId) throws GeneralSecurityException {
        if (sharedSecret.length != 32 || macPublicX963.length != 65 || androidPublicX963.length != 65) {
            throw new IllegalArgumentException("Invalid ECDH/public key lengths");
        }
        byte[] salt = new byte[130];
        System.arraycopy(macPublicX963, 0, salt, 0, 65);
        System.arraycopy(androidPublicX963, 0, salt, 65, 65);

        byte[] info = ("RingBar-v1|" + macId.toLowerCase(Locale.US) + "|" + androidId.toLowerCase(Locale.US))
                .getBytes(StandardCharsets.UTF_8);

        // HKDF-Extract
        byte[] prk = hmacSha256(salt, sharedSecret);

        // HKDF-Expand: 68 bytes (3 blocks)
        byte[] okm = new byte[96];
        byte[] prevT = new byte[0];
        for (int counter = 1; counter <= 3; counter++) {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(prk, "HmacSHA256"));
            if (prevT.length > 0) {
                mac.update(prevT);
            }
            mac.update(info);
            mac.update((byte) counter);
            prevT = mac.doFinal();
            System.arraycopy(prevT, 0, okm, (counter - 1) * 32, 32);
        }

        byte[] encKey = Arrays.copyOfRange(okm, 0, 32);
        byte[] macKey = Arrays.copyOfRange(okm, 32, 64);

        long sasRaw = ((okm[64] & 0xFFL) << 24)
                | ((okm[65] & 0xFFL) << 16)
                | ((okm[66] & 0xFFL) << 8)
                | (okm[67] & 0xFFL);
        String sasCode = String.format(Locale.US, "%06d", sasRaw % 1_000_000L);

        Arrays.fill(prk, (byte) 0);
        Arrays.fill(okm, (byte) 0);
        Arrays.fill(prevT, (byte) 0);

        return new DerivedKeys(encKey, macKey, sasCode);
    }

    public static byte[] sealEnvelope(byte msgType,
                                      String senderIdHex,
                                      byte[] plaintext,
                                      byte[] encKey,
                                      byte[] macKey,
                                      byte[] explicitIv) throws GeneralSecurityException {
        byte[] senderId = fromHex(senderIdHex);
        if (senderId == null || senderId.length != 8 || encKey.length != 32 || macKey.length != 32) {
            throw new IllegalArgumentException("Invalid senderId or key lengths");
        }
        byte[] iv = (explicitIv != null) ? explicitIv : randomBytes(IV_LEN);
        if (iv.length != IV_LEN) {
            throw new IllegalArgumentException("Invalid IV length");
        }

        byte[] ciphertext = aesCtr(plaintext, encKey, iv);
        int authLen = HEADER_LEN + IV_LEN + ciphertext.length;
        byte[] packet = new byte[authLen + TAG_LEN];
        packet[0] = WIRE_VERSION;
        packet[1] = msgType;
        System.arraycopy(senderId, 0, packet, 2, 8);
        System.arraycopy(iv, 0, packet, HEADER_LEN, IV_LEN);
        System.arraycopy(ciphertext, 0, packet, HEADER_LEN + IV_LEN, ciphertext.length);

        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(macKey, "HmacSHA256"));
        mac.update(packet, 0, authLen);
        byte[] fullTag = mac.doFinal();
        System.arraycopy(fullTag, 0, packet, authLen, TAG_LEN);
        Arrays.fill(fullTag, (byte) 0);
        return packet;
    }

    public static OpenedEnvelope openEnvelope(byte[] wirePacket,
                                              byte expectedMsgType,
                                              byte[] encKey,
                                              byte[] macKey) throws GeneralSecurityException {
        if (wirePacket == null || wirePacket.length < HEADER_LEN + IV_LEN + TAG_LEN) {
            throw new GeneralSecurityException("Packet too short");
        }
        if (wirePacket[0] != WIRE_VERSION) {
            throw new GeneralSecurityException("Unsupported protocol version");
        }
        if (expectedMsgType != 0 && wirePacket[1] != expectedMsgType) {
            throw new GeneralSecurityException("Unexpected message type");
        }

        int authLen = wirePacket.length - TAG_LEN;
        byte[] receivedTag = Arrays.copyOfRange(wirePacket, authLen, wirePacket.length);

        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(macKey, "HmacSHA256"));
        mac.update(wirePacket, 0, authLen);
        byte[] computedTag = Arrays.copyOf(mac.doFinal(), TAG_LEN);

        boolean valid = MessageDigest.isEqual(computedTag, receivedTag);
        Arrays.fill(computedTag, (byte) 0);
        if (!valid) {
            throw new GeneralSecurityException("MAC verification failed");
        }

        String senderIdHex = toHex(Arrays.copyOfRange(wirePacket, 2, 10));
        byte[] iv = Arrays.copyOfRange(wirePacket, HEADER_LEN, HEADER_LEN + IV_LEN);
        byte[] ciphertext = Arrays.copyOfRange(wirePacket, HEADER_LEN + IV_LEN, authLen);
        byte[] plaintext = aesCtr(ciphertext, encKey, iv);
        return new OpenedEnvelope(wirePacket[1], senderIdHex, plaintext);
    }

    private static byte[] aesCtr(byte[] input, byte[] key, byte[] iv) throws GeneralSecurityException {
        if (input.length == 0) return new byte[0];
        Cipher cipher = Cipher.getInstance("AES/CTR/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "AES"), new IvParameterSpec(iv));
        return cipher.doFinal(input);
    }

    private static byte[] hmacSha256(byte[] key, byte[] data) throws GeneralSecurityException {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        return mac.doFinal(data);
    }

    private static byte[] toFixed32(BigInteger value) {
        byte[] raw = value.toByteArray();
        byte[] out = new byte[32];
        if (raw.length == 32) {
            return raw;
        } else if (raw.length > 32) {
            System.arraycopy(raw, raw.length - 32, out, 0, 32);
        } else {
            System.arraycopy(raw, 0, out, 32 - raw.length, raw.length);
        }
        return out;
    }

    public static byte[] randomBytes(int length) {
        byte[] b = new byte[length];
        RNG.nextBytes(b);
        return b;
    }

    public static String randomHexId(int byteLength) {
        return toHex(randomBytes(byteLength));
    }

    public static String toHex(byte[] data) {
        char[] out = new char[data.length * 2];
        for (int i = 0; i < data.length; i++) {
            int v = data[i] & 0xFF;
            out[i * 2] = HEX[v >>> 4];
            out[i * 2 + 1] = HEX[v & 0x0F];
        }
        return new String(out);
    }

    public static byte[] fromHex(String hex) {
        if (hex == null || (hex.length() & 1) != 0) return null;
        int len = hex.length() / 2;
        byte[] out = new byte[len];
        for (int i = 0; i < len; i++) {
            int hi = Character.digit(hex.charAt(i * 2), 16);
            int lo = Character.digit(hex.charAt(i * 2 + 1), 16);
            if (hi < 0 || lo < 0) return null;
            out[i] = (byte) ((hi << 4) | lo);
        }
        return out;
    }
}
