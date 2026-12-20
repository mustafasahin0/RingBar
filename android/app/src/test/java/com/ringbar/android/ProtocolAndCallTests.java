package com.ringbar.android;

import com.ringbar.android.call.CallStateTracker;
import com.ringbar.android.crypto.RingCrypto;
import com.ringbar.android.protocol.Protocol;
import com.ringbar.android.service.NotificationFilter;
import com.ringbar.android.transport.TransportManager;
import com.ringbar.android.update.UpdateChecker;

import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Test;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

import static org.junit.Assert.*;

public class ProtocolAndCallTests {

    private JSONObject loadSharedVectors() throws Exception {
        // Resolve protocol/test-vectors.json whether cwd is android/ or android/app/
        Path[] candidates = new Path[]{
                Paths.get("../../protocol/test-vectors.json"),
                Paths.get("../protocol/test-vectors.json"),
                Paths.get("protocol/test-vectors.json")
        };
        for (Path p : candidates) {
            if (Files.exists(p)) {
                return new JSONObject(new String(Files.readAllBytes(p), StandardCharsets.UTF_8));
            }
        }
        throw new IllegalStateException("Could not locate protocol/test-vectors.json from " + Paths.get("").toAbsolutePath());
    }

    @Test
    public void testSharedCrossPlatformCryptoAndBleVectors() throws Exception {
        JSONObject v = loadSharedVectors();

        String macId = v.getString("macId");
        String andId = v.getString("androidId");
        byte[] macPriv = RingCrypto.fromHex(v.getString("macPrivateScalarHex"));
        byte[] andPriv = RingCrypto.fromHex(v.getString("androidPrivateScalarHex"));
        byte[] macPub = RingCrypto.fromHex(v.getString("macPublicKeyX963Hex"));
        byte[] andPub = RingCrypto.fromHex(v.getString("androidPublicKeyX963Hex"));
        byte[] expectedZ = RingCrypto.fromHex(v.getString("ecdhSharedSecretHex"));
        byte[] expectedEnc = RingCrypto.fromHex(v.getString("encKeyHex"));
        byte[] expectedMac = RingCrypto.fromHex(v.getString("macKeyHex"));
        String expectedSas = v.getString("sasCode");

        // 1. P-256 ECDH exact vector check
        RingCrypto.EphemeralKeyPair macKP = RingCrypto.importKeyPairFromScalar(macPub, macPriv);
        RingCrypto.EphemeralKeyPair andKP = RingCrypto.importKeyPairFromScalar(andPub, andPriv);

        byte[] zMac = RingCrypto.computeECDHSharedSecret(macKP.privateKey, andPub);
        byte[] zAnd = RingCrypto.computeECDHSharedSecret(andKP.privateKey, macPub);
        assertArrayEquals("Mac ECDH mismatch", expectedZ, zMac);
        assertArrayEquals("Android ECDH mismatch", expectedZ, zAnd);

        // 2. HKDF-SHA256 + unsigned 32-bit SAS (with MSB=1 and leading zero!)
        RingCrypto.DerivedKeys dk = RingCrypto.deriveKeys(zAnd, macPub, andPub, macId, andId);
        assertArrayEquals("encKey mismatch", expectedEnc, dk.encKey);
        assertArrayEquals("macKey mismatch", expectedMac, dk.macKey);
        assertEquals("SAS mismatch", expectedSas, dk.sasCode);
        assertEquals("Formatted SAS mismatch", "021 050", dk.formattedSasCode());

        // 3. Encrypt-then-MAC AES-256-CTR (counter wrap) + HMAC-SHA256 exact wire bytes
        JSONObject encVec = v.getJSONObject("encrypt");
        byte[] iv = RingCrypto.fromHex(encVec.getString("ivHex"));
        byte[] plain = encVec.getString("plaintextUtf8").getBytes(StandardCharsets.UTF_8);
        byte[] expectedWire = RingCrypto.fromHex(encVec.getString("wirePacketHex"));

        byte[] sealed = RingCrypto.sealEnvelope(
                (byte) encVec.getInt("msgType"),
                encVec.getString("senderIdHex"),
                plain,
                dk.encKey,
                dk.macKey,
                iv
        );
        assertArrayEquals("Sealed wire packet mismatch", expectedWire, sealed);

        RingCrypto.OpenedEnvelope opened = RingCrypto.openEnvelope(
                sealed, Protocol.MSG_ENCRYPTED_EVENT, dk.encKey, dk.macKey);
        assertEquals(andId, opened.senderIdHex);
        assertArrayEquals(plain, opened.plaintext);

        // 4. Tamper detection
        byte[] tampered = sealed.clone();
        tampered[30] ^= 0x01;
        try {
            RingCrypto.openEnvelope(tampered, Protocol.MSG_ENCRYPTED_EVENT, dk.encKey, dk.macKey);
            fail("Expected GeneralSecurityException on tampered packet");
        } catch (GeneralSecurityException expected) {
            // Expected
        }

        // 5. BLE MTU=23 chunking & out-of-order reassembly exact vector check
        JSONObject bleVec = v.getJSONObject("bleChunking");
        JSONArray expectedChunks = bleVec.getJSONArray("chunksHex");
        List<byte[]> chunks = Protocol.chunkForBle(
                expectedWire, bleVec.getInt("msgSeq"), bleVec.getInt("mtu"));
        assertEquals(expectedChunks.length(), chunks.size());
        for (int i = 0; i < chunks.size(); i++) {
            assertEquals("BLE chunk " + i, expectedChunks.getString(i), RingCrypto.toHex(chunks.get(i)));
        }

        Protocol.BleReassembler reassembler = new Protocol.BleReassembler();
        assertNull(reassembler.ingestChunk(chunks.get(chunks.size() - 1)));
        byte[] reassembled = null;
        for (int i = 0; i < chunks.size() - 1; i++) {
            reassembled = reassembler.ingestChunk(chunks.get(i));
        }
        assertArrayEquals("BLE out-of-order reassembly mismatch", expectedWire, reassembled);
    }

