package com.ringbar.android.transport;

import android.Manifest;
import android.annotation.SuppressLint;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanFilter;
import android.bluetooth.le.ScanResult;
import android.bluetooth.le.ScanSettings;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.ParcelUuid;

import com.ringbar.android.crypto.RingCrypto;
import com.ringbar.android.protocol.Protocol;

import org.json.JSONObject;

import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

public final class BleTransport {

    private static final long SCAN_TIMEOUT_MS = 3500L;
    private static final long SERVICE_MATCH_GRACE_MS = 300L;
    private static final long GATT_READY_TIMEOUT_MS = 4500L;
    private static final long ACK_TIMEOUT_MS = 2800L;
    private static final long PAIR_WAIT_TIMEOUT_MS = 60_000L;

    public static final class DiscoveredBleMac {
        public final BluetoothDevice device;
        public final String advertisedName;

        public DiscoveredBleMac(BluetoothDevice device, String advertisedName) {
            this.device = device;
            this.advertisedName = advertisedName;
        }
    }

    public interface BleDiscoveryCallback {
        void onBleMacFound(DiscoveredBleMac mac);
    }

    private final AtomicInteger txSeq = new AtomicInteger(0);
    private volatile String lastAckedBleAddress;
    private BluetoothLeScanner activeScanner;
    private ScanCallback activeScanCallback;

    public void clearCachedTarget() {
        lastAckedBleAddress = null;
    }

