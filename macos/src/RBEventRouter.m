#import "RBEventRouter.h"
#import "RBCrypto.h"

static const NSUInteger kRBMaxHistoryItems = 25;
static const NSUInteger kRBMaxSeenIds = 128;
static const int64_t kRBTimestampWindowMs = 300000; // 5 minutes

@interface RBPendingPairing ()
@property (nonatomic, readwrite, copy) NSString *androidDeviceId;
@property (nonatomic, readwrite, copy) NSString *androidDeviceName;
@property (nonatomic, readwrite, copy) NSString *sasCode;
@property (nonatomic, readwrite, copy) NSString *formattedSasCode;
@property (nonatomic, readwrite) RBTransportKind transport;
@property (nonatomic, copy) NSData *encKey;
@property (nonatomic, copy) NSData *macKey;
@property (nonatomic, copy) RBReplyBlock replyBlock;
@property (nonatomic) NSTimeInterval createdAt;
@end

@implementation RBPendingPairing
@end

@implementation RBEventRouter {
    NSMutableArray<NSString *> *_seenEventIds;
    NSMutableSet<NSString *> *_seenEventIdSet;
    NSMutableArray<RBEvent *> *_history;
    RBPendingPairing *_pendingPairing;
    RBEvent *_activeCall;
    NSDate *_lastSeenDate;
    RBTransportKind _lastTransport;
}

- (instancetype)initWithStore:(RBStore *)store {
    self = [super init];
    if (self) {
        _store = store;
        _enforceTimestampWindow = YES;
        _seenEventIds = [NSMutableArray arrayWithCapacity:kRBMaxSeenIds];
        _seenEventIdSet = [NSMutableSet setWithCapacity:kRBMaxSeenIds];
        _history = [NSMutableArray arrayWithCapacity:kRBMaxHistoryItems];
    }
    return self;
}

- (nullable RBEvent *)activeCall {
    @synchronized (self) { return _activeCall; }
}

- (nullable NSDate *)lastSeenDate {
    @synchronized (self) { return _lastSeenDate; }
}

- (RBTransportKind)lastTransport {
    @synchronized (self) { return _lastTransport; }
}

- (NSArray<RBEvent *> *)recentHistory {
    @synchronized (self) { return [_history copy]; }
}

- (void)handleIncomingPacket:(NSData *)packet
                   transport:(RBTransportKind)transport
                  replyBlock:(RBReplyBlock)replyBlock {
    if (packet.length < 2) return;
    const uint8_t *bytes = (const uint8_t *)packet.bytes;
    if (bytes[0] != kRBProtocolVersion) return;
    RBMsgType msgType = (RBMsgType)bytes[1];

    if (msgType == RBMsgTypePairHello) {
        [self handlePairHello:packet transport:transport replyBlock:replyBlock];
    } else if (msgType == RBMsgTypeEncryptedEvent) {
        [self handleEncryptedEvent:packet transport:transport replyBlock:replyBlock];
    }
}