    @Test
    public void testRandomEphemeralKeyExchangeRoundTrip() throws Exception {
        RingCrypto.EphemeralKeyPair a = RingCrypto.generateEphemeralKeyPair();
        RingCrypto.EphemeralKeyPair b = RingCrypto.generateEphemeralKeyPair();
        assertEquals(65, a.publicKeyX963.length);
        assertEquals(0x04, a.publicKeyX963[0]);

        byte[] z1 = RingCrypto.computeECDHSharedSecret(a.privateKey, b.publicKeyX963);
        byte[] z2 = RingCrypto.computeECDHSharedSecret(b.privateKey, a.publicKeyX963);
        assertArrayEquals(z1, z2);
    }

    @Test
    public void testTcpFrameEncodeDecode() throws Exception {
        byte[] p1 = Protocol.buildPingEventJson("ping-1", 1000L);
        byte[] p2 = Protocol.buildCallEventJson("call-1", "ringing", "+15551234567", "Alice", 2000L);
        ByteArrayOutputStream baos = new ByteArrayOutputStream();
        baos.write(Protocol.encodeTcpFrame(p1));
        baos.write(Protocol.encodeTcpFrame(p2));

        ByteArrayInputStream bais = new ByteArrayInputStream(baos.toByteArray());
        assertArrayEquals(p1, Protocol.readTcpFrame(bais));
        assertArrayEquals(p2, Protocol.readTcpFrame(bais));
    }

