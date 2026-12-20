package com.ringbar.android.transport;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.net.wifi.WifiManager;
import android.os.Build;

import com.ringbar.android.crypto.RingCrypto;
import com.ringbar.android.protocol.Protocol;

import org.json.JSONObject;

import java.io.InputStream;
import java.io.OutputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

public final class LanTransport {

    private static final int CONNECT_TIMEOUT_MS = 1200;
    private static final int READ_TIMEOUT_MS = 1800;
    private static final int PAIR_WAIT_TIMEOUT_MS = 60_000;
    private static final long IDLE_LINGER_MS = 20_000L;

    public static final class Endpoint {
        public final String macId;
        public final String macName;
        public final String host;
        public final int port;

        public Endpoint(String macId, String macName, String host, int port) {
            this.macId = macId;
            this.macName = macName;
            this.host = host;
            this.port = port;
        }
    }

    public interface DiscoveryCallback {
        void onMacDiscovered(Endpoint endpoint);
    }

    public interface PairingCallback {
        void onSasReady(String sasCode, String formattedSas, String macName);
        void onCompleted(boolean approved, String macId, String macName, byte[] encKey, byte[] macKey, String error);
    }

    private Socket pooledSocket;
    private String pooledHost;
    private int pooledPort;
    private long pooledLastUsedMs;

    private NsdManager activeNsdManager;
    private NsdManager.DiscoveryListener activeDiscoveryListener;
    private WifiManager.MulticastLock activeMulticastLock;

