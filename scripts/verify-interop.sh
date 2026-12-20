#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="/tmp/ringbar-interop-$$"
mkdir -p "$TMP_DIR"
SERVER_PID=""
cleanup() {
    if [ -n "$SERVER_PID" ]; then
        kill "$SERVER_PID" 2>/dev/null || true
        wait "$SERVER_PID" 2>/dev/null || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

if [ -z "${JAVA_HOME:-}" ] && [ -d "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home" ]; then
    export JAVA_HOME="/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"

SDK="$(xcrun --show-sdk-path)"
cat > "$TMP_DIR/interop_server.m" <<'OBJC'
#import <Foundation/Foundation.h>
#import "RBCrypto.h"
#import "RBProtocol.h"
#import "RBStore.h"
#import "RBEventRouter.h"
#import "RBLanServer.h"

@interface InteropDelegate : NSObject <RBEventRouterDelegate>
@property (nonatomic, strong) RBEventRouter *router;
@property (nonatomic) int receivedEvents;
@end

@implementation InteropDelegate
- (void)eventRouter:(RBEventRouter *)router didReceivePairingRequest:(RBPendingPairing *)request {
    printf("OBJC_SAS=%s\n", request.sasCode.UTF8String);
    fflush(stdout);
    [router approvePendingPairing];
}
- (void)eventRouter:(RBEventRouter *)router didFinishPairingApproved:(BOOL)approved deviceName:(NSString *)deviceName {
    (void)router;
    printf("OBJC_PAIRED=%d:%s\n", approved ? 1 : 0, deviceName.UTF8String);
    fflush(stdout);
}
- (void)eventRouter:(RBEventRouter *)router didReceiveCallEvent:(RBEvent *)event {
    (void)router;
    printf("OBJC_CALL=%s:%s:%s\n",
           event.callState == RBCallStateRinging ? "ringing" : "answered",
           event.callerName.UTF8String,
           event.callerNumber.UTF8String);
    fflush(stdout);
    self.receivedEvents++;
}
- (void)eventRouter:(RBEventRouter *)router didReceiveNotificationEvent:(RBEvent *)event {
    (void)router;
    printf("OBJC_NOTIF=%s:%s:%s\n", event.appName.UTF8String, event.title.UTF8String, event.text.UTF8String);
    fflush(stdout);
    self.receivedEvents++;
}
- (void)eventRouter:(RBEventRouter *)router didReceivePing:(RBEvent *)event {
    (void)router; (void)event;
    printf("OBJC_PING=ok\n");
    fflush(stdout);
    self.receivedEvents++;
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *statePath = [NSString stringWithUTF8String:argv[1]];
        RBStore *store = [[RBStore alloc] initWithFilePath:statePath];
        RBEventRouter *router = [[RBEventRouter alloc] initWithStore:store];
        InteropDelegate *del = [[InteropDelegate alloc] init];
        del.router = router;
        router.delegate = del;

        RBLanServer *server = [[RBLanServer alloc] initWithRouter:router];
        server.onReadyBlock = ^(uint16_t port) {
            printf("OBJC_PORT=%u\n", (unsigned)port);
            fflush(stdout);
        };
        [server startWithPort:0 advertiseBonjour:NO];

        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
        while (del.receivedEvents < 4 && [deadline timeIntervalSinceNow] > 0) {
            [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        // Let the LAN queue finish flushing the final encrypted ACK before tearing down the listener
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
        [server stop];
        return (del.receivedEvents == 4) ? 0 : 1;
    }
}
OBJC

echo "==> Compiling Objective-C interop server..."
clang -fobjc-arc -mmacosx-version-min=13.0 -isysroot "$SDK" -I"$ROOT_DIR/macos/src" \
    "$ROOT_DIR/macos/src/RBCrypto.m" \
    "$ROOT_DIR/macos/src/RBProtocol.m" \
    "$ROOT_DIR/macos/src/RBStore.m" \
    "$ROOT_DIR/macos/src/RBEventRouter.m" \
    "$ROOT_DIR/macos/src/RBLanServer.m" \
    "$TMP_DIR/interop_server.m" \
    -framework Foundation -framework Network -framework Security \
    -o "$TMP_DIR/interop_server"

cat > "$TMP_DIR/InteropClient.java" <<'JAVA'
import com.ringbar.android.crypto.RingCrypto;
import com.ringbar.android.protocol.Protocol;
import org.json.JSONObject;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Base64;

public class InteropClient {
    public static void main(String[] args) throws Exception {
        int port = Integer.parseInt(args[0]);
        String androidId = "1234567890abcdef";
        try (Socket sock = new Socket()) {
            sock.connect(new InetSocketAddress("127.0.0.1", port), 3000);
            sock.setSoTimeout(4000);
            OutputStream out = sock.getOutputStream();
            InputStream in = sock.getInputStream();

            // 1. Live ECDH + HKDF + SAS Pairing over TCP with Objective-C server
            RingCrypto.EphemeralKeyPair kp = RingCrypto.generateEphemeralKeyPair();
            out.write(Protocol.encodeTcpFrame(Protocol.buildPairHello(androidId, "Pixel 9 Java", kp.publicKeyX963)));
            out.flush();

            JSONObject chal = Protocol.decodePlaintextPacket(Protocol.readTcpFrame(in), Protocol.MSG_PAIR_CHALLENGE);
            String macId = chal.getString("deviceId");
            byte[] macPub = Base64.getDecoder().decode(chal.getString("pubKey"));
            byte[] shared = RingCrypto.computeECDHSharedSecret(kp.privateKey, macPub);
            RingCrypto.DerivedKeys keys = RingCrypto.deriveKeys(shared, macPub, kp.publicKeyX963, macId, androidId);
            System.out.println("JAVA_SAS=" + keys.sasCode);

            RingCrypto.OpenedEnvelope pairRes = RingCrypto.openEnvelope(
                    Protocol.readTcpFrame(in), Protocol.MSG_PAIR_RESULT, keys.encKey, keys.macKey);
            JSONObject pairJson = new JSONObject(new String(pairRes.plaintext, StandardCharsets.UTF_8));
            if (!pairJson.getBoolean("approved")) throw new AssertionError("Not approved");

            // 2. Send encrypted ringing call, answered call, WhatsApp notification, and ping
            long now = System.currentTimeMillis();
            byte[][] events = new byte[][]{
                    Protocol.buildCallEventJson("c-1", "ringing", "+15551234567", "Alice Smith", now),
                    Protocol.buildCallEventJson("c-2", "answered", "+15551234567", "Alice Smith", now + 10),
                    Protocol.buildNotificationEventJson("n-1", "posted", "WhatsApp", "com.whatsapp", "Alice", "Hey there!", now + 20),
                    Protocol.buildPingEventJson("p-1", now + 30)
            };
            for (byte[] ev : events) {
                byte[] pkt = RingCrypto.sealEnvelope(Protocol.MSG_ENCRYPTED_EVENT, androidId, ev, keys.encKey, keys.macKey, null);
                out.write(Protocol.encodeTcpFrame(pkt));
                out.flush();
                RingCrypto.OpenedEnvelope ack = RingCrypto.openEnvelope(
                        Protocol.readTcpFrame(in), Protocol.MSG_ENCRYPTED_ACK, keys.encKey, keys.macKey);
                JSONObject ackJson = new JSONObject(new String(ack.plaintext, StandardCharsets.UTF_8));
                if (!ackJson.getBoolean("ok")) throw new AssertionError("Bad ACK");
            }
            System.out.println("JAVA_ALL_ACKED=true");
        }
    }
}
JAVA

JSON_JAR="$(find "$HOME/.gradle/caches" -name 'json-20240303.jar' | head -n 1)"
ANDROID_CLASSES="$ROOT_DIR/android/app/build/intermediates/javac/debug/compileDebugJavaWithJavac/classes"

echo "==> Compiling Java interop client against Android classes..."
javac -cp "$ANDROID_CLASSES:$JSON_JAR" "$TMP_DIR/InteropClient.java" -d "$TMP_DIR"

echo "==> Running live Objective-C <-> Java TCP interop test..."
"$TMP_DIR/interop_server" "$TMP_DIR/state.json" > "$TMP_DIR/server.out" &
SERVER_PID=$!

PORT=""
for _ in $(seq 1 40); do
    if grep -q "^OBJC_PORT=" "$TMP_DIR/server.out" 2>/dev/null; then
        PORT="$(grep "^OBJC_PORT=" "$TMP_DIR/server.out" | head -n 1 | cut -d= -f2)"
        break
    fi
    sleep 0.05
done
[ -n "$PORT" ] || { echo "Server failed to start"; cat "$TMP_DIR/server.out"; exit 1; }

java -cp "$TMP_DIR:$ANDROID_CLASSES:$JSON_JAR" InteropClient "$PORT" > "$TMP_DIR/client.out"
wait "$SERVER_PID"
SERVER_PID=""

cat "$TMP_DIR/server.out"
cat "$TMP_DIR/client.out"

OBJC_SAS="$(grep '^OBJC_SAS=' "$TMP_DIR/server.out" | cut -d= -f2)"
JAVA_SAS="$(grep '^JAVA_SAS=' "$TMP_DIR/client.out" | cut -d= -f2)"
[ "$OBJC_SAS" = "$JAVA_SAS" ] || { echo "SAS MISMATCH: OBJC=$OBJC_SAS JAVA=$JAVA_SAS"; exit 1; }
grep -q "^OBJC_CALL=ringing:Alice Smith:+15551234567$" "$TMP_DIR/server.out"
grep -q "^OBJC_CALL=answered:Alice Smith:+15551234567$" "$TMP_DIR/server.out"
grep -q "^OBJC_NOTIF=WhatsApp:Alice:Hey there!$" "$TMP_DIR/server.out"
grep -q "^OBJC_PING=ok$" "$TMP_DIR/server.out"
grep -q "^JAVA_ALL_ACKED=true$" "$TMP_DIR/client.out"

echo ""
echo "PASS: Live Objective-C (macOS) <-> Pure Java (Android) encrypted pairing & event delivery verified! (SAS=$OBJC_SAS)"
