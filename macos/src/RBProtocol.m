#import "RBProtocol.h"

const uint8_t kRBProtocolVersion = 0x01;
const NSUInteger kRBMaxPacketLength = 65536;
NSString * const kRBBonjourServiceType = @"_ringbar._tcp";
NSString * const kRBBleServiceUUID = @"7B3F4A10-9C2E-4D85-B1A4-6E2F90C15201";
NSString * const kRBBleRxCharUUID  = @"7B3F4A10-9C2E-4D85-B1A4-6E2F90C15202";
NSString * const kRBBleTxCharUUID  = @"7B3F4A10-9C2E-4D85-B1A4-6E2F90C15203";

static NSString *RBStringField(NSDictionary *dict, NSString *key) {
    id val = dict[key];
    return [val isKindOfClass:[NSString class]] ? (NSString *)val : @"";
}

@implementation RBEvent

+ (nullable instancetype)eventFromJSONData:(NSData *)data transport:(RBTransportKind)transport {
    NSDictionary *dict = [RBProtocol decodeJSONData:data];
    if (!dict) return nil;

    NSString *eventId = RBStringField(dict, @"id");
    NSString *typeStr = RBStringField(dict, @"type");
    if (eventId.length == 0 || typeStr.length == 0) return nil;

    RBEvent *ev = [[RBEvent alloc] init];
    ev.eventId = eventId;
    ev.transport = transport;

    id tsVal = dict[@"ts"];
    ev.timestampMs = [tsVal isKindOfClass:[NSNumber class]] ? [tsVal longLongValue] : [RBProtocol currentTimeMillis];

    if ([typeStr isEqualToString:@"call"]) {
        ev.type = RBEventTypeCall;
        NSString *state = RBStringField(dict, @"state");
        if ([state isEqualToString:@"ringing"]) ev.callState = RBCallStateRinging;
        else if ([state isEqualToString:@"answered"]) ev.callState = RBCallStateAnswered;
        else if ([state isEqualToString:@"missed"]) ev.callState = RBCallStateMissed;
        else if ([state isEqualToString:@"ended"]) ev.callState = RBCallStateEnded;
        else return nil;
        ev.callerNumber = RBStringField(dict, @"number");
        ev.callerName = RBStringField(dict, @"name");
    } else if ([typeStr isEqualToString:@"notification"]) {
        ev.type = RBEventTypeNotification;
        NSString *action = RBStringField(dict, @"action");
        ev.notifAction = [action isEqualToString:@"removed"] ? RBNotifActionRemoved : RBNotifActionPosted;
        NSString *nKey = RBStringField(dict, @"notifKey");
        ev.notifKey = nKey.length > 0 ? nKey : eventId;
        ev.appName = RBStringField(dict, @"app");
        ev.packageName = RBStringField(dict, @"pkg");
        ev.title = RBStringField(dict, @"title");
        ev.text = RBStringField(dict, @"text");
    } else if ([typeStr isEqualToString:@"ping"]) {
        ev.type = RBEventTypePing;
    } else {
        return nil;
    }
    return ev;
}

- (NSString *)displayCallerLabel {
    if (self.callerName.length > 0) return self.callerName;
    if (self.callerNumber.length > 0) return self.callerNumber;
    return @"Unknown Caller";
}

- (NSString *)transportDisplayName {
    return (self.transport == RBTransportKindBluetooth) ? @"Bluetooth" : @"Wi-Fi";
}

@end

@implementation RBTcpFrameDecoder {
    NSMutableData *_buffer;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _buffer = [NSMutableData dataWithCapacity:512];
    }
    return self;
}

- (void)appendData:(NSData *)data {
    if (data.length > 0) {
        [_buffer appendData:data];
    }
}

- (NSArray<NSData *> *)drainPacketsWithError:(NSError * _Nullable * _Nullable)error {
    NSMutableArray<NSData *> *packets = [NSMutableArray array];
    NSUInteger offset = 0;
    const uint8_t *bytes = (const uint8_t *)_buffer.bytes;
    NSUInteger totalLen = _buffer.length;

    while (totalLen - offset >= 4) {
        uint32_t frameLen = ((uint32_t)bytes[offset] << 24) |
                            ((uint32_t)bytes[offset + 1] << 16) |
                            ((uint32_t)bytes[offset + 2] << 8)  |
                            ((uint32_t)bytes[offset + 3]);
        if (frameLen < 2 || frameLen > kRBMaxPacketLength) {
            [_buffer setLength:0];
            if (error) {
                *error = [NSError errorWithDomain:@"com.ringbar.protocol"
                                             code:1
                                         userInfo:@{NSLocalizedDescriptionKey: @"Invalid TCP frame length"}];
            }
            return packets;
        }
        if (totalLen - offset - 4 < frameLen) {
            break;
        }
        NSData *pkt = [NSData dataWithBytes:bytes + offset + 4 length:frameLen];
        [packets addObject:pkt];
        offset += 4 + frameLen;
    }

    if (offset > 0) {
        if (offset == totalLen) {
            [_buffer setLength:0];
        } else {
            [_buffer replaceBytesInRange:NSMakeRange(0, offset) withBytes:NULL length:0];
        }
    }
    return packets;
}