    @Test
    public void testCallStateTrackerAndroid9DoubleBroadcastAndOutgoing() {
        CallStateTracker tracker = new CallStateTracker();

        // Outgoing call: IDLE -> OFFHOOK -> IDLE (must emit nothing!)
        assertNull(tracker.onPhoneState(CallStateTracker.PhoneState.OFFHOOK, "+1555", "Mom", 1000L));
        assertNull(tracker.onPhoneState(CallStateTracker.PhoneState.IDLE, null, null, 5000L));

        // Incoming call with Android 9+ double RINGING broadcast (null number first, then populated number)
        CallStateTracker.CallTransition t1 = tracker.onPhoneState(CallStateTracker.PhoneState.RINGING, null, null, 10_000L);
        assertNotNull(t1);
        assertEquals("ringing", t1.wireState);
        assertEquals("", t1.number);
        assertTrue(tracker.isRinging());

        // Second broadcast with number + resolved contact name -> emits enriched ringing update
        CallStateTracker.CallTransition t2 = tracker.onPhoneState(CallStateTracker.PhoneState.RINGING, "+15550001111", "Alice", 10_050L);
        assertNotNull(t2);
        assertEquals("ringing", t2.wireState);
        assertEquals("+15550001111", t2.number);
        assertEquals("Alice", t2.callerName);
        assertNotEquals(t1.eventId, t2.eventId);

        // Duplicate identical RINGING broadcast -> suppressed
        assertNull(tracker.onPhoneState(CallStateTracker.PhoneState.RINGING, "+15550001111", "Alice", 10_100L));

        // Answered -> OFFHOOK
        CallStateTracker.CallTransition t3 = tracker.onPhoneState(CallStateTracker.PhoneState.OFFHOOK, null, null, 15_000L);
        assertNotNull(t3);
        assertEquals("answered", t3.wireState);
        assertFalse(tracker.isRinging());

        // Ended -> IDLE
        CallStateTracker.CallTransition t4 = tracker.onPhoneState(CallStateTracker.PhoneState.IDLE, null, null, 30_000L);
        assertNotNull(t4);
        assertEquals("ended", t4.wireState);

        // Missed incoming call with notification fallback enrichment
        CallStateTracker.CallTransition m1 = tracker.onPhoneState(CallStateTracker.PhoneState.RINGING, null, null, 40_000L);
        assertNotNull(m1);
        CallStateTracker.CallTransition mEnrich = tracker.enrichRingingFromNotification("Bob", 40_200L);
        assertNotNull(mEnrich);
        assertEquals("Bob", mEnrich.callerName);
        CallStateTracker.CallTransition m2 = tracker.onPhoneState(CallStateTracker.PhoneState.IDLE, null, null, 55_000L);
        assertNotNull(m2);
        assertEquals("missed", m2.wireState);
        assertEquals("Bob", m2.callerName);
    }

    @Test
    public void testUpdateCheckerSemverAndRedirectHeader() {
        assertArrayEquals(new int[]{1, 2, 3}, UpdateChecker.parseSemver("v1.2.3"));
        assertArrayEquals(new int[]{1, 4, 0}, UpdateChecker.parseSemver("1.4"));
        assertNull(UpdateChecker.parseSemver("invalid"));
        assertNull(UpdateChecker.parseSemver("v1.2.3-beta"));

        assertTrue(UpdateChecker.isVersionNewer("v1.0.1", "v1.0.0"));
        assertTrue(UpdateChecker.isVersionNewer("v1.1.0", "v1.0.9"));
        assertTrue(UpdateChecker.isVersionNewer("v2.0.0", "v1.9.9"));
        assertFalse(UpdateChecker.isVersionNewer("v1.0.0", "v1.0.0"));
        assertFalse(UpdateChecker.isVersionNewer("v0.9.9", "v1.0.0"));

        assertEquals("v1.2.5", UpdateChecker.extractReleaseTagFromLocation(
                "https://github.com/mustafasahin0/RingBar/releases/tag/v1.2.5"));
        assertEquals("v2.1.0", UpdateChecker.extractReleaseTagFromLocation(
                "https://github.com/mustafasahin0/RingBar/releases/tag/v2.1?ref=test"));
        assertNull(UpdateChecker.extractReleaseTagFromLocation(
                "https://github.com/mustafasahin0/RingBar/releases"));
    }

