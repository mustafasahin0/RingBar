package com.ringbar.android.transport;

import android.bluetooth.BluetoothDevice;
import android.content.Context;
import android.os.Build;
import android.os.PowerManager;

import com.ringbar.android.call.CallStateTracker;
import com.ringbar.android.crypto.PairingStore;
import com.ringbar.android.crypto.RingCrypto;
import com.ringbar.android.protocol.Protocol;

import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

public final class TransportManager {

    public interface DeliveryResultCallback {
        void onResult(boolean success, String transportUsed);
    }

    /**
     * Pure, testable away-from-Mac reachability backoff: avoids burning WakeLock + mDNS + BLE
     * scans on notification bursts when the Mac is asleep/out-of-range, while always letting
     * high-priority incoming calls and Wi-Fi reconnects punch straight through.
     */
    public static final class ReachabilityBackoff {
        public static final long BACKOFF_MS = 25_000L;
        private long backoffUntilMs = 0L;
        private boolean failedOnWifi = false;

        public synchronized boolean shouldSkip(boolean highPriority, boolean currentlyOnWifi, long nowMs) {
            if (highPriority) {
                return false;
            }
            if (backoffUntilMs > 0L && !failedOnWifi && currentlyOnWifi) {
                backoffUntilMs = 0L;
                return false;
            }
            return nowMs < backoffUntilMs;
        }

        public synchronized void recordSuccess() {
            backoffUntilMs = 0L;
            failedOnWifi = false;
        }

        public synchronized void recordFailure(long nowMs, boolean wasOnWifi) {
            backoffUntilMs = nowMs + BACKOFF_MS;
            failedOnWifi = wasOnWifi;
        }
    }

    private static volatile TransportManager instance;

    private final Context appContext;
    private final PairingStore store;
    private final LanTransport lanTransport;
    private final BleTransport bleTransport;
    private final CallStateTracker callStateTracker;
    private final ScheduledThreadPoolExecutor worker;
    private final ReachabilityBackoff reachabilityBackoff;
    private ScheduledFuture<?> idleCloseFuture;

    private TransportManager(Context context) {
        this.appContext = context.getApplicationContext();
        this.store = new PairingStore(appContext);
        this.lanTransport = new LanTransport();
        this.bleTransport = new BleTransport();
        this.callStateTracker = new CallStateTracker();
        this.reachabilityBackoff = new ReachabilityBackoff();
        this.worker = new ScheduledThreadPoolExecutor(1);
        this.worker.setKeepAliveTime(30, TimeUnit.SECONDS);
        this.worker.allowCoreThreadTimeOut(true);
        this.worker.setRemoveOnCancelPolicy(true);
    }

    public static TransportManager getInstance(Context context) {
        if (instance == null) {
            synchronized (TransportManager.class) {
                if (instance == null) {
                    instance = new TransportManager(context);
                }
            }
        }
        return instance;
    }

    public PairingStore getStore() {
        return store;
    }

    public CallStateTracker getCallStateTracker() {
        return callStateTracker;
    }

    public LanTransport getLanTransport() {
        return lanTransport;
    }

    public BleTransport getBleTransport() {
        return bleTransport;
    }

    public String getLocalDeviceName() {
        String model = Build.MODEL;
        String manufacturer = Build.MANUFACTURER;
        if (model == null || model.isEmpty()) return "Android Phone";
        if (manufacturer != null && !manufacturer.isEmpty()
                && !model.toLowerCase().startsWith(manufacturer.toLowerCase())) {
            return Character.toUpperCase(manufacturer.charAt(0)) + manufacturer.substring(1) + " " + model;
        }
        return model;
    }

    public void executeAsync(Runnable task) {
        worker.execute(task);
    }

    public void dispatchCallEvent(String eventId, String state, String number, String name, long tsMs, Runnable onDone) {
        if (!store.isForwardCallsEnabled() || store.isForwardingPaused()) {
            if (onDone != null) onDone.run();
            return;
        }
        worker.execute(() -> {
            try {
                byte[] json = Protocol.buildCallEventJson(eventId, state, number, name, tsMs);
                sendEventInternal(json, true, true);
            } catch (Exception ignored) {
            } finally {
                if (onDone != null) onDone.run();
            }
        });
    }

    public void dispatchNotificationEvent(String eventId, String notifKey, String action, String appName,
                                          String pkg, String title, String text, long tsMs) {
        if (!store.isForwardNotificationsEnabled() || store.isForwardingPaused()) return;
        final boolean allowBle = !"removed".equals(action);
        worker.execute(() -> {
            try {
                byte[] json = Protocol.buildNotificationEventJson(eventId, notifKey, action, appName, pkg, title, text, tsMs);
                sendEventInternal(json, false, allowBle);
            } catch (Exception ignored) {
            }
        });
    }

    public void sendTestPing(DeliveryResultCallback callback) {
        worker.execute(() -> {
            String transport = null;
            try {
                long now = System.currentTimeMillis();
                byte[] json = Protocol.buildPingEventJson("ping-" + now, now);
                transport = sendEventInternal(json, true, true);
            } catch (Exception ignored) {
            }
            if (callback != null) {
                callback.onResult(transport != null, transport);
            }
        });
    }