- (void)reset {
    [_buffer setLength:0];
}

@end

@implementation RBBleReassembler {
    BOOL _active;
    uint8_t _msgSeq;
    uint8_t _totalChunks;
    NSTimeInterval _startedAt;
    NSMutableDictionary<NSNumber *, NSData *> *_chunks;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _chunks = [NSMutableDictionary dictionary];
    }
    return self;
}

- (nullable NSData *)ingestChunk:(NSData *)chunk {
    if (chunk.length < 4) return nil;
    const uint8_t *bytes = (const uint8_t *)chunk.bytes;
    uint8_t seq = bytes[0];
    uint8_t idx = bytes[1];
    uint8_t total = bytes[2];
    if (total == 0 || total > 64 || idx >= total) return nil;

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!_active || _msgSeq != seq || _totalChunks != total || (now - _startedAt) > 10.0) {
        _active = YES;
        _msgSeq = seq;
        _totalChunks = total;
        _startedAt = now;
        [_chunks removeAllObjects];
    }

    NSData *payload = [NSData dataWithBytes:bytes + 4 length:chunk.length - 4];
    _chunks[@(idx)] = payload;

    if (_chunks.count == _totalChunks) {
        NSMutableData *assembled = [NSMutableData data];
        for (uint8_t i = 0; i < _totalChunks; i++) {
            NSData *part = _chunks[@(i)];
            if (!part) return nil;
            [assembled appendData:part];
        }
        [self reset];
        if (assembled.length > kRBMaxPacketLength) return nil;
        return assembled;
    }
    return nil;
}

- (void)reset {
    _active = NO;
    [_chunks removeAllObjects];
}

@end

@implementation RBProtocol

+ (nullable NSData *)encodeTcpFrame:(NSData *)packet {
    if (packet.length < 2 || packet.length > kRBMaxPacketLength) return nil;
    uint32_t len = (uint32_t)packet.length;
    uint8_t hdr[4] = {
        (uint8_t)((len >> 24) & 0xFF),
        (uint8_t)((len >> 16) & 0xFF),
        (uint8_t)((len >> 8)  & 0xFF),
        (uint8_t)(len & 0xFF)
    };
    NSMutableData *frame = [NSMutableData dataWithCapacity:4 + packet.length];
    [frame appendBytes:hdr length:4];
    [frame appendData:packet];
    return frame;
}

+ (NSArray<NSData *> *)chunkPacketForBle:(NSData *)packet msgSeq:(uint8_t)msgSeq mtu:(NSUInteger)mtu {
    NSUInteger maxPayload = (mtu > 7) ? (mtu - 7) : 16;
    if (maxPayload < 16) maxPayload = 16;

    NSUInteger totalLen = packet.length;
    NSUInteger totalChunks = (totalLen == 0) ? 1 : ((totalLen + maxPayload - 1) / maxPayload);
    if (totalChunks > 64) return @[];

    NSMutableArray<NSData *> *chunks = [NSMutableArray arrayWithCapacity:totalChunks];
    const uint8_t *bytes = (const uint8_t *)packet.bytes;

    for (NSUInteger idx = 0; idx < totalChunks; idx++) {
        NSUInteger offset = idx * maxPayload;
        NSUInteger sliceLen = MIN(maxPayload, totalLen - offset);
        NSMutableData *chunk = [NSMutableData dataWithCapacity:4 + sliceLen];
        uint8_t hdr[4] = { msgSeq, (uint8_t)idx, (uint8_t)totalChunks, 0x00 };
        [chunk appendBytes:hdr length:4];
        if (sliceLen > 0) {
            [chunk appendBytes:bytes + offset length:sliceLen];
        }
        [chunks addObject:chunk];
    }
    return chunks;
}

+ (nullable NSData *)encodeJSONObject:(NSDictionary *)json {
    return [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
}

+ (nullable NSDictionary *)decodeJSONData:(NSData *)data {
    if (data.length == 0) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [obj isKindOfClass:[NSDictionary class]] ? (NSDictionary *)obj : nil;
}

+ (nullable NSData *)encodePlaintextPacket:(RBMsgType)msgType jsonObject:(NSDictionary *)json {
    NSData *jsonData = [self encodeJSONObject:json];
    if (!jsonData) return nil;
    NSMutableData *pkt = [NSMutableData dataWithCapacity:2 + jsonData.length];
    uint8_t hdr[2] = { kRBProtocolVersion, (uint8_t)msgType };
    [pkt appendBytes:hdr length:2];
    [pkt appendData:jsonData];
    return pkt;
}

+ (nullable NSDictionary *)decodePlaintextPacket:(NSData *)packet msgTypeOut:(RBMsgType * _Nullable)msgTypeOut {
    if (packet.length < 3) return nil;
    const uint8_t *bytes = (const uint8_t *)packet.bytes;
    if (bytes[0] != kRBProtocolVersion) return nil;
    if (msgTypeOut) *msgTypeOut = (RBMsgType)bytes[1];
    NSData *body = [NSData dataWithBytes:bytes + 2 length:packet.length - 2];
    return [self decodeJSONData:body];
}

+ (int64_t)currentTimeMillis {
    return (int64_t)([[NSDate date] timeIntervalSince1970] * 1000.0);
}

@end