    public static boolean isOnWifi(Context context) {
        ConnectivityManager cm = (ConnectivityManager) context.getSystemService(Context.CONNECTIVITY_SERVICE);
        if (cm == null) return false;
        Network net = cm.getActiveNetwork();
        if (net == null) return false;
        NetworkCapabilities caps = cm.getNetworkCapabilities(net);
        return caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI);
    }

    public synchronized boolean sendEncryptedEvent(String host, int port, byte[] wirePacket,
                                                   byte[] encKey, byte[] macKey) {
        if (host == null || host.isEmpty() || port <= 0) return false;
        byte[] frame = Protocol.encodeTcpFrame(wirePacket);

        // Try reusing warm socket first (within idle linger window)
        if (pooledSocket != null && !pooledSocket.isClosed()
                && host.equals(pooledHost) && port == pooledPort
                && (System.currentTimeMillis() - pooledLastUsedMs) < IDLE_LINGER_MS) {
            if (sendAndVerifyAck(pooledSocket, frame, encKey, macKey)) {
                pooledLastUsedMs = System.currentTimeMillis();
                return true;
            }
            closePooledSocket();
        } else {
            closePooledSocket();
        }

        // Open fresh short-lived TCP socket
        Socket sock = new Socket();
        try {
            sock.setTcpNoDelay(true);
            sock.connect(new InetSocketAddress(host, port), CONNECT_TIMEOUT_MS);
            sock.setSoTimeout(READ_TIMEOUT_MS);
            if (sendAndVerifyAck(sock, frame, encKey, macKey)) {
                pooledSocket = sock;
                pooledHost = host;
                pooledPort = port;
                pooledLastUsedMs = System.currentTimeMillis();
                return true;
            }
        } catch (Exception ignored) {
        }
        try { sock.close(); } catch (Exception ignored) {}
        return false;
    }

    private boolean sendAndVerifyAck(Socket sock, byte[] frame, byte[] encKey, byte[] macKey) {
        try {
            OutputStream out = sock.getOutputStream();
            out.write(frame);
            out.flush();
            InputStream in = sock.getInputStream();
            byte[] ackPacket = Protocol.readTcpFrame(in);
            RingCrypto.OpenedEnvelope opened = RingCrypto.openEnvelope(
                    ackPacket, Protocol.MSG_ENCRYPTED_ACK, encKey, macKey);
            JSONObject ackJson = new JSONObject(new String(opened.plaintext, StandardCharsets.UTF_8));
            return ackJson.optBoolean("ok", false);
        } catch (Exception ignored) {
            return false;
        }
    }

    public synchronized void closeIdleSocketIfExpired() {
        if (pooledSocket != null && (System.currentTimeMillis() - pooledLastUsedMs) >= IDLE_LINGER_MS) {
            closePooledSocket();
        }
    }

    public synchronized void closePooledSocket() {
        if (pooledSocket != null) {
            try { pooledSocket.close(); } catch (Exception ignored) {}
            pooledSocket = null;
            pooledHost = null;
            pooledPort = 0;
        }
    }

    public Endpoint resolveMacViaMdns(Context context, String targetMacId, long timeoutMs) {
        NsdManager nsd = (NsdManager) context.getSystemService(Context.NSD_SERVICE);
        if (nsd == null) return null;

        WifiManager.MulticastLock lock = acquireMulticastLock(context);
        CountDownLatch latch = new CountDownLatch(1);
        AtomicReference<Endpoint> found = new AtomicReference<>();

        NsdManager.DiscoveryListener listener = new NsdManager.DiscoveryListener() {
            @Override public void onDiscoveryStarted(String serviceType) {}
            @Override public void onDiscoveryStopped(String serviceType) {}
            @Override public void onStartDiscoveryFailed(String serviceType, int errorCode) { latch.countDown(); }
            @Override public void onStopDiscoveryFailed(String serviceType, int errorCode) {}
            @Override public void onServiceLost(NsdServiceInfo serviceInfo) {}

            @Override
            public void onServiceFound(NsdServiceInfo serviceInfo) {
                resolveService(nsd, serviceInfo, ep -> {
                    if (ep != null && (targetMacId == null || targetMacId.equalsIgnoreCase(ep.macId))) {
                        found.compareAndSet(null, ep);
                        latch.countDown();
                    }
                });
            }
        };

        try {
            nsd.discoverServices(Protocol.MDNS_SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener);
            latch.await(timeoutMs, TimeUnit.MILLISECONDS);
        } catch (Exception ignored) {
        } finally {
            try { nsd.stopServiceDiscovery(listener); } catch (Exception ignored) {}
            releaseMulticastLock(lock);
        }
        return found.get();
    }

    public synchronized void startDiscovery(Context context, DiscoveryCallback callback) {
        stopDiscovery();
        NsdManager nsd = (NsdManager) context.getSystemService(Context.NSD_SERVICE);
        if (nsd == null) return;

        activeMulticastLock = acquireMulticastLock(context);
        activeNsdManager = nsd;
        activeDiscoveryListener = new NsdManager.DiscoveryListener() {
            @Override public void onDiscoveryStarted(String serviceType) {}
            @Override public void onDiscoveryStopped(String serviceType) {}
            @Override public void onStartDiscoveryFailed(String serviceType, int errorCode) {}
            @Override public void onStopDiscoveryFailed(String serviceType, int errorCode) {}
            @Override public void onServiceLost(NsdServiceInfo serviceInfo) {}

            @Override
            public void onServiceFound(NsdServiceInfo serviceInfo) {
                resolveService(nsd, serviceInfo, ep -> {
                    if (ep != null) callback.onMacDiscovered(ep);
                });
            }
        };
        try {
            nsd.discoverServices(Protocol.MDNS_SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, activeDiscoveryListener);
        } catch (Exception ignored) {
        }
    }

    public synchronized void stopDiscovery() {
        if (activeNsdManager != null && activeDiscoveryListener != null) {
            try {
                activeNsdManager.stopServiceDiscovery(activeDiscoveryListener);
            } catch (Exception ignored) {
            }
        }
        activeDiscoveryListener = null;
        activeNsdManager = null;
        releaseMulticastLock(activeMulticastLock);
        activeMulticastLock = null;
    }

    @SuppressWarnings("deprecation")
    private void resolveService(NsdManager nsd, NsdServiceInfo serviceInfo, DiscoveryCallback cb) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                Executor direct = Runnable::run;
                final NsdManager.ServiceInfoCallback[] holder = new NsdManager.ServiceInfoCallback[1];
                holder[0] = new NsdManager.ServiceInfoCallback() {
                    @Override public void onServiceInfoCallbackRegistrationFailed(int errorCode) {}
                    @Override public void onServiceLost() {}
                    @Override public void onServiceInfoCallbackUnregistered() {}

                    @Override
                    public void onServiceUpdated(NsdServiceInfo info) {
                        try {
                            nsd.unregisterServiceInfoCallback(holder[0]);
                        } catch (Exception ignored) {
                        }
                        Endpoint ep = endpointFromResolvedInfo(info);
                        if (ep != null) cb.onMacDiscovered(ep);
                    }
                };
                nsd.registerServiceInfoCallback(serviceInfo, direct, holder[0]);
            } else {
                nsd.resolveService(serviceInfo, new NsdManager.ResolveListener() {
                    @Override public void onResolveFailed(NsdServiceInfo info, int errorCode) {}

                    @Override
                    public void onServiceResolved(NsdServiceInfo info) {
                        Endpoint ep = endpointFromResolvedInfo(info);
                        if (ep != null) cb.onMacDiscovered(ep);
                    }
                });
            }
        } catch (Exception ignored) {
        }
    }

    @SuppressWarnings("deprecation")
    private Endpoint endpointFromResolvedInfo(NsdServiceInfo info) {
        InetAddress chosen = null;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            List<InetAddress> addrs = info.getHostAddresses();
            if (addrs != null) {
                for (InetAddress a : addrs) {
                    if (a instanceof Inet4Address && !a.isLoopbackAddress() && !a.isLinkLocalAddress()) {
                        chosen = a;
                        break;
                    }
                }
                if (chosen == null && !addrs.isEmpty()) {
                    chosen = addrs.get(0);
                }
            }
        }
        if (chosen == null) {
            chosen = info.getHost();
        }
        if (chosen == null) return null;
        String host = chosen.getHostAddress();
        int port = info.getPort();
        Map<String, byte[]> attrs = info.getAttributes();
        String macId = attrString(attrs, "id");
        String macName = attrString(attrs, "name");
        if (macName == null || macName.isEmpty()) {
            macName = info.getServiceName();
        }
        return (host != null && port > 0)
                ? new Endpoint(macId != null ? macId : "", macName, host, port)
                : null;
    }

    private String attrString(Map<String, byte[]> attrs, String key) {
        if (attrs == null) return null;
        byte[] raw = attrs.get(key);
        return (raw != null && raw.length > 0) ? new String(raw, StandardCharsets.UTF_8) : null;
    }

    public void pairOverTcp(String host, int port, String androidId, String deviceName, PairingCallback callback) {
        Socket sock = new Socket();
        try {
            sock.setTcpNoDelay(true);
            sock.connect(new InetSocketAddress(host, port), 3000);
            sock.setSoTimeout(5000);

            RingCrypto.EphemeralKeyPair kp = RingCrypto.generateEphemeralKeyPair();
            byte[] helloPkt = Protocol.buildPairHello(androidId, deviceName, kp.publicKeyX963);
            OutputStream out = sock.getOutputStream();
            out.write(Protocol.encodeTcpFrame(helloPkt));
            out.flush();

            InputStream in = sock.getInputStream();
            byte[] chalPkt = Protocol.readTcpFrame(in);
            JSONObject chalJson = Protocol.decodePlaintextPacket(chalPkt, Protocol.MSG_PAIR_CHALLENGE);
            if (chalJson == null) {
                callback.onCompleted(false, null, null, null, null, "Invalid challenge from Mac");
                return;
            }

            String macId = chalJson.getString("deviceId");
            String macName = chalJson.optString("deviceName", "Mac");
            byte[] macPubX963 = Base64.getDecoder().decode(chalJson.getString("pubKey"));

            byte[] shared = RingCrypto.computeECDHSharedSecret(kp.privateKey, macPubX963);
            RingCrypto.DerivedKeys keys = RingCrypto.deriveKeys(
                    shared, macPubX963, kp.publicKeyX963, macId, androidId);

            callback.onSasReady(keys.sasCode, keys.formattedSasCode(), macName);

            // Wait for user approval on Mac
            sock.setSoTimeout(PAIR_WAIT_TIMEOUT_MS);
            byte[] resPkt = Protocol.readTcpFrame(in);
            RingCrypto.OpenedEnvelope opened = RingCrypto.openEnvelope(
                    resPkt, Protocol.MSG_PAIR_RESULT, keys.encKey, keys.macKey);
            JSONObject resJson = new JSONObject(new String(opened.plaintext, StandardCharsets.UTF_8));
            boolean approved = resJson.optBoolean("approved", false);
            if (approved) {
                callback.onCompleted(true, macId, macName, keys.encKey, keys.macKey, null);
            } else {
                callback.onCompleted(false, null, null, null, null, "Pairing rejected on Mac");
            }
        } catch (Exception e) {
            callback.onCompleted(false, null, null, null, null, e.getMessage() != null ? e.getMessage() : "Connection failed");
        } finally {
            try { sock.close(); } catch (Exception ignored) {}
        }
    }

    private WifiManager.MulticastLock acquireMulticastLock(Context context) {
        try {
            WifiManager wm = (WifiManager) context.getApplicationContext().getSystemService(Context.WIFI_SERVICE);
            if (wm != null) {
                WifiManager.MulticastLock lock = wm.createMulticastLock("RingBarMdns");
                lock.setReferenceCounted(false);
                lock.acquire();
                return lock;
            }
        } catch (Exception ignored) {
        }
        return null;
    }

    private void releaseMulticastLock(WifiManager.MulticastLock lock) {
        if (lock != null) {
            try {
                if (lock.isHeld()) lock.release();
            } catch (Exception ignored) {
            }
        }
    }
}
