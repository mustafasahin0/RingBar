#import <Foundation/Foundation.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <unistd.h>
#import "../src/RBCrypto.h"
#import "../src/RBProtocol.h"
#import "../src/RBStore.h"
#import "../src/RBEventRouter.h"
#import "../src/RBLanServer.h"
#import "../src/RBUpdater.h"

static int gFailures = 0;

#define RB_ASSERT(cond, msg, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: " msg "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
        gFailures++; \
        return; \
    } \
} while (0)

@interface RBTestDelegate : NSObject <RBEventRouterDelegate>
@property (nonatomic, strong) NSMutableArray<RBEvent *> *calls;
@property (nonatomic, strong) NSMutableArray<RBEvent *> *notifs;
@property (nonatomic, strong) NSMutableArray<RBEvent *> *pings;
@property (nonatomic, strong, nullable) RBPendingPairing *lastPairing;
@property (nonatomic) dispatch_semaphore_t pairingSem;
@property (nonatomic) dispatch_semaphore_t callSem;
@property (nonatomic) dispatch_semaphore_t notifSem;
@end

@implementation RBTestDelegate
- (instancetype)init {
    self = [super init];
    if (self) {
        _calls = [NSMutableArray array];
        _notifs = [NSMutableArray array];
        _pings = [NSMutableArray array];
        _pairingSem = dispatch_semaphore_create(0);
        _callSem = dispatch_semaphore_create(0);
        _notifSem = dispatch_semaphore_create(0);
    }
    return self;
}
- (void)eventRouter:(RBEventRouter *)router didReceivePairingRequest:(RBPendingPairing *)request {
    (void)router;
    self.lastPairing = request;
    dispatch_semaphore_signal(self.pairingSem);
}
- (void)eventRouter:(RBEventRouter *)router didFinishPairingApproved:(BOOL)approved deviceName:(NSString *)deviceName {
    (void)router; (void)approved; (void)deviceName;
}
- (void)eventRouter:(RBEventRouter *)router didReceiveCallEvent:(RBEvent *)event {
    (void)router;
    [self.calls addObject:event];
    dispatch_semaphore_signal(self.callSem);
}
- (void)eventRouter:(RBEventRouter *)router didReceiveNotificationEvent:(RBEvent *)event {
    (void)router;
    [self.notifs addObject:event];
    dispatch_semaphore_signal(self.notifSem);
}
- (void)eventRouter:(RBEventRouter *)router didReceivePing:(RBEvent *)event {
    (void)router;
    [self.pings addObject:event];
}
@end

static BOOL writeAll(int fd, const uint8_t *buf, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, buf + sent, len - sent, 0);
        if (n <= 0) return NO;
        sent += (size_t)n;
    }
    return YES;
}

static NSData *readTcpFramedPacket(int fd) {
    uint8_t hdr[4];
    size_t got = 0;
    while (got < 4) {
        ssize_t n = recv(fd, hdr + got, 4 - got, 0);
        if (n <= 0) return nil;
        got += (size_t)n;
    }
    uint32_t len = ((uint32_t)hdr[0] << 24) | ((uint32_t)hdr[1] << 16) | ((uint32_t)hdr[2] << 8) | (uint32_t)hdr[3];
    NSMutableData *buf = [NSMutableData dataWithLength:len];
    got = 0;
    while (got < len) {
        ssize_t n = recv(fd, (uint8_t *)buf.mutableBytes + got, len - got, 0);
        if (n <= 0) return nil;
        got += (size_t)n;
    }
    return buf;
}

