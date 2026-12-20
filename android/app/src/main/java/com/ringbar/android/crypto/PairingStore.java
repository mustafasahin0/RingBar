package com.ringbar.android.crypto;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;

import java.security.KeyStore;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

public final class PairingStore {

    private static final String PREFS_NAME = "ringbar_state";
    private static final String KEYSTORE_ALIAS = "RingBarMasterKeyV1";

    private static final String K_ANDROID_ID = "android_id";
    private static final String K_MAC_ID = "mac_id";
    private static final String K_MAC_NAME = "mac_name";
    private static final String K_KEYS_WRAPPED = "keys_wrapped";
    private static final String K_KEYS_PLAIN = "keys_plain";
    private static final String K_LAST_HOST = "last_host";
    private static final String K_LAST_PORT = "last_port";
    private static final String K_LAST_TRANSPORT = "last_transport";
    private static final String K_LAST_DELIVERY_TS = "last_delivery_ts";
    private static final String K_FWD_CALLS = "fwd_calls";
    private static final String K_FWD_NOTIFS = "fwd_notifs";
    private static final String K_BLE_FALLBACK = "ble_fallback";
    private static final String K_APP_FILTER_ENABLED = "app_filter_enabled";
    private static final String K_ALLOWED_PACKAGES = "allowed_packages";
    private static final String K_SCREEN_OFF_ONLY = "screen_off_only";
    private static final String K_SKIP_SILENT_NOTIFS = "skip_silent_notifs";
    private static final String K_FORWARDING_PAUSED = "forwarding_paused";

    private final SharedPreferences prefs;
    private volatile Set<String> cachedAllowedPackages;
    private volatile PairedMac cachedPairedMac;
    private volatile String cachedAndroidId;
    private volatile boolean cachedFwdCalls;
    private volatile boolean cachedFwdNotifs;
    private volatile boolean cachedBleFallback;
    private volatile boolean cachedAppFilterEnabled;
    private volatile boolean cachedScreenOffOnly;
    private volatile boolean cachedSkipSilentNotifs;
    private volatile boolean cachedForwardingPaused;

    public static final class PairedMac {
        public final String macId;
        public final String macName;
        public final byte[] encKey;
        public final byte[] macKey;

        public PairedMac(String macId, String macName, byte[] encKey, byte[] macKey) {
            this.macId = macId;
            this.macName = macName;
            this.encKey = encKey;
            this.macKey = macKey;
        }

        public String bleLocalName() {
            String prefix = macId.length() >= 8 ? macId.substring(0, 8) : macId;
            return "RB-" + prefix;
        }
    }