    public void pairViaLan(String host, int port, LanTransport.PairingCallback callback) {
        worker.execute(() -> {
            String androidId = store.getOrCreateAndroidId();
            lanTransport.pairOverTcp(host, port, androidId, getLocalDeviceName(), new LanTransport.PairingCallback() {
                @Override
                public void onSasReady(String sasCode, String formattedSas, String macName) {
                    callback.onSasReady(sasCode, formattedSas, macName);
                }

                @Override
                public void onCompleted(boolean approved, String macId, String macName,
                                        byte[] encKey, byte[] macKey, String error) {
                    if (approved) {
                        store.savePairing(macId, macName, encKey, macKey, host, port);
                        store.recordDelivery("Wi-Fi");
                        reachabilityBackoff.recordSuccess();
                    }
                    callback.onCompleted(approved, macId, macName, encKey, macKey, error);
                }
            });
        });
    }

    public void pairViaBle(BluetoothDevice device, LanTransport.PairingCallback callback) {
        worker.execute(() -> {
            String androidId = store.getOrCreateAndroidId();
            bleTransport.pairOverBle(appContext, device, androidId, getLocalDeviceName(), new LanTransport.PairingCallback() {
                @Override
                public void onSasReady(String sasCode, String formattedSas, String macName) {
                    callback.onSasReady(sasCode, formattedSas, macName);
                }

                @Override
                public void onCompleted(boolean approved, String macId, String macName,
                                        byte[] encKey, byte[] macKey, String error) {
                    if (approved) {
                        store.savePairing(macId, macName, encKey, macKey, null, 0);
                        store.recordDelivery("Bluetooth");
                        reachabilityBackoff.recordSuccess();
                    }
                    callback.onCompleted(approved, macId, macName, encKey, macKey, error);
                }
            });
        });
    }

    /**
     * Core event-driven delivery: Wi-Fi LAN first (cached IP -> mDNS refresh),
     * automatic Bluetooth LE fallback when Wi-Fi fails or on cellular.
     */
    private String sendEventInternal(byte[] eventJson, boolean highPriority, boolean allowBleFallback) {
        PairingStore.PairedMac paired = store.getPairedMac();
        if (paired == null) return null;

        boolean onWifi = LanTransport.isOnWifi(appContext);
        if (!onWifi && !allowBleFallback) {
            return null;
        }
        if (reachabilityBackoff.shouldSkip(highPriority, onWifi, System.currentTimeMillis())) {
            return null;
        }

        PowerManager.WakeLock wakeLock = acquireShortWakeLock();
        try {
            String androidId = store.getOrCreateAndroidId();
            byte[] wirePacket = RingCrypto.sealEnvelope(
                    Protocol.MSG_ENCRYPTED_EVENT, androidId, eventJson, paired.encKey, paired.macKey, null);

            // 1. Primary path: Local Wi-Fi (cached endpoint first, then quick mDNS lookup)
            if (onWifi) {
                String cachedHost = store.getLastHost();
                int cachedPort = store.getLastPort();
                if (cachedHost != null && cachedPort > 0) {
                    if (lanTransport.sendEncryptedEvent(cachedHost, cachedPort, wirePacket, paired.encKey, paired.macKey)) {
                        scheduleSocketIdleClose();
                        store.recordDelivery("Wi-Fi");
                        reachabilityBackoff.recordSuccess();
                        return "Wi-Fi";
                    }
                }
                // Cached IP failed or absent (DHCP / Mac restarted on new ephemeral port) -> quick mDNS refresh
                LanTransport.Endpoint ep = lanTransport.resolveMacViaMdns(appContext, paired.macId, 1800L);
                if (ep != null) {
                    store.saveLastEndpoint(ep.host, ep.port);
                    if (lanTransport.sendEncryptedEvent(ep.host, ep.port, wirePacket, paired.encKey, paired.macKey)) {
                        scheduleSocketIdleClose();
                        store.recordDelivery("Wi-Fi");
                        reachabilityBackoff.recordSuccess();
                        return "Wi-Fi";
                    }
                }
            }

            // 2. Automatic Fallback: Bluetooth LE GATT (zero idle scan; short hardware-filtered connect-and-send)
            if (allowBleFallback && store.isBleFallbackEnabled() && BleTransport.hasBlePermissions(appContext)) {
                if (bleTransport.sendEncryptedEvent(appContext, paired.bleLocalName(), wirePacket, paired.encKey, paired.macKey)) {
                    store.recordDelivery("Bluetooth");
                    reachabilityBackoff.recordSuccess();
                    return "Bluetooth";
                }
            }
            reachabilityBackoff.recordFailure(System.currentTimeMillis(), onWifi);
            return null;
        } catch (Exception ignored) {
            reachabilityBackoff.recordFailure(System.currentTimeMillis(), onWifi);
            return null;
        } finally {
            releaseWakeLock(wakeLock);
        }
    }

    private synchronized void scheduleSocketIdleClose() {
        if (idleCloseFuture != null) {
            idleCloseFuture.cancel(false);
        }
        idleCloseFuture = worker.schedule(lanTransport::closeIdleSocketIfExpired, 21, TimeUnit.SECONDS);
    }

    private PowerManager.WakeLock acquireShortWakeLock() {
        try {
            PowerManager pm = (PowerManager) appContext.getSystemService(Context.POWER_SERVICE);
            if (pm != null) {
                PowerManager.WakeLock wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "RingBar:SendEvent");
                wl.setReferenceCounted(false);
                wl.acquire(6000L);
                return wl;
            }
        } catch (Exception ignored) {
        }
        return null;
    }

    private void releaseWakeLock(PowerManager.WakeLock wl) {
        if (wl != null) {
            try {
                if (wl.isHeld()) wl.release();
            } catch (Exception ignored) {
            }
        }
    }
}