static void testSharedVectors(NSString *vectorsPath) {
    NSData *raw = [NSData dataWithContentsOfFile:vectorsPath];
    RB_ASSERT(raw != nil, "Could not read test vectors at %s", vectorsPath.UTF8String);
    NSDictionary *v = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
    RB_ASSERT([v isKindOfClass:[NSDictionary class]], "Invalid JSON in test vectors");

    NSString *macId = v[@"macId"];
    NSString *andId = v[@"androidId"];
    NSData *macPriv = [RBCrypto dataFromHexString:v[@"macPrivateScalarHex"]];
    NSData *andPriv = [RBCrypto dataFromHexString:v[@"androidPrivateScalarHex"]];
    NSData *macPub = [RBCrypto dataFromHexString:v[@"macPublicKeyX963Hex"]];
    NSData *andPub = [RBCrypto dataFromHexString:v[@"androidPublicKeyX963Hex"]];
    NSData *expectedZ = [RBCrypto dataFromHexString:v[@"ecdhSharedSecretHex"]];
    NSData *expectedEnc = [RBCrypto dataFromHexString:v[@"encKeyHex"]];
    NSData *expectedMac = [RBCrypto dataFromHexString:v[@"macKeyHex"]];
    NSString *expectedSas = v[@"sasCode"];

    NSError *err = nil;
    RBEphemeralKeyPair *macKP = [RBCrypto importKeyPairWithPublicX963:macPub privateScalar:macPriv error:&err];
    RB_ASSERT(macKP != nil, "Failed to import mac keypair: %s", err.localizedDescription.UTF8String);
    RBEphemeralKeyPair *andKP = [RBCrypto importKeyPairWithPublicX963:andPub privateScalar:andPriv error:&err];
    RB_ASSERT(andKP != nil, "Failed to import android keypair: %s", err.localizedDescription.UTF8String);

    NSData *zMac = [RBCrypto computeECDHSharedSecretWithPrivateKey:macKP.privateKey peerPublicX963:andPub error:&err];
    NSData *zAnd = [RBCrypto computeECDHSharedSecretWithPrivateKey:andKP.privateKey peerPublicX963:macPub error:&err];
    RB_ASSERT([zMac isEqualToData:expectedZ], "Mac ECDH mismatch");
    RB_ASSERT([zAnd isEqualToData:expectedZ], "Android ECDH mismatch");

    RBDerivedKeys *dk = [RBCrypto deriveKeysFromSharedSecret:zMac
                                               macPublicX963:macPub
                                           androidPublicX963:andPub
                                                       macId:macId
                                                   androidId:andId];
    RB_ASSERT(dk != nil, "HKDF derivation failed");
    RB_ASSERT([dk.encKey isEqualToData:expectedEnc], "encKey mismatch");
    RB_ASSERT([dk.macKey isEqualToData:expectedMac], "macKey mismatch");
    RB_ASSERT([dk.sasCode isEqualToString:expectedSas], "SAS mismatch: got %s expected %s",
              dk.sasCode.UTF8String, expectedSas.UTF8String);
    RB_ASSERT([dk.formattedSasCode isEqualToString:@"021 050"], "Formatted SAS mismatch");

    // Envelope encryption & decryption exact vector check
    NSDictionary *encVec = v[@"encrypt"];
    NSData *iv = [RBCrypto dataFromHexString:encVec[@"ivHex"]];
    NSData *plain = [encVec[@"plaintextUtf8"] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *expectedWire = [RBCrypto dataFromHexString:encVec[@"wirePacketHex"]];

    NSData *sealed = [RBCrypto sealEnvelopeWithMsgType:(uint8_t)[encVec[@"msgType"] unsignedIntValue]
                                           senderIdHex:encVec[@"senderIdHex"]
                                             plaintext:plain
                                                encKey:dk.encKey
                                                macKey:dk.macKey
                                            explicitIV:iv
                                                 error:&err];
    RB_ASSERT([sealed isEqualToData:expectedWire], "Sealed wire packet mismatch");

    NSString *senderOut = nil;
    NSData *opened = [RBCrypto openEnvelope:sealed
                            expectedMsgType:RBMsgTypeEncryptedEvent
                                     encKey:dk.encKey
                                     macKey:dk.macKey
                                senderIdOut:&senderOut
                                      error:&err];
    RB_ASSERT([opened isEqualToData:plain], "Opened plaintext mismatch");
    RB_ASSERT([senderOut isEqualToString:andId], "Sender ID mismatch");

    // Tamper test (flip 1 bit in ciphertext and verify MAC rejects BEFORE decrypt)
    NSMutableData *tampered = [sealed mutableCopy];
    ((uint8_t *)tampered.mutableBytes)[30] ^= 0x01;
    NSData *bad = [RBCrypto openEnvelope:tampered
                         expectedMsgType:RBMsgTypeEncryptedEvent
                                  encKey:dk.encKey
                                  macKey:dk.macKey
                             senderIdOut:nil
                                   error:&err];
    RB_ASSERT(bad == nil, "Tampered packet was not rejected!");

    // BLE chunking & out-of-order reassembly check
    NSDictionary *bleVec = v[@"bleChunking"];
    NSArray<NSString *> *expectedChunksHex = bleVec[@"chunksHex"];
    NSArray<NSData *> *chunks = [RBProtocol chunkPacketForBle:expectedWire
                                                       msgSeq:(uint8_t)[bleVec[@"msgSeq"] unsignedIntValue]
                                                          mtu:[bleVec[@"mtu"] unsignedIntegerValue]];
    RB_ASSERT(chunks.count == expectedChunksHex.count, "BLE chunk count mismatch");
    for (NSUInteger i = 0; i < chunks.count; i++) {
        NSString *gotHex = [RBCrypto hexStringFromData:chunks[i]];
        RB_ASSERT([gotHex isEqualToString:expectedChunksHex[i]], "BLE chunk %lu mismatch", (unsigned long)i);
    }

    RBBleReassembler *reassembler = [[RBBleReassembler alloc] init];
    NSData *reassembled = nil;
    // Deliver chunks out of order (last first, then 0..n-2)
    reassembled = [reassembler ingestChunk:chunks.lastObject];
    RB_ASSERT(reassembled == nil, "Premature BLE reassembly");
    for (NSUInteger i = 0; i + 1 < chunks.count; i++) {
        reassembled = [reassembler ingestChunk:chunks[i]];
    }
    RB_ASSERT([reassembled isEqualToData:expectedWire], "BLE out-of-order reassembly mismatch");

    printf("PASS: testSharedVectors\n");
}

static void testTcpFrameDecoderFragmentation(void) {
    NSData *p1 = [@"0123456789abcdef" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *p2 = [@"hello-ringbar-world" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *stream = [NSMutableData data];
    [stream appendData:[RBProtocol encodeTcpFrame:p1]];
    [stream appendData:[RBProtocol encodeTcpFrame:p2]];

    RBTcpFrameDecoder *dec = [[RBTcpFrameDecoder alloc] init];
    NSMutableArray<NSData *> *got = [NSMutableArray array];
    const uint8_t *bytes = (const uint8_t *)stream.bytes;
    for (NSUInteger i = 0; i < stream.length; i += 3) {
        NSUInteger n = MIN((NSUInteger)3, stream.length - i);
        [dec appendData:[NSData dataWithBytes:bytes + i length:n]];
        NSError *err = nil;
        NSArray<NSData *> *drained = [dec drainPacketsWithError:&err];
        RB_ASSERT(err == nil, "Unexpected frame error");
        [got addObjectsFromArray:drained];
    }
    RB_ASSERT(got.count == 2, "Expected 2 packets, got %lu", (unsigned long)got.count);
    RB_ASSERT([got[0] isEqualToData:p1] && [got[1] isEqualToData:p2], "Decoded packet payloads mismatch");
    printf("PASS: testTcpFrameDecoderFragmentation\n");
}

static void testLoopbackPairingAndEvents(void) {
    NSString *tmpPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"ringbar-test-%u.json", arc4random()]];
    RBStore *store = [[RBStore alloc] initWithFilePath:tmpPath];
    RBEventRouter *router = [[RBEventRouter alloc] initWithStore:store];
    RBTestDelegate *delegate = [[RBTestDelegate alloc] init];
    router.delegate = delegate;

    RBLanServer *server = [[RBLanServer alloc] initWithRouter:router];
    dispatch_semaphore_t readySem = dispatch_semaphore_create(0);
    __block uint16_t boundPort = 0;
    server.onReadyBlock = ^(uint16_t port) {
        boundPort = port;
        dispatch_semaphore_signal(readySem);
    };
    RB_ASSERT([server startWithPort:0 advertiseBonjour:NO], "Failed to start LAN server");

    // Pump main runloop briefly so onReadyBlock fires
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (boundPort == 0 && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    RB_ASSERT(boundPort > 0, "Server failed to bind ephemeral port");

    // Connect POSIX TCP client simulating Android phone
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    RB_ASSERT(fd >= 0, "socket failed");
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(boundPort);
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);
    RB_ASSERT(connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0, "connect failed");

    // Step 1: Send PAIR_HELLO
    NSString *androidId = @"abcdef0123456789";
    RBEphemeralKeyPair *andKP = [RBCrypto generateEphemeralKeyPair:nil];
    NSData *helloPkt = [RBProtocol encodePlaintextPacket:RBMsgTypePairHello jsonObject:@{
        @"deviceId": androidId,
        @"deviceName": @"Pixel 9 Test",
        @"pubKey": [andKP.publicKeyX963 base64EncodedStringWithOptions:0]
    }];
    NSData *helloFrame = [RBProtocol encodeTcpFrame:helloPkt];
    RB_ASSERT(writeAll(fd, helloFrame.bytes, helloFrame.length), "Failed to send PAIR_HELLO");

    // Step 2: Receive PAIR_CHALLENGE
    NSData *chalPkt = readTcpFramedPacket(fd);
    RB_ASSERT(chalPkt != nil, "Did not receive PAIR_CHALLENGE");
    RBMsgType chalType = 0;
    NSDictionary *chalJson = [RBProtocol decodePlaintextPacket:chalPkt msgTypeOut:&chalType];
    RB_ASSERT(chalType == RBMsgTypePairChallenge && chalJson != nil, "Invalid PAIR_CHALLENGE");
    NSData *macPub = [[NSData alloc] initWithBase64EncodedString:chalJson[@"pubKey"] options:0];
    NSData *shared = [RBCrypto computeECDHSharedSecretWithPrivateKey:andKP.privateKey peerPublicX963:macPub error:nil];
    RBDerivedKeys *andDerived = [RBCrypto deriveKeysFromSharedSecret:shared
                                                       macPublicX963:macPub
                                                   androidPublicX963:andKP.publicKeyX963
                                                               macId:chalJson[@"deviceId"]
                                                           androidId:androidId];
    RB_ASSERT(andDerived != nil, "Android key derivation failed");

    // Wait for main-thread delegate pairing request and verify SAS matches!
    deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
    while (delegate.lastPairing == nil && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    RB_ASSERT(delegate.lastPairing != nil, "Delegate did not receive pairing request");
    RB_ASSERT([delegate.lastPairing.sasCode isEqualToString:andDerived.sasCode], "SAS mismatch across loopback!");

    // Step 3: Approve pairing on Mac and receive encrypted PAIR_RESULT on client
    RB_ASSERT([router approvePendingPairing], "approvePendingPairing failed");
    NSData *pairResultPkt = readTcpFramedPacket(fd);
    RB_ASSERT(pairResultPkt != nil, "Did not receive PAIR_RESULT");
    NSData *pairResultPlain = [RBCrypto openEnvelope:pairResultPkt
                                     expectedMsgType:RBMsgTypePairResult
                                              encKey:andDerived.encKey
                                              macKey:andDerived.macKey
                                         senderIdOut:nil
                                               error:nil];
    NSDictionary *pairResJson = [RBProtocol decodeJSONData:pairResultPlain];
    RB_ASSERT([pairResJson[@"approved"] boolValue] == YES, "PAIR_RESULT not approved");

    // Step 4: Send encrypted incoming call + duplicate (simulating failover) + enriched update + notification
    int64_t now = [RBProtocol currentTimeMillis];
    NSDictionary *call1 = @{
        @"id": @"call-100-1", @"type": @"call", @"state": @"ringing",
        @"number": @"", @"name": @"", @"ts": @(now)
    };
    NSData *call1Pkt = [RBCrypto sealEnvelopeWithMsgType:RBMsgTypeEncryptedEvent
                                             senderIdHex:androidId
                                               plaintext:[RBProtocol encodeJSONObject:call1]
                                                  encKey:andDerived.encKey
                                                  macKey:andDerived.macKey
                                              explicitIV:nil
                                                   error:nil];
    NSData *call1Frame = [RBProtocol encodeTcpFrame:call1Pkt];
    // Send twice to test deduplication!
    RB_ASSERT(writeAll(fd, call1Frame.bytes, call1Frame.length), "Failed to send call1");
    NSData *ack1 = readTcpFramedPacket(fd);
    RB_ASSERT(ack1 != nil, "Missing ack1");
    RB_ASSERT(writeAll(fd, call1Frame.bytes, call1Frame.length), "Failed to send duplicate call1");
    NSData *ack1Dup = readTcpFramedPacket(fd);
    RB_ASSERT(ack1Dup != nil, "Missing ack1Dup");

    // Send enriched ringing event with resolved contact name
    NSDictionary *call2 = @{
        @"id": @"call-100-2", @"type": @"call", @"state": @"ringing",
        @"number": @"+15550001111", @"name": @"Bob", @"ts": @(now + 50)
    };
    NSData *call2Frame = [RBProtocol encodeTcpFrame:[RBCrypto sealEnvelopeWithMsgType:RBMsgTypeEncryptedEvent
                                                                          senderIdHex:androidId
                                                                            plaintext:[RBProtocol encodeJSONObject:call2]
                                                                               encKey:andDerived.encKey
                                                                               macKey:andDerived.macKey
                                                                           explicitIV:nil
                                                                                error:nil]];
    RB_ASSERT(writeAll(fd, call2Frame.bytes, call2Frame.length), "Failed to send call2");
    NSData *ack2 = readTcpFramedPacket(fd);
    RB_ASSERT(ack2 != nil, "Missing ack2");

    // Send app notification
    NSDictionary *notif = @{
        @"id": @"n-99", @"type": @"notification", @"action": @"posted",
        @"app": @"WhatsApp", @"pkg": @"com.whatsapp",
        @"title": @"Bob", @"text": @"Pick up!", @"ts": @(now + 100)
    };
    NSData *notifFrame = [RBProtocol encodeTcpFrame:[RBCrypto sealEnvelopeWithMsgType:RBMsgTypeEncryptedEvent
                                                                          senderIdHex:androidId
                                                                            plaintext:[RBProtocol encodeJSONObject:notif]
                                                                               encKey:andDerived.encKey
                                                                               macKey:andDerived.macKey
                                                                           explicitIV:nil
                                                                                error:nil]];
    RB_ASSERT(writeAll(fd, notifFrame.bytes, notifFrame.length), "Failed to send notif");
    NSData *ack3 = readTcpFramedPacket(fd);
    RB_ASSERT(ack3 != nil, "Missing ack3");

    // Pump main runloop for delegate callbacks
    deadline = [NSDate dateWithTimeIntervalSinceNow:1.5];
    while ((delegate.calls.count < 2 || delegate.notifs.count < 1) && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }

    RB_ASSERT(delegate.calls.count == 2, "Expected 2 deduplicated call callbacks, got %lu", (unsigned long)delegate.calls.count);
    RB_ASSERT([delegate.calls.lastObject.callerName isEqualToString:@"Bob"], "Expected enriched caller name Bob");
    RB_ASSERT(delegate.notifs.count == 1, "Expected 1 notification callback");
    RB_ASSERT([delegate.notifs.firstObject.appName isEqualToString:@"WhatsApp"], "Expected WhatsApp app name");
    // History should have merged the 2 ringing updates into 1 call + 1 notif = 2 entries!
    RB_ASSERT(router.recentHistory.count == 2, "Expected 2 merged history entries, got %lu", (unsigned long)router.recentHistory.count);

    close(fd);
    [server stop];
    [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
    printf("PASS: testLoopbackPairingAndEvents\n");
}

static void testUpdaterSemverAndHeaderParsing(void) {
    int a = 0, b = 0, c = 0;
    RB_ASSERT(RBParseSemver("v1.2.3", &a, &b, &c) && a == 1 && b == 2 && c == 3, "Parse v1.2.3 failed");
    RB_ASSERT(RBParseSemver("1.4", &a, &b, &c) && a == 1 && b == 4 && c == 0, "Parse 1.4 failed");
    RB_ASSERT(!RBParseSemver("not-a-ver", &a, &b, &c), "Invalid semver accepted");
    RB_ASSERT(!RBParseSemver("v1.2.3-beta", &a, &b, &c), "Pre-release suffix accepted");

    RB_ASSERT(RBIsVersionNewer("v1.0.1", "v1.0.0"), "Patch bump should be newer");
    RB_ASSERT(RBIsVersionNewer("v1.1.0", "v1.0.9"), "Minor bump should be newer");
    RB_ASSERT(RBIsVersionNewer("v2.0.0", "v1.9.9"), "Major bump should be newer");
    RB_ASSERT(!RBIsVersionNewer("v1.0.0", "v1.0.0"), "Equal version should not be newer");
    RB_ASSERT(!RBIsVersionNewer("v0.9.9", "v1.0.0"), "Older version should not be newer");

    char tag[16] = {0};
    const char *goodHeaders =
        "HTTP/2 302 \r\n"
        "server: GitHub.com\r\n"
        "location: https://github.com/mustafasahin0/RingBar/releases/tag/v1.2.5\r\n"
        "content-length: 0\r\n\r\n";
    RB_ASSERT(RBExtractGitHubReleaseTag(goodHeaders, tag), "Failed to extract valid GitHub release tag");
    RB_ASSERT(strcmp(tag, "v1.2.5") == 0, "Expected v1.2.5, got %s", tag);

    const char *twoPartHeaders =
        "HTTP/2 302\r\n"
        "Location: https://github.com/mustafasahin0/RingBar/releases/tag/v2.1?ref=test\r\n";
    RB_ASSERT(RBExtractGitHubReleaseTag(twoPartHeaders, tag), "Failed to extract 2-part tag");
    RB_ASSERT(strcmp(tag, "v2.1.0") == 0, "Expected v2.1.0, got %s", tag);

    const char *noReleaseHeaders =
        "HTTP/2 404\r\n"
        "location: https://github.com/mustafasahin0/RingBar/releases\r\n";
    RB_ASSERT(!RBExtractGitHubReleaseTag(noReleaseHeaders, tag), "404 releases page should not extract tag");

    printf("PASS: testUpdaterSemverAndHeaderParsing\n");
}

static void testVerificationCodeExtraction(void) {
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"Your Google verification code is 482910."] isEqualToString:@"482910"],
              "Failed to extract 6-digit verification code");
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"G-482910 is your Google verification code."] isEqualToString:@"482910"],
              "Failed to extract G-prefixed verification code");
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"Use 123-456 as your login OTP"] isEqualToString:@"123456"],
              "Failed to normalize hyphenated OTP");
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"Use 778 990 to confirm sign in"] isEqualToString:@"778990"],
              "Failed to normalize spaced OTP");
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"Security PIN: 7492"] isEqualToString:@"7492"],
              "Failed to extract 4-digit PIN");
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"Your one-time passcode for 2026 tax portal is 903812"] isEqualToString:@"903812"],
              "Should prefer 6-digit code over 4-digit year");

    // International & language-agnostic G-XXXXXX OTP extraction
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"G-482910 ist dein Bestaetigungswert."] isEqualToString:@"482910"],
              "Failed to extract G-XXXXXX without English keywords");
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"Doğrulama kodunuz: 739104"] isEqualToString:@"739104"],
              "Failed to extract Turkish verification code");
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"Tek kullanımlık şifre: 882190"] isEqualToString:@"882190"],
              "Failed to extract Turkish sifre OTP");
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"Tu código de acceso es 419022"] isEqualToString:@"419022"],
              "Failed to extract Spanish OTP");
    RB_ASSERT([[RBProtocol extractVerificationCodeFromText:@"Dein Sicherheitscode lautet 660123"] isEqualToString:@"660123"],
              "Failed to extract German OTP");

    // Copyable phone number filter (rejects VoIP call labels like "WhatsApp Call")
    RB_ASSERT([RBProtocol isCopyablePhoneNumber:@"+1 (555) 019-2834"], "Valid US phone number rejected");
    RB_ASSERT([RBProtocol isCopyablePhoneNumber:@"555-0199"], "Short valid phone number rejected");
    RB_ASSERT([RBProtocol isCopyablePhoneNumber:@"*67 555 1234"], "Dialer prefix phone number rejected");
    RB_ASSERT(![RBProtocol isCopyablePhoneNumber:@"WhatsApp Call"], "VoIP label wrongly accepted as phone number");
    RB_ASSERT(![RBProtocol isCopyablePhoneNumber:@"Telegram Video"], "VoIP video label wrongly accepted");
    RB_ASSERT(![RBProtocol isCopyablePhoneNumber:@"12"], "Too-short number accepted");
    RB_ASSERT(![RBProtocol isCopyablePhoneNumber:@""], "Empty string accepted");

    // RBEvent cached verificationCode
    RBEvent *otpEv = [[RBEvent alloc] init];
    otpEv.type = RBEventTypeNotification;
    otpEv.notifAction = RBNotifActionPosted;
    otpEv.title = @"Bank";
    otpEv.text = @"Your login code is 551209";
    RB_ASSERT([otpEv.verificationCode isEqualToString:@"551209"], "RBEvent.verificationCode mismatch");

    // Non-OTP false positive guards
    RB_ASSERT([RBProtocol extractVerificationCodeFromText:@"Meet me at 1234 Main St at 2026"] == nil,
              "Non-keyword text should not extract code");
    RB_ASSERT([RBProtocol extractVerificationCodeFromText:@"Shipping order 884921 arrived"] == nil,
              "Substring 'pin' inside 'Shipping' must not trigger extraction");
    RB_ASSERT([RBProtocol extractVerificationCodeFromText:@"Annual 2026 security update completed"] == nil,
              "4-digit year should not be extracted as code");
    RB_ASSERT([RBProtocol extractVerificationCodeFromText:@"Login fee is $1234.56"] == nil,
              "Currency amount should not be extracted as code");

    printf("PASS: testVerificationCodeExtraction\n");
}