    @Test
    public void testNotificationFilterAllowlistAndSorting() {
        Set<String> allowed = new HashSet<>(Arrays.asList(
                "com.whatsapp",
                "com.google.android.apps.messaging"
        ));

        // Filter disabled -> forwards all valid packages
        assertTrue(NotificationFilter.shouldForward("com.instagram.android", false, Collections.emptySet()));
        assertFalse(NotificationFilter.shouldForward("", false, allowed));

        // Filter enabled -> forwards strictly allowed packages only
        assertTrue(NotificationFilter.shouldForward("com.whatsapp", true, allowed));
        assertTrue(NotificationFilter.shouldForward("com.google.android.apps.messaging", true, allowed));
        assertFalse(NotificationFilter.shouldForward("com.instagram.android", true, allowed));
        assertFalse(NotificationFilter.shouldForward("com.whatsapp", true, Collections.emptySet()));

        // Sorting & search: selected apps pinned to top alphabetically, then unselected alphabetically
        List<NotificationFilter.AppEntry> apps = Arrays.asList(
                new NotificationFilter.AppEntry("Zoom", "us.zoom.videomeetings"),
                new NotificationFilter.AppEntry("WhatsApp", "com.whatsapp"),
                new NotificationFilter.AppEntry("Calendar", "com.google.android.calendar"),
                new NotificationFilter.AppEntry("Messages", "com.google.android.apps.messaging")
        );
        List<NotificationFilter.AppEntry> sorted = NotificationFilter.filterAndSortApps(apps, allowed, "");
        assertEquals(4, sorted.size());
        assertEquals("Messages", sorted.get(0).label);
        assertEquals("WhatsApp", sorted.get(1).label);
        assertEquals("Calendar", sorted.get(2).label);
        assertEquals("Zoom", sorted.get(3).label);

        // Search matches label or package name case-insensitively
        List<NotificationFilter.AppEntry> searched = NotificationFilter.filterAndSortApps(apps, allowed, "whats");
        assertEquals(1, searched.size());
        assertEquals("com.whatsapp", searched.get(0).packageName);
    }

    @Test
    public void testReachabilityBackoffAndHighPriorityBypass() {
        TransportManager.ReachabilityBackoff backoff = new TransportManager.ReachabilityBackoff();

        // Initially no backoff
        assertFalse(backoff.shouldSkip(false, true, 1000L));

        // After delivery failure on Wi-Fi, notifications back off for 25s
        backoff.recordFailure(10_000L, true);
        assertTrue(backoff.shouldSkip(false, true, 10_500L));
        assertTrue(backoff.shouldSkip(false, true, 34_999L));
        // Incoming calls & manual test pings ALWAYS bypass backoff
        assertFalse(backoff.shouldSkip(true, true, 10_500L));
        // Backoff expires cleanly after 25s
        assertFalse(backoff.shouldSkip(false, true, 35_000L));

        // Failure off Wi-Fi clears immediately when phone reconnects to Wi-Fi
        backoff.recordFailure(50_000L, false);
        assertTrue(backoff.shouldSkip(false, false, 51_000L));
        assertFalse(backoff.shouldSkip(false, true, 51_000L));

        // Success clears active backoff immediately
        backoff.recordFailure(60_000L, true);
        assertTrue(backoff.shouldSkip(false, true, 61_000L));
        backoff.recordSuccess();
        assertFalse(backoff.shouldSkip(false, true, 61_000L));
    }

    @Test
    public void testSilentImportanceFiltering() {
        // IMPORTANCE_UNSPECIFIED (-1000) is never suppressed
        assertFalse(NotificationFilter.shouldSuppressImportance(-1000, true));
        assertFalse(NotificationFilter.shouldSuppressImportance(-1000, false));

        // IMPORTANCE_MIN (1) always suppressed
        assertTrue(NotificationFilter.shouldSuppressImportance(NotificationFilter.IMPORTANCE_MIN, true));
        assertTrue(NotificationFilter.shouldSuppressImportance(NotificationFilter.IMPORTANCE_MIN, false));

        // IMPORTANCE_LOW (2, Android "Silent") suppressed only when skipSilent is ON
        assertTrue(NotificationFilter.shouldSuppressImportance(NotificationFilter.IMPORTANCE_LOW, true));
        assertFalse(NotificationFilter.shouldSuppressImportance(NotificationFilter.IMPORTANCE_LOW, false));

        // IMPORTANCE_DEFAULT (3) and IMPORTANCE_HIGH (4) are never suppressed
        assertFalse(NotificationFilter.shouldSuppressImportance(3, true));
        assertFalse(NotificationFilter.shouldSuppressImportance(4, true));
    }