- (void)handlePairHello:(NSData *)packet
              transport:(RBTransportKind)transport
             replyBlock:(RBReplyBlock)replyBlock {
    RBMsgType decodedType = 0;
    NSDictionary *json = [RBProtocol decodePlaintextPacket:packet msgTypeOut:&decodedType];
    if (!json || decodedType != RBMsgTypePairHello) return;

    NSString *androidId = [json[@"deviceId"] isKindOfClass:[NSString class]] ? [json[@"deviceId"] lowercaseString] : nil;
    NSString *androidName = [json[@"deviceName"] isKindOfClass:[NSString class]] ? json[@"deviceName"] : @"Android Phone";
    NSString *pubKeyB64 = [json[@"pubKey"] isKindOfClass:[NSString class]] ? json[@"pubKey"] : nil;
    if (androidId.length != 16 || [RBCrypto dataFromHexString:androidId].length != 8 || !pubKeyB64) {
        return;
    }
    NSData *androidPubX963 = [[NSData alloc] initWithBase64EncodedString:pubKeyB64 options:0];
    if (androidPubX963.length != 65) return;

    RBEphemeralKeyPair *macKeys = [RBCrypto generateEphemeralKeyPair:nil];
    if (!macKeys) return;

    NSData *shared = [RBCrypto computeECDHSharedSecretWithPrivateKey:macKeys.privateKey
                                                      peerPublicX963:androidPubX963
                                                               error:nil];
    if (!shared) return;

    RBDerivedKeys *derived = [RBCrypto deriveKeysFromSharedSecret:shared
                                                    macPublicX963:macKeys.publicKeyX963
                                                androidPublicX963:androidPubX963
                                                            macId:self.store.macId
                                                        androidId:androidId];
    if (!derived) return;

    RBPendingPairing *pending = [[RBPendingPairing alloc] init];
    pending.androidDeviceId = androidId;
    pending.androidDeviceName = androidName.length > 0 ? androidName : @"Android Phone";
    pending.sasCode = derived.sasCode;
    pending.formattedSasCode = derived.formattedSasCode;
    pending.transport = transport;
    pending.encKey = derived.encKey;
    pending.macKey = derived.macKey;
    pending.replyBlock = replyBlock;
    pending.createdAt = [NSDate timeIntervalSinceReferenceDate];

    @synchronized (self) {
        _pendingPairing = pending;
    }

    NSDictionary *challengeJson = @{
        @"deviceId": self.store.macId,
        @"deviceName": self.store.macName,
        @"pubKey": [macKeys.publicKeyX963 base64EncodedStringWithOptions:0]
    };
    NSData *challengePkt = [RBProtocol encodePlaintextPacket:RBMsgTypePairChallenge jsonObject:challengeJson];
    if (challengePkt && replyBlock) {
        replyBlock(challengePkt);
    }

    id<RBEventRouterDelegate> del = self.delegate;
    if (del) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [del eventRouter:self didReceivePairingRequest:pending];
        });
    }
}

- (BOOL)approvePendingPairing {
    RBPendingPairing *pending = nil;
    @synchronized (self) {
        pending = _pendingPairing;
        _pendingPairing = nil;
    }
    if (!pending) return NO;

    [self.store savePairedDeviceId:pending.androidDeviceId
                        deviceName:pending.androidDeviceName
                            encKey:pending.encKey
                            macKey:pending.macKey];

    NSDictionary *resultJson = @{
        @"approved": @YES,
        @"macId": self.store.macId,
        @"macName": self.store.macName
    };
    NSData *plain = [RBProtocol encodeJSONObject:resultJson];
    NSData *pkt = [RBCrypto sealEnvelopeWithMsgType:RBMsgTypePairResult
                                        senderIdHex:self.store.macId
                                          plaintext:plain
                                             encKey:pending.encKey
                                             macKey:pending.macKey
                                         explicitIV:nil
                                              error:nil];
    if (pkt && pending.replyBlock) {
        pending.replyBlock(pkt);
    }

    @synchronized (self) {
        _lastSeenDate = [NSDate date];
        _lastTransport = pending.transport;
    }

    id<RBEventRouterDelegate> del = self.delegate;
    if (del) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [del eventRouter:self didFinishPairingApproved:YES deviceName:pending.androidDeviceName];
        });
    }
    return YES;
}

- (void)rejectPendingPairing {
    RBPendingPairing *pending = nil;
    @synchronized (self) {
        pending = _pendingPairing;
        _pendingPairing = nil;
    }
    if (!pending) return;

    NSDictionary *resultJson = @{ @"approved": @NO, @"reason": @"rejected" };
    NSData *plain = [RBProtocol encodeJSONObject:resultJson];
    NSData *pkt = [RBCrypto sealEnvelopeWithMsgType:RBMsgTypePairResult
                                        senderIdHex:self.store.macId
                                          plaintext:plain
                                             encKey:pending.encKey
                                             macKey:pending.macKey
                                         explicitIV:nil
                                              error:nil];
    if (pkt && pending.replyBlock) {
        pending.replyBlock(pkt);
    }

    id<RBEventRouterDelegate> del = self.delegate;
    if (del) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [del eventRouter:self didFinishPairingApproved:NO deviceName:nil];
        });
    }
}

