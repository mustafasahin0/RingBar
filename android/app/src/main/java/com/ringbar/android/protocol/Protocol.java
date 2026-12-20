package com.ringbar.android.protocol;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

public final class Protocol {

    public static final byte VERSION = 0x01;
    public static final int MAX_PACKET_LEN = 65536;

    public static final byte MSG_PAIR_HELLO      = 0x01;
    public static final byte MSG_PAIR_CHALLENGE  = 0x02;
    public static final byte MSG_PAIR_RESULT     = 0x03;
    public static final byte MSG_ENCRYPTED_EVENT = 0x10;
    public static final byte MSG_ENCRYPTED_ACK   = 0x11;

    public static final String MDNS_SERVICE_TYPE = "_ringbar._tcp.";
    public static final UUID BLE_SERVICE_UUID = UUID.fromString("7B3F4A10-9C2E-4D85-B1A4-6E2F90C15201");
    public static final UUID BLE_RX_CHAR_UUID = UUID.fromString("7B3F4A10-9C2E-4D85-B1A4-6E2F90C15202");
    public static final UUID BLE_TX_CHAR_UUID = UUID.fromString("7B3F4A10-9C2E-4D85-B1A4-6E2F90C15203");
    public static final UUID BLE_CCCD_UUID    = UUID.fromString("00002902-0000-1000-8000-00805F9B34FB");

    private Protocol() {}

    public static byte[] encodeTcpFrame(byte[] packet) {
        if (packet == null || packet.length < 2 || packet.length > MAX_PACKET_LEN) {
            throw new IllegalArgumentException("Invalid packet length");
        }
        int len = packet.length;
        byte[] frame = new byte[4 + len];
        frame[0] = (byte) ((len >>> 24) & 0xFF);
        frame[1] = (byte) ((len >>> 16) & 0xFF);
        frame[2] = (byte) ((len >>> 8) & 0xFF);
        frame[3] = (byte) (len & 0xFF);
        System.arraycopy(packet, 0, frame, 4, len);
        return frame;
    }

    public static byte[] readTcpFrame(InputStream in) throws IOException {
        byte[] hdr = readExact(in, 4);
        int len = ((hdr[0] & 0xFF) << 24)
                | ((hdr[1] & 0xFF) << 16)
                | ((hdr[2] & 0xFF) << 8)
                | (hdr[3] & 0xFF);
        if (len < 2 || len > MAX_PACKET_LEN) {
            throw new IOException("Invalid TCP frame length: " + len);
        }
        return readExact(in, len);
    }

    private static byte[] readExact(InputStream in, int length) throws IOException {
        byte[] buf = new byte[length];
        int offset = 0;
        while (offset < length) {
            int n = in.read(buf, offset, length - offset);
            if (n < 0) throw new EOFException("Stream closed");
            offset += n;
        }
        return buf;
    }

    public static List<byte[]> chunkForBle(byte[] packet, int msgSeq, int mtu) {
        int maxPayload = (mtu > 7) ? (mtu - 7) : 16;
        if (maxPayload < 16) maxPayload = 16;

        int totalLen = packet.length;
        int totalChunks = (totalLen == 0) ? 1 : ((totalLen + maxPayload - 1) / maxPayload);
        if (totalChunks > 64) {
            throw new IllegalArgumentException("Packet too large for BLE chunking");
        }

        List<byte[]> chunks = new ArrayList<>(totalChunks);
        for (int idx = 0; idx < totalChunks; idx++) {
            int offset = idx * maxPayload;
            int sliceLen = Math.min(maxPayload, totalLen - offset);
            byte[] chunk = new byte[4 + sliceLen];
            chunk[0] = (byte) (msgSeq & 0xFF);
            chunk[1] = (byte) idx;
            chunk[2] = (byte) totalChunks;
            chunk[3] = 0x00;
            if (sliceLen > 0) {
                System.arraycopy(packet, offset, chunk, 4, sliceLen);
            }
            chunks.add(chunk);
        }
        return chunks;
    }

    public static final class BleReassembler {
        private boolean active;
        private int msgSeq;
        private int totalChunks;
        private long startedAtMs;
        private final Map<Integer, byte[]> chunks = new HashMap<>();