static void testStorePreferencesPauseAndDeterministicPort(void) {
    NSString *tmpPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"ringbar-store-%u.json", arc4random()]];
    RBStore *store = [[RBStore alloc] initWithFilePath:tmpPath];

    uint16_t p1 = store.preferredLanPort;
    RB_ASSERT(p1 >= 49152 && p1 < 59152, "Preferred port out of high range: %u", (unsigned)p1);
    RB_ASSERT(store.notifSoundEnabled == YES, "Default notifSoundEnabled should be YES");
    RB_ASSERT(store.hidePreviewsEnabled == NO, "Default hidePreviewsEnabled should be NO");
    RB_ASSERT(store.autoCopyOtpEnabled == NO, "Default autoCopyOtpEnabled should be NO");
    RB_ASSERT([store.ringSoundName isEqualToString:@"Glass"], "Default ringSoundName should be Glass");

    store.notifSoundEnabled = NO;
    store.hidePreviewsEnabled = YES;
    store.autoCopyOtpEnabled = YES;
    store.ringSoundName = @"Submarine";
    [store pauseForSeconds:3600 fromMs:1000000LL];
    RB_ASSERT([store isAlertsPausedAtMs:1000000LL], "Should be paused right after pauseForSeconds");
    RB_ASSERT([store isAlertsPausedAtMs:1000000LL + 3599000LL], "Should still be paused at 59m59s");
    RB_ASSERT(![store isAlertsPausedAtMs:1000000LL + 3600000LL], "Pause should expire at 60m");
    RB_ASSERT([store remainingPauseSecondsAtMs:1000000LL + 1800000LL] == 1800, "Remaining pause should be 1800s");

    // Reload from disk and verify persistence + deterministic port stability
    RBStore *reloaded = [[RBStore alloc] initWithFilePath:tmpPath];
    RB_ASSERT(reloaded.preferredLanPort == p1, "Preferred port must stay stable across reloads");
    RB_ASSERT(reloaded.notifSoundEnabled == NO, "notifSoundEnabled did not persist");
    RB_ASSERT(reloaded.hidePreviewsEnabled == YES, "hidePreviewsEnabled did not persist");
    RB_ASSERT(reloaded.autoCopyOtpEnabled == YES, "autoCopyOtpEnabled did not persist");
    RB_ASSERT([reloaded.ringSoundName isEqualToString:@"Submarine"], "ringSoundName did not persist");
    RB_ASSERT([reloaded isAlertsPausedAtMs:1000000LL + 1000LL], "pausedUntilMs did not persist");

    // Invalid ringtone falls back cleanly to Glass
    reloaded.ringSoundName = @"NonExistentSound";
    RB_ASSERT([reloaded.ringSoundName isEqualToString:@"Glass"], "Invalid ringtone should sanitize to Glass");

    // Clearing expired pause
    RB_ASSERT([reloaded clearExpiredPauseAtMs:1000000LL + 4000000LL], "Expired pause should report cleared");
    RB_ASSERT(reloaded.pausedUntilMs == 0, "Expired pause should reset pausedUntilMs to 0");

    [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
    printf("PASS: testStorePreferencesPauseAndDeterministicPort\n");
}