- (void)handleEncryptedEvent:(NSData *)packet
                   transport:(RBTransportKind)transport
                  replyBlock:(RBReplyBlock)replyBlock {
    if (!self.store.isPaired) return;

    NSData *encKey = self.store.encKey;
    NSData *macKey = self.store.macKey;
    NSString *expectedSender = self.store.pairedDeviceId;
    if (!encKey || !macKey || !expectedSender) return;

    NSString *senderId = nil;
    NSData *plaintext = [RBCrypto openEnvelope:packet
                               expectedMsgType:RBMsgTypeEncryptedEvent
                                        encKey:encKey
                                        macKey:macKey
                                   senderIdOut:&senderId
                                         error:nil];
    if (!plaintext || ![senderId isEqualToString:expectedSender]) {
        return;
    }

    RBEvent *event = [RBEvent eventFromJSONData:plaintext transport:transport];
    if (!event) return;

    if (self.enforceTimestampWindow) {
        int64_t diff = llabs([RBProtocol currentTimeMillis] - event.timestampMs);
        if (diff > kRBTimestampWindowMs) {
            return;
        }
    }

    // Always send ACK immediately once authenticated
    NSDictionary *ackJson = @{ @"ackId": event.eventId, @"ok": @YES };
    NSData *ackPlain = [RBProtocol encodeJSONObject:ackJson];
    NSData *ackPkt = [RBCrypto sealEnvelopeWithMsgType:RBMsgTypeEncryptedAck
                                           senderIdHex:self.store.macId
                                             plaintext:ackPlain
                                                encKey:encKey
                                                macKey:macKey
                                            explicitIV:nil
                                                 error:nil];
    if (ackPkt && replyBlock) {
        replyBlock(ackPkt);
    }

    BOOL isDuplicate = NO;
    @synchronized (self) {
        _lastSeenDate = [NSDate date];
        _lastTransport = transport;

        // Deduplicate by eventId (except ringing enrichment updates which use a new eventId per update)
        if ([_seenEventIdSet containsObject:event.eventId]) {
            isDuplicate = YES;
        } else {
            [_seenEventIdSet addObject:event.eventId];
            [_seenEventIds addObject:event.eventId];
            if (_seenEventIds.count > kRBMaxSeenIds) {
                NSString *oldest = _seenEventIds.firstObject;
                [_seenEventIds removeObjectAtIndex:0];
                if (oldest) [_seenEventIdSet removeObject:oldest];
            }
        }

        if (!isDuplicate) {
            if (event.type == RBEventTypeCall) {
                if (event.callState == RBCallStateRinging) {
                    // Merge enriched caller details into existing ringing call if needed
                    if (_activeCall && _activeCall.callState == RBCallStateRinging) {
                        if (event.callerName.length == 0 && _activeCall.callerName.length > 0) {
                            event.callerName = _activeCall.callerName;
                        }
                        if (event.callerNumber.length == 0 && _activeCall.callerNumber.length > 0) {
                            event.callerNumber = _activeCall.callerNumber;
                        }
                    }
                    _activeCall = event;
                    if (_history.count > 0 && _history.firstObject.type == RBEventTypeCall &&
                        _history.firstObject.callState == RBCallStateRinging &&
                        llabs(event.timestampMs - _history.firstObject.timestampMs) < 15000) {
                        _history[0] = event;
                    } else {
                        [self prependHistoryLocked:event];
                    }
                } else {
                    if (event.callerName.length == 0 && _activeCall.callerName.length > 0) {
                        event.callerName = _activeCall.callerName;
                    }
                    if (event.callerNumber.length == 0 && _activeCall.callerNumber.length > 0) {
                        event.callerNumber = _activeCall.callerNumber;
                    }
                    _activeCall = nil;
                    if (event.callState == RBCallStateMissed) {
                        if (_history.count > 0 && _history.firstObject.type == RBEventTypeCall &&
                            _history.firstObject.callState == RBCallStateRinging) {
                            _history[0] = event;
                        } else {
                            [self prependHistoryLocked:event];
                        }
                    }
                }
            } else if (event.type == RBEventTypeNotification && event.notifAction == RBNotifActionPosted) {
                [self prependHistoryLocked:event];
            }
        }
    }

    if (isDuplicate) return;

    id<RBEventRouterDelegate> del = self.delegate;
    if (!del) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        if (event.type == RBEventTypeCall) {
            [del eventRouter:self didReceiveCallEvent:event];
        } else if (event.type == RBEventTypeNotification) {
            [del eventRouter:self didReceiveNotificationEvent:event];
        } else if (event.type == RBEventTypePing) {
            [del eventRouter:self didReceivePing:event];
        }
    });
}

- (void)prependHistoryLocked:(RBEvent *)event {
    [_history insertObject:event atIndex:0];
    while (_history.count > kRBMaxHistoryItems) {
        [_history removeLastObject];
    }
}

- (void)clearActiveCallLocally {
    @synchronized (self) {
        _activeCall = nil;
    }
}

- (void)clearHistory {
    @synchronized (self) {
        [_history removeAllObjects];
    }
}

@end
