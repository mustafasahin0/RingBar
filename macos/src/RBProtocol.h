#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern const uint8_t kRBProtocolVersion;
extern const NSUInteger kRBMaxPacketLength;
extern NSString * const kRBBonjourServiceType;
extern NSString * const kRBBleServiceUUID;
extern NSString * const kRBBleRxCharUUID;
extern NSString * const kRBBleTxCharUUID;

typedef NS_ENUM(uint8_t, RBMsgType) {
    RBMsgTypePairHello      = 0x01,
    RBMsgTypePairChallenge  = 0x02,
    RBMsgTypePairResult     = 0x03,
    RBMsgTypeEncryptedEvent = 0x10,
    RBMsgTypeEncryptedAck   = 0x11
};

typedef NS_ENUM(NSInteger, RBTransportKind) {
    RBTransportKindWiFi      = 0,
    RBTransportKindBluetooth = 1
};

typedef NS_ENUM(NSInteger, RBEventType) {
    RBEventTypeUnknown      = 0,
    RBEventTypeCall         = 1,
    RBEventTypeNotification = 2,
    RBEventTypePing         = 3
};

typedef NS_ENUM(NSInteger, RBCallState) {
    RBCallStateUnknown  = 0,
    RBCallStateRinging  = 1,
    RBCallStateAnswered = 2,
    RBCallStateMissed   = 3,
    RBCallStateEnded    = 4
};

typedef NS_ENUM(NSInteger, RBNotifAction) {
    RBNotifActionPosted  = 0,
    RBNotifActionRemoved = 1
};

@interface RBEvent : NSObject
@property (nonatomic, copy) NSString *eventId;
@property (nonatomic) RBEventType type;
@property (nonatomic) int64_t timestampMs;
@property (nonatomic) RBTransportKind transport;

// Call fields
@property (nonatomic) RBCallState callState;
@property (nonatomic, copy) NSString *callerNumber;
@property (nonatomic, copy) NSString *callerName;

// Notification fields
@property (nonatomic) RBNotifAction notifAction;
@property (nonatomic, copy) NSString *notifKey;
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *packageName;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, readonly, nullable, copy) NSString *verificationCode;

+ (nullable instancetype)eventFromJSONData:(NSData *)data transport:(RBTransportKind)transport;
- (NSString *)displayCallerLabel;
- (NSString *)transportDisplayName;
@end

@interface RBTcpFrameDecoder : NSObject
- (void)appendData:(NSData *)data;
- (NSArray<NSData *> *)drainPacketsWithError:(NSError * _Nullable * _Nullable)error;
- (void)reset;
@end

@interface RBBleReassembler : NSObject
- (nullable NSData *)ingestChunk:(NSData *)chunk;
- (void)reset;
@end

@interface RBProtocol : NSObject
+ (nullable NSData *)encodeTcpFrame:(NSData *)packet;
+ (NSArray<NSData *> *)chunkPacketForBle:(NSData *)packet msgSeq:(uint8_t)msgSeq mtu:(NSUInteger)mtu;
+ (nullable NSData *)encodePlaintextPacket:(RBMsgType)msgType jsonObject:(NSDictionary *)json;
+ (nullable NSDictionary *)decodePlaintextPacket:(NSData *)packet msgTypeOut:(RBMsgType * _Nullable)msgTypeOut;
+ (nullable NSData *)encodeJSONObject:(NSDictionary *)json;
+ (nullable NSDictionary *)decodeJSONData:(NSData *)data;
+ (int64_t)currentTimeMillis;
+ (nullable NSString *)extractVerificationCodeFromText:(nullable NSString *)text;
+ (BOOL)isCopyablePhoneNumber:(nullable NSString *)text;
@end

NS_ASSUME_NONNULL_END