static void testPreferredPortAndConflictFallback(void) {
    NSString *tmpPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"ringbar-port-%u.json", arc4random()]];
    RBStore *store = [[RBStore alloc] initWithFilePath:tmpPath];
    RBEventRouter *router = [[RBEventRouter alloc] initWithStore:store];
    uint16_t pref = store.preferredLanPort;

    // 1. Uncontested preferred port binds deterministically
    RBLanServer *server1 = [[RBLanServer alloc] initWithRouter:router];
    __block uint16_t bound1 = 0;
    server1.onReadyBlock = ^(uint16_t port) { bound1 = port; };
    RB_ASSERT([server1 startWithPreferredPort:pref advertiseBonjour:NO], "Failed to start server1");
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (bound1 == 0 && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    RB_ASSERT(bound1 == pref, "Expected preferred port %u, got %u", (unsigned)pref, (unsigned)bound1);
    [server1 stop];

    // 2. Contested preferred port transparently falls back to an ephemeral port
    uint16_t contestedPort = (pref < 59150) ? (uint16_t)(pref + 1) : (uint16_t)(pref - 1);
    int blocker = socket(AF_INET6, SOCK_STREAM, 0);
    RB_ASSERT(blocker >= 0, "blocker socket failed");
    int v6only = 0;
    setsockopt(blocker, IPPROTO_IPV6, IPV6_V6ONLY, &v6only, sizeof(v6only));
    struct sockaddr_in6 sin6;
    memset(&sin6, 0, sizeof(sin6));
    sin6.sin6_family = AF_INET6;
    sin6.sin6_port = htons(contestedPort);
    sin6.sin6_addr = in6addr_any;
    int bindRc = bind(blocker, (struct sockaddr *)&sin6, sizeof(sin6));
    RB_ASSERT(bindRc == 0 && listen(blocker, 4) == 0, "Failed to hold preferred port %u", (unsigned)contestedPort);

    RBLanServer *server2 = [[RBLanServer alloc] initWithRouter:router];
    __block uint16_t bound2 = 0;
    server2.onReadyBlock = ^(uint16_t port) { bound2 = port; };
    RB_ASSERT([server2 startWithPreferredPort:contestedPort advertiseBonjour:NO], "Failed to start server2");
    deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (bound2 == 0 && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    RB_ASSERT(bound2 > 0 && bound2 != contestedPort, "Expected ephemeral fallback port != %u, got %u", (unsigned)contestedPort, (unsigned)bound2);

    [server2 stop];
    close(blocker);
    [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
    printf("PASS: testPreferredPortAndConflictFallback\n");
}

static void testLanServerClientCapEvictsOldest(void) {
    NSString *tmpPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"ringbar-cap-%u.json", arc4random()]];
    RBStore *store = [[RBStore alloc] initWithFilePath:tmpPath];
    RBEventRouter *router = [[RBEventRouter alloc] initWithStore:store];
    RBLanServer *server = [[RBLanServer alloc] initWithRouter:router];

    __block uint16_t boundPort = 0;
    server.onReadyBlock = ^(uint16_t port) { boundPort = port; };
    RB_ASSERT([server startWithPort:0 advertiseBonjour:NO], "Failed to start server for cap test");

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (boundPort == 0 && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    RB_ASSERT(boundPort > 0, "Cap test server failed to bind");

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(boundPort);
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);

    int fds[5] = {-1, -1, -1, -1, -1};
    for (int i = 0; i < 5; i++) {
        fds[i] = socket(AF_INET, SOCK_STREAM, 0);
        RB_ASSERT(fds[i] >= 0, "socket %d failed", i);
        RB_ASSERT(connect(fds[i], (struct sockaddr *)&addr, sizeof(addr)) == 0, "connect %d failed", i);
        usleep(30000);
    }

    // The 5th connection should evict the oldest (fds[0]) while fds[4] remains fully functional
    struct timeval tv;
    tv.tv_sec = 1;
    tv.tv_usec = 0;
    setsockopt(fds[0], SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    uint8_t probe = 0;
    ssize_t r0 = recv(fds[0], &probe, 1, 0);
    RB_ASSERT(r0 == 0 || r0 < 0, "Oldest client socket was not evicted when cap exceeded");

    RBEphemeralKeyPair *kp = [RBCrypto generateEphemeralKeyPair:nil];
    NSData *hello = [RBProtocol encodePlaintextPacket:RBMsgTypePairHello jsonObject:@{
        @"deviceId": @"1122334455667788",
        @"deviceName": @"CapCheck",
        @"pubKey": [kp.publicKeyX963 base64EncodedStringWithOptions:0]
    }];
    NSData *frame = [RBProtocol encodeTcpFrame:hello];
    RB_ASSERT(writeAll(fds[4], frame.bytes, frame.length), "Failed writing on 5th client");
    NSData *chal = readTcpFramedPacket(fds[4]);
    RB_ASSERT(chal != nil, "5th client did not receive PAIR_CHALLENGE");

    for (int i = 0; i < 5; i++) {
        if (fds[i] >= 0) close(fds[i]);
    }
    [server stop];
    [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
    printf("PASS: testLanServerClientCapEvictsOldest\n");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *vectorsPath = (argc > 1)
            ? [NSString stringWithUTF8String:argv[1]]
            : @"../protocol/test-vectors.json";
        testSharedVectors(vectorsPath);
        testTcpFrameDecoderFragmentation();
        testUpdaterSemverAndHeaderParsing();
        testVerificationCodeExtraction();
        testStorePreferencesPauseAndDeterministicPort();
        testPreferredPortAndConflictFallback();
        testLanServerClientCapEvictsOldest();
        testLoopbackPairingAndEvents();

        if (gFailures == 0) {
            printf("ALL MACOS TESTS PASSED!\n");
            return 0;
        } else {
            fprintf(stderr, "MACOS TESTS FAILED: %d failure(s)\n", gFailures);
            return 1;
        }
    }
}