    @Test
    public void testVoipCallClassification() {
        // Android 12+ CallStyle: CALL_TYPE_INCOMING always rings
        assertEquals(NotificationFilter.VoipCallAction.RINGING,
                NotificationFilter.classifyVoipCall(NotificationFilter.CALL_TYPE_INCOMING, false, false, false, false));

        // Android 12+ CallStyle: CALL_TYPE_ONGOING transitions tracked ringing -> ANSWERED, untracked -> IGNORE
        assertEquals(NotificationFilter.VoipCallAction.ANSWERED,
                NotificationFilter.classifyVoipCall(NotificationFilter.CALL_TYPE_ONGOING, false, false, true, true));
        assertEquals(NotificationFilter.VoipCallAction.IGNORE,
                NotificationFilter.classifyVoipCall(NotificationFilter.CALL_TYPE_ONGOING, false, false, true, false));
        assertEquals(NotificationFilter.VoipCallAction.ANSWERED,
                NotificationFilter.classifyVoipCall(NotificationFilter.CALL_TYPE_SCREENING, false, false, false, true));

        // Legacy VoIP apps (callType == 0): fullScreenIntent or FLAG_INSISTENT means ringing
        assertEquals(NotificationFilter.VoipCallAction.RINGING,
                NotificationFilter.classifyVoipCall(NotificationFilter.CALL_TYPE_UNKNOWN, true, false, false, false));
        assertEquals(NotificationFilter.VoipCallAction.RINGING,
                NotificationFilter.classifyVoipCall(NotificationFilter.CALL_TYPE_UNKNOWN, false, true, false, false));

        // Legacy VoIP apps: chronometer means active ongoing call (never ringing)
        assertEquals(NotificationFilter.VoipCallAction.ANSWERED,
                NotificationFilter.classifyVoipCall(NotificationFilter.CALL_TYPE_UNKNOWN, true, false, true, true));
        assertEquals(NotificationFilter.VoipCallAction.IGNORE,
                NotificationFilter.classifyVoipCall(NotificationFilter.CALL_TYPE_UNKNOWN, true, false, true, false));

        // Plain missed-call notification without ringing signals -> IGNORE when untracked (allows normal notif fallback)
        assertEquals(NotificationFilter.VoipCallAction.IGNORE,
                NotificationFilter.classifyVoipCall(NotificationFilter.CALL_TYPE_UNKNOWN, false, false, false, false));
    }

    @Test
    public void testNoisyNotificationAndGroupSenderFormatting() {
        assertTrue(NotificationFilter.isNoisyNotification("transport", false, false));
        assertTrue(NotificationFilter.isNoisyNotification("progress", false, false));
        assertTrue(NotificationFilter.isNoisyNotification("sys", false, false));
        assertTrue(NotificationFilter.isNoisyNotification("service", false, false));
        assertTrue(NotificationFilter.isNoisyNotification("status", false, false));
        assertTrue(NotificationFilter.isNoisyNotification(null, true, false));
        assertTrue(NotificationFilter.isNoisyNotification(null, false, true));

        assertFalse(NotificationFilter.isNoisyNotification("msg", false, false));
        assertFalse(NotificationFilter.isNoisyNotification("email", false, false));
        assertFalse(NotificationFilter.isNoisyNotification(null, false, false));

        // Group chat prepends sender when distinct from title
        assertEquals("Bob: See you at 5",
                NotificationFilter.formatSenderMessage("Family Chat", "Bob", "See you at 5"));
        // 1-on-1 chat where title already equals sender does NOT duplicate
        assertEquals("See you at 5",
                NotificationFilter.formatSenderMessage("Bob", "Bob", "See you at 5"));
        // Already prefixed text does NOT duplicate
        assertEquals("Bob: See you at 5",
                NotificationFilter.formatSenderMessage("Family Chat", "Bob", "Bob: See you at 5"));
        // Empty sender leaves text untouched
        assertEquals("Hello",
                NotificationFilter.formatSenderMessage("Group", "", "Hello"));
    }
}