        public synchronized byte[] ingestChunk(byte[] chunk) {
            if (chunk == null || chunk.length < 4) return null;
            int seq = chunk[0] & 0xFF;
            int idx = chunk[1] & 0xFF;
            int total = chunk[2] & 0xFF;
            if (total == 0 || total > 64 || idx >= total) return null;

            long now = System.currentTimeMillis();
            if (!active || msgSeq != seq || totalChunks != total || (now - startedAtMs) > 10_000L) {
                active = true;
                msgSeq = seq;
                totalChunks = total;
                startedAtMs = now;
                chunks.clear();
            }

            chunks.put(idx, Arrays.copyOfRange(chunk, 4, chunk.length));
            if (chunks.size() == totalChunks) {
                ByteArrayOutputStream baos = new ByteArrayOutputStream();
                for (int i = 0; i < totalChunks; i++) {
                    byte[] part = chunks.get(i);
                    if (part == null) return null;
                    baos.write(part, 0, part.length);
                }
                reset();
                byte[] out = baos.toByteArray();
                return (out.length <= MAX_PACKET_LEN) ? out : null;
            }
            return null;
        }

        public synchronized void reset() {
            active = false;
            chunks.clear();
        }
    }

    public static byte[] encodePlaintextPacket(byte msgType, JSONObject json) {
        byte[] body = json.toString().getBytes(StandardCharsets.UTF_8);
        byte[] out = new byte[2 + body.length];
        out[0] = VERSION;
        out[1] = msgType;
        System.arraycopy(body, 0, out, 2, body.length);
        return out;
    }

    public static JSONObject decodePlaintextPacket(byte[] packet, byte expectedMsgType) throws JSONException {
        if (packet == null || packet.length < 3 || packet[0] != VERSION || packet[1] != expectedMsgType) {
            return null;
        }
        String jsonStr = new String(packet, 2, packet.length - 2, StandardCharsets.UTF_8);
        return new JSONObject(jsonStr);
    }

    public static byte[] buildPairHello(String androidId, String deviceName, byte[] pubKeyX963) throws JSONException {
        JSONObject j = new JSONObject();
        j.put("deviceId", androidId);
        j.put("deviceName", deviceName != null ? deviceName : "Android Phone");
        j.put("pubKey", Base64.getEncoder().encodeToString(pubKeyX963));
        return encodePlaintextPacket(MSG_PAIR_HELLO, j);
    }

    public static byte[] buildCallEventJson(String eventId, String state, String number, String name, long tsMs)
            throws JSONException {
        JSONObject j = new JSONObject();
        j.put("id", eventId);
        j.put("type", "call");
        j.put("state", state);
        j.put("number", number != null ? number : "");
        j.put("name", name != null ? name : "");
        j.put("ts", tsMs);
        return j.toString().getBytes(StandardCharsets.UTF_8);
    }

    public static byte[] buildNotificationEventJson(String eventId, String action, String appName,
                                                    String pkg, String title, String text, long tsMs)
            throws JSONException {
        return buildNotificationEventJson(eventId, eventId, action, appName, pkg, title, text, tsMs);
    }

    public static byte[] buildNotificationEventJson(String eventId, String notifKey, String action, String appName,
                                                    String pkg, String title, String text, long tsMs)
            throws JSONException {
        JSONObject j = new JSONObject();
        j.put("id", eventId);
        j.put("notifKey", notifKey != null ? notifKey : eventId);
        j.put("type", "notification");
        j.put("action", action);
        j.put("app", appName != null ? appName : "");
        j.put("pkg", pkg != null ? pkg : "");
        j.put("title", title != null ? title : "");
        j.put("text", text != null ? text : "");
        j.put("ts", tsMs);
        return j.toString().getBytes(StandardCharsets.UTF_8);
    }

    public static byte[] buildPingEventJson(String eventId, long tsMs) throws JSONException {
        JSONObject j = new JSONObject();
        j.put("id", eventId);
        j.put("type", "ping");
        j.put("ts", tsMs);
        return j.toString().getBytes(StandardCharsets.UTF_8);
    }
}