    public static boolean hasBlePermissions(Context context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return context.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED
                    && context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED;
        } else {
            return context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED;
        }
    }

    private static BluetoothAdapter getEnabledAdapter(Context context) {
        BluetoothManager bm = (BluetoothManager) context.getSystemService(Context.BLUETOOTH_SERVICE);
        if (bm == null) return null;
        BluetoothAdapter adapter = bm.getAdapter();
        return (adapter != null && adapter.isEnabled()) ? adapter : null;
    }

    @SuppressLint("MissingPermission")
    public synchronized void startDiscovery(Context context, BleDiscoveryCallback callback) {
        stopDiscovery();
        if (!hasBlePermissions(context)) return;
        BluetoothAdapter adapter = getEnabledAdapter(context);
        if (adapter == null) return;
        BluetoothLeScanner scanner = adapter.getBluetoothLeScanner();
        if (scanner == null) return;

        ScanFilter filter = new ScanFilter.Builder()
                .setServiceUuid(new ParcelUuid(Protocol.BLE_SERVICE_UUID))
                .build();
        ScanSettings settings = new ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                .build();

        activeScanner = scanner;
        activeScanCallback = new ScanCallback() {
            @Override
            public void onScanResult(int callbackType, ScanResult result) {
                BluetoothDevice dev = result.getDevice();
                if (dev == null) return;
                String name = null;
                if (result.getScanRecord() != null) {
                    name = result.getScanRecord().getDeviceName();
                }
                if (name == null || name.isEmpty()) {
                    name = dev.getName();
                }
                if (name == null || name.isEmpty()) {
                    name = "RingBar Mac";
                }
                callback.onBleMacFound(new DiscoveredBleMac(dev, name));
            }
        };
        try {
            scanner.startScan(Collections.singletonList(filter), settings, activeScanCallback);
        } catch (Exception ignored) {
        }
    }

    @SuppressLint("MissingPermission")
    public synchronized void stopDiscovery() {
        if (activeScanner != null && activeScanCallback != null) {
            try {
                activeScanner.stopScan(activeScanCallback);
            } catch (Exception ignored) {
            }
        }
        activeScanner = null;
        activeScanCallback = null;
    }

    @SuppressLint("MissingPermission")
    private BluetoothDevice scanForTargetMac(Context context, String expectedBleLocalName) {
        if (!hasBlePermissions(context)) return null;
        BluetoothAdapter adapter = getEnabledAdapter(context);
        if (adapter == null) return null;
        BluetoothLeScanner scanner = adapter.getBluetoothLeScanner();
        if (scanner == null) return null;

        CountDownLatch exactLatch = new CountDownLatch(1);
        CountDownLatch serviceLatch = new CountDownLatch(1);
        AtomicReference<BluetoothDevice> exactMatch = new AtomicReference<>();
        AtomicReference<BluetoothDevice> serviceMatch = new AtomicReference<>();
        final String cachedAddr = lastAckedBleAddress;

        ScanFilter filter = new ScanFilter.Builder()
                .setServiceUuid(new ParcelUuid(Protocol.BLE_SERVICE_UUID))
                .build();
        ScanSettings settings = new ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                .build();

        ScanCallback cb = new ScanCallback() {
            @Override
            public void onScanResult(int callbackType, ScanResult result) {
                BluetoothDevice dev = result.getDevice();
                if (dev == null) return;
                if (serviceMatch.compareAndSet(null, dev)) {
                    serviceLatch.countDown();
                }
                String recName = (result.getScanRecord() != null) ? result.getScanRecord().getDeviceName() : null;
                String devName = dev.getName();
                String addr = dev.getAddress();
                boolean matchesName = (expectedBleLocalName == null || expectedBleLocalName.isEmpty())
                        || expectedBleLocalName.equalsIgnoreCase(recName)
                        || expectedBleLocalName.equalsIgnoreCase(devName);
                boolean matchesCachedAddr = (cachedAddr != null && cachedAddr.equalsIgnoreCase(addr));
                if (matchesName || matchesCachedAddr) {
                    exactMatch.compareAndSet(null, dev);
                    exactLatch.countDown();
                }
            }
        };

        try {
            scanner.startScan(Collections.singletonList(filter), settings, cb);
            // Wait until either an exact match arrives OR any peripheral advertising our unique
            // 128-bit RingBar Service UUID appears, then allow a brief 300ms grace window for an
            // exact name match (cuts scan power ~70% when macOS advertises its hostname).
            if (serviceLatch.await(SCAN_TIMEOUT_MS, TimeUnit.MILLISECONDS) && exactMatch.get() == null) {
                exactLatch.await(SERVICE_MATCH_GRACE_MS, TimeUnit.MILLISECONDS);
            }
        } catch (Exception ignored) {
        } finally {
            try { scanner.stopScan(cb); } catch (Exception ignored) {}
        }
        return exactMatch.get() != null ? exactMatch.get() : serviceMatch.get();
    }

    public boolean sendEncryptedEvent(Context context, String expectedBleLocalName, byte[] wirePacket,
                                      byte[] encKey, byte[] macKey) {
        BluetoothDevice device = scanForTargetMac(context, expectedBleLocalName);
        if (device == null) return false;

        GattSession session = new GattSession(context, device);
        try {
            if (!session.connectAndPrepare(GATT_READY_TIMEOUT_MS)) return false;
            if (!session.writePacket(wirePacket, txSeq.getAndIncrement() & 0xFF)) return false;
            byte[] ackPacket = session.readNextPacket(ACK_TIMEOUT_MS);
            if (ackPacket == null) return false;
            RingCrypto.OpenedEnvelope opened = RingCrypto.openEnvelope(
                    ackPacket, Protocol.MSG_ENCRYPTED_ACK, encKey, macKey);
            JSONObject ackJson = new JSONObject(new String(opened.plaintext, StandardCharsets.UTF_8));
            boolean ok = ackJson.optBoolean("ok", false);
            if (ok) {
                lastAckedBleAddress = device.getAddress();
            }
            return ok;
        } catch (Exception ignored) {
            return false;
        } finally {
            session.close();
        }
    }

    public void pairOverBle(Context context, BluetoothDevice device, String androidId, String deviceName,
                            LanTransport.PairingCallback callback) {
        GattSession session = new GattSession(context, device);
        try {
            if (!session.connectAndPrepare(6000L)) {
                callback.onCompleted(false, null, null, null, null, "Bluetooth connection failed");
                return;
            }
            RingCrypto.EphemeralKeyPair kp = RingCrypto.generateEphemeralKeyPair();
            byte[] helloPkt = Protocol.buildPairHello(androidId, deviceName, kp.publicKeyX963);
            if (!session.writePacket(helloPkt, txSeq.getAndIncrement() & 0xFF)) {
                callback.onCompleted(false, null, null, null, null, "Failed to write PAIR_HELLO over BLE");
                return;
            }

            byte[] chalPkt = session.readNextPacket(5000L);
            JSONObject chalJson = Protocol.decodePlaintextPacket(chalPkt, Protocol.MSG_PAIR_CHALLENGE);
            if (chalJson == null) {
                callback.onCompleted(false, null, null, null, null, "No challenge received over BLE");
                return;
            }

            String macId = chalJson.getString("deviceId");
            String macName = chalJson.optString("deviceName", "Mac");
            byte[] macPubX963 = Base64.getDecoder().decode(chalJson.getString("pubKey"));
            byte[] shared = RingCrypto.computeECDHSharedSecret(kp.privateKey, macPubX963);
            RingCrypto.DerivedKeys keys = RingCrypto.deriveKeys(
                    shared, macPubX963, kp.publicKeyX963, macId, androidId);

            callback.onSasReady(keys.sasCode, keys.formattedSasCode(), macName);

            byte[] resPkt = session.readNextPacket(PAIR_WAIT_TIMEOUT_MS);
            if (resPkt == null) {
                callback.onCompleted(false, null, null, null, null, "Timed out waiting for Mac approval");
                return;
            }
            RingCrypto.OpenedEnvelope opened = RingCrypto.openEnvelope(
                    resPkt, Protocol.MSG_PAIR_RESULT, keys.encKey, keys.macKey);
            JSONObject resJson = new JSONObject(new String(opened.plaintext, StandardCharsets.UTF_8));
            if (resJson.optBoolean("approved", false)) {
                callback.onCompleted(true, macId, macName, keys.encKey, keys.macKey, null);
            } else {
                callback.onCompleted(false, null, null, null, null, "Pairing rejected on Mac");
            }
        } catch (Exception e) {
            callback.onCompleted(false, null, null, null, null, e.getMessage() != null ? e.getMessage() : "BLE pairing error");
        } finally {
            session.close();
        }
    }

    @SuppressLint("MissingPermission")
    private static final class GattSession extends BluetoothGattCallback {
        private final Context context;
        private final BluetoothDevice device;
        private final Protocol.BleReassembler reassembler = new Protocol.BleReassembler();
        private final BlockingQueue<byte[]> incomingPackets = new LinkedBlockingQueue<>();
        private final CountDownLatch readyLatch = new CountDownLatch(1);
        private volatile CountDownLatch writeLatch;
        private volatile boolean writeSuccess;
        private volatile boolean ready;
        private volatile int negotiatedMtu = 23;
        private BluetoothGatt gatt;
        private BluetoothGattCharacteristic rxChar;
        private BluetoothGattCharacteristic txChar;

        GattSession(Context context, BluetoothDevice device) {
            this.context = context.getApplicationContext();
            this.device = device;
        }

        boolean connectAndPrepare(long timeoutMs) throws InterruptedException {
            gatt = device.connectGatt(context, false, this, BluetoothDevice.TRANSPORT_LE);
            if (gatt == null) return false;
            readyLatch.await(timeoutMs, TimeUnit.MILLISECONDS);
            return ready && rxChar != null && txChar != null;
        }

        @SuppressWarnings("deprecation")
        boolean writePacket(byte[] packet, int seq) throws InterruptedException {
            if (gatt == null || rxChar == null) return false;
            List<byte[]> chunks = Protocol.chunkForBle(packet, seq, negotiatedMtu);
            for (byte[] chunk : chunks) {
                writeLatch = new CountDownLatch(1);
                writeSuccess = false;
                boolean started;
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    int code = gatt.writeCharacteristic(rxChar, chunk, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT);
                    started = (code == 0);
                } else {
                    rxChar.setWriteType(BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT);
                    rxChar.setValue(chunk);
                    started = gatt.writeCharacteristic(rxChar);
                }
                if (!started) return false;
                if (!writeLatch.await(2000L, TimeUnit.MILLISECONDS) || !writeSuccess) {
                    return false;
                }
            }
            return true;
        }

        byte[] readNextPacket(long timeoutMs) throws InterruptedException {
            return incomingPackets.poll(timeoutMs, TimeUnit.MILLISECONDS);
        }

        void close() {
            if (gatt != null) {
                try { gatt.disconnect(); } catch (Exception ignored) {}
                try { gatt.close(); } catch (Exception ignored) {}
                gatt = null;
            }
        }

        @Override
        public void onConnectionStateChange(BluetoothGatt g, int status, int newState) {
            if (status == BluetoothGatt.GATT_SUCCESS && newState == BluetoothProfile.STATE_CONNECTED) {
                if (!g.requestMtu(517)) {
                    g.discoverServices();
                }
            } else {
                ready = false;
                readyLatch.countDown();
            }
        }

        @Override
        public void onMtuChanged(BluetoothGatt g, int mtu, int status) {
            if (status == BluetoothGatt.GATT_SUCCESS && mtu >= 23) {
                negotiatedMtu = mtu;
            }
            g.discoverServices();
        }

        @Override
        @SuppressWarnings("deprecation")
        public void onServicesDiscovered(BluetoothGatt g, int status) {
            if (status != BluetoothGatt.GATT_SUCCESS) {
                readyLatch.countDown();
                return;
            }
            BluetoothGattService svc = g.getService(Protocol.BLE_SERVICE_UUID);
            if (svc == null) {
                readyLatch.countDown();
                return;
            }
            rxChar = svc.getCharacteristic(Protocol.BLE_RX_CHAR_UUID);
            txChar = svc.getCharacteristic(Protocol.BLE_TX_CHAR_UUID);
            if (rxChar == null || txChar == null) {
                readyLatch.countDown();
                return;
            }
            g.setCharacteristicNotification(txChar, true);
            BluetoothGattDescriptor cccd = txChar.getDescriptor(Protocol.BLE_CCCD_UUID);
            if (cccd != null) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    g.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE);
                } else {
                    cccd.setValue(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE);
                    g.writeDescriptor(cccd);
                }
            } else {
                ready = true;
                readyLatch.countDown();
            }
        }

        @Override
        public void onDescriptorWrite(BluetoothGatt g, BluetoothGattDescriptor descriptor, int status) {
            ready = (status == BluetoothGatt.GATT_SUCCESS);
            readyLatch.countDown();
        }

        @Override
        public void onCharacteristicWrite(BluetoothGatt g, BluetoothGattCharacteristic characteristic, int status) {
            writeSuccess = (status == BluetoothGatt.GATT_SUCCESS);
            CountDownLatch wl = writeLatch;
            if (wl != null) wl.countDown();
        }

        @Override
        @SuppressWarnings("deprecation")
        public void onCharacteristicChanged(BluetoothGatt g, BluetoothGattCharacteristic characteristic) {
            handleTxChunk(characteristic.getValue());
        }

        @Override
        public void onCharacteristicChanged(BluetoothGatt g, BluetoothGattCharacteristic characteristic, byte[] value) {
            handleTxChunk(value);
        }

        private void handleTxChunk(byte[] chunk) {
            byte[] full = reassembler.ingestChunk(chunk);
            if (full != null) {
                incomingPackets.offer(full);
            }
        }
    }
}