    public PairingStore(Context context) {
        this.prefs = context.getApplicationContext().getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE);
        this.cachedFwdCalls = prefs.getBoolean(K_FWD_CALLS, true);
        this.cachedFwdNotifs = prefs.getBoolean(K_FWD_NOTIFS, true);
        this.cachedBleFallback = prefs.getBoolean(K_BLE_FALLBACK, true);
        this.cachedAppFilterEnabled = prefs.getBoolean(K_APP_FILTER_ENABLED, false);
        this.cachedScreenOffOnly = prefs.getBoolean(K_SCREEN_OFF_ONLY, false);
        this.cachedSkipSilentNotifs = prefs.getBoolean(K_SKIP_SILENT_NOTIFS, true);
        this.cachedForwardingPaused = prefs.getBoolean(K_FORWARDING_PAUSED, false);
    }

    /**
     * Fast pairing-existence check without touching AndroidKeyStore on the main thread.
     */
    public boolean hasPairedMacHint() {
        if (cachedPairedMac != null) return true;
        String macId = prefs.getString(K_MAC_ID, null);
        return macId != null && macId.length() == 16;
    }

    public String getOrCreateAndroidId() {
        String cached = cachedAndroidId;
        if (cached != null && cached.length() == 16) return cached;
        synchronized (this) {
            cached = cachedAndroidId;
            if (cached != null && cached.length() == 16) return cached;
            String id = prefs.getString(K_ANDROID_ID, null);
            if (id == null || id.length() != 16) {
                id = RingCrypto.randomHexId(8);
                prefs.edit().putString(K_ANDROID_ID, id).apply();
            }
            cachedAndroidId = id;
            return id;
        }
    }

    public synchronized void savePairing(String macId, String macName, byte[] encKey, byte[] macKey,
                                         String host, int port) {
        String cleanMacId = macId.toLowerCase(Locale.US);
        String cleanMacName = (macName != null && !macName.isEmpty()) ? macName : "Mac";
        byte[] combined = new byte[64];
        System.arraycopy(encKey, 0, combined, 0, 32);
        System.arraycopy(macKey, 0, combined, 32, 32);

        SharedPreferences.Editor ed = prefs.edit();
        ed.putString(K_MAC_ID, cleanMacId);
        ed.putString(K_MAC_NAME, cleanMacName);

        String wrapped = wrapWithKeystore(combined);
        if (wrapped != null) {
            ed.putString(K_KEYS_WRAPPED, wrapped);
            ed.remove(K_KEYS_PLAIN);
        } else {
            ed.putString(K_KEYS_PLAIN, Base64.getEncoder().encodeToString(combined));
            ed.remove(K_KEYS_WRAPPED);
        }
        if (host != null && !host.isEmpty() && port > 0) {
            ed.putString(K_LAST_HOST, host);
            ed.putInt(K_LAST_PORT, port);
        }
        ed.apply();
        Arrays.fill(combined, (byte) 0);
        cachedPairedMac = new PairedMac(cleanMacId, cleanMacName, Arrays.copyOf(encKey, 32), Arrays.copyOf(macKey, 32));
    }

    public PairedMac getPairedMac() {
        PairedMac cached = cachedPairedMac;
        if (cached != null) return cached;
        synchronized (this) {
            cached = cachedPairedMac;
            if (cached != null) return cached;
            String macId = prefs.getString(K_MAC_ID, null);
            if (macId == null || macId.length() != 16) return null;
            String macName = prefs.getString(K_MAC_NAME, "Mac");

            byte[] combined = null;
            String wrapped = prefs.getString(K_KEYS_WRAPPED, null);
            if (wrapped != null) {
                combined = unwrapWithKeystore(wrapped);
            } else {
                String plain = prefs.getString(K_KEYS_PLAIN, null);
                if (plain != null) {
                    try {
                        combined = Base64.getDecoder().decode(plain);
                    } catch (IllegalArgumentException ignored) {
                    }
                }
            }
            if (combined == null || combined.length != 64) return null;
            byte[] enc = Arrays.copyOfRange(combined, 0, 32);
            byte[] mac = Arrays.copyOfRange(combined, 32, 64);
            Arrays.fill(combined, (byte) 0);
            PairedMac loaded = new PairedMac(macId, macName, enc, mac);
            cachedPairedMac = loaded;
            return loaded;
        }
    }

    public synchronized void clearPairing() {
        cachedPairedMac = null;
        prefs.edit()
                .remove(K_MAC_ID)
                .remove(K_MAC_NAME)
                .remove(K_KEYS_WRAPPED)
                .remove(K_KEYS_PLAIN)
                .remove(K_LAST_HOST)
                .remove(K_LAST_PORT)
                .remove(K_LAST_TRANSPORT)
                .remove(K_LAST_DELIVERY_TS)
                .apply();
    }

    public synchronized void saveLastEndpoint(String host, int port) {
        if (host != null && !host.isEmpty() && port > 0) {
            prefs.edit().putString(K_LAST_HOST, host).putInt(K_LAST_PORT, port).apply();
        }
    }

    public String getLastHost() {
        return prefs.getString(K_LAST_HOST, null);
    }

    public int getLastPort() {
        return prefs.getInt(K_LAST_PORT, 0);
    }

    public void recordDelivery(String transportName) {
        prefs.edit()
                .putString(K_LAST_TRANSPORT, transportName)
                .putLong(K_LAST_DELIVERY_TS, System.currentTimeMillis())
                .apply();
    }

    public String getLastTransport() {
        return prefs.getString(K_LAST_TRANSPORT, null);
    }

    public long getLastDeliveryTs() {
        return prefs.getLong(K_LAST_DELIVERY_TS, 0L);
    }

    public boolean isForwardCallsEnabled() {
        return cachedFwdCalls;
    }

    public void setForwardCallsEnabled(boolean enabled) {
        cachedFwdCalls = enabled;
        prefs.edit().putBoolean(K_FWD_CALLS, enabled).apply();
    }

    public boolean isForwardNotificationsEnabled() {
        return cachedFwdNotifs;
    }

    public void setForwardNotificationsEnabled(boolean enabled) {
        cachedFwdNotifs = enabled;
        prefs.edit().putBoolean(K_FWD_NOTIFS, enabled).apply();
    }

    public boolean isBleFallbackEnabled() {
        return cachedBleFallback;
    }

    public void setBleFallbackEnabled(boolean enabled) {
        cachedBleFallback = enabled;
        prefs.edit().putBoolean(K_BLE_FALLBACK, enabled).apply();
    }

    public boolean isAppFilterEnabled() {
        return cachedAppFilterEnabled;
    }

    public void setAppFilterEnabled(boolean enabled) {
        cachedAppFilterEnabled = enabled;
        prefs.edit().putBoolean(K_APP_FILTER_ENABLED, enabled).apply();
    }

    public boolean isScreenOffOnlyEnabled() {
        return cachedScreenOffOnly;
    }

    public void setScreenOffOnlyEnabled(boolean enabled) {
        cachedScreenOffOnly = enabled;
        prefs.edit().putBoolean(K_SCREEN_OFF_ONLY, enabled).apply();
    }

    public boolean isSkipSilentNotifsEnabled() {
        return cachedSkipSilentNotifs;
    }

    public void setSkipSilentNotifsEnabled(boolean enabled) {
        cachedSkipSilentNotifs = enabled;
        prefs.edit().putBoolean(K_SKIP_SILENT_NOTIFS, enabled).apply();
    }

    public boolean isForwardingPaused() {
        return cachedForwardingPaused;
    }

    public void setForwardingPaused(boolean paused) {
        cachedForwardingPaused = paused;
        prefs.edit().putBoolean(K_FORWARDING_PAUSED, paused).apply();
    }

    /**
     * Zero-allocation read-only snapshot for RingNotificationService hot path.
     */
    public Set<String> getAllowedPackagesSnapshot() {
        Set<String> snap = cachedAllowedPackages;
        if (snap == null) {
            synchronized (this) {
                snap = cachedAllowedPackages;
                if (snap == null) {
                    Set<String> raw = prefs.getStringSet(K_ALLOWED_PACKAGES, null);
                    snap = (raw == null || raw.isEmpty())
                            ? Collections.emptySet()
                            : Collections.unmodifiableSet(new HashSet<>(raw));
                    cachedAllowedPackages = snap;
                }
            }
        }
        return snap;
    }

    /**
     * Returns a mutable defensive copy safe to edit in the UI picker.
     */
    public Set<String> getAllowedPackagesCopy() {
        return new HashSet<>(getAllowedPackagesSnapshot());
    }

    public synchronized void setAllowedPackages(Set<String> packages) {
        Set<String> copy = (packages == null || packages.isEmpty())
                ? Collections.emptySet()
                : Collections.unmodifiableSet(new HashSet<>(packages));
        cachedAllowedPackages = copy;
        prefs.edit().putStringSet(K_ALLOWED_PACKAGES, new HashSet<>(copy)).apply();
    }

    private SecretKey getOrCreateMasterKey() throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        if (ks.containsAlias(KEYSTORE_ALIAS)) {
            return (SecretKey) ks.getKey(KEYSTORE_ALIAS, null);
        }
        KeyGenerator kg = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        KeyGenParameterSpec spec = new KeyGenParameterSpec.Builder(
                KEYSTORE_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build();
        kg.init(spec);
        return kg.generateKey();
    }

    private String wrapWithKeystore(byte[] raw) {
        try {
            SecretKey master = getOrCreateMasterKey();
            Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
            c.init(Cipher.ENCRYPT_MODE, master);
            byte[] iv = c.getIV();
            byte[] ct = c.doFinal(raw);
            byte[] out = new byte[1 + iv.length + ct.length];
            out[0] = (byte) iv.length;
            System.arraycopy(iv, 0, out, 1, iv.length);
            System.arraycopy(ct, 0, out, 1 + iv.length, ct.length);
            return Base64.getEncoder().encodeToString(out);
        } catch (Exception ignored) {
            return null;
        }
    }

    private byte[] unwrapWithKeystore(String wrappedB64) {
        try {
            byte[] raw = Base64.getDecoder().decode(wrappedB64);
            if (raw.length < 14) return null;
            int ivLen = raw[0] & 0xFF;
            if (raw.length <= 1 + ivLen) return null;
            byte[] iv = Arrays.copyOfRange(raw, 1, 1 + ivLen);
            byte[] ct = Arrays.copyOfRange(raw, 1 + ivLen, raw.length);
            SecretKey master = getOrCreateMasterKey();
            Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
            c.init(Cipher.DECRYPT_MODE, master, new GCMParameterSpec(128, iv));
            return c.doFinal(ct);
        } catch (Exception ignored) {
            return null;
        }
    }
}
