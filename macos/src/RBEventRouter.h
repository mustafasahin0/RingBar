#import <Foundation/Foundation.h>
#import "RBProtocol.h"
#import "RBStore.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^RBReplyBlock)(NSData *replyPacket);

@interface RBPendingPairing : NSObject
@property (nonatomic, readonly, copy) NSString *androidDeviceId;
@property (nonatomic, readonly, copy) NSString *androidDeviceName;
@property (nonatomic, readonly, copy) NSString *sasCode;
@property (nonatomic, readonly, copy) NSString *formattedSasCode;
@property (nonatomic, readonly) RBTransportKind transport;
@end

@class RBEventRouter;

@protocol RBEventRouterDelegate <NSObject>
- (void)eventRouter:(RBEventRouter *)router didReceivePairingRequest:(RBPendingPairing *)request;
- (void)eventRouter:(RBEventRouter *)router didFinishPairingApproved:(BOOL)approved deviceName:(nullable NSString *)deviceName;
- (void)eventRouter:(RBEventRouter *)router didReceiveCallEvent:(RBEvent *)event;
- (void)eventRouter:(RBEventRouter *)router didReceiveNotificationEvent:(RBEvent *)event;
- (void)eventRouter:(RBEventRouter *)router didReceivePing:(RBEvent *)event;
@end

@interface RBEventRouter : NSObject

@property (nonatomic, readonly) RBStore *store;
@property (nonatomic, weak, nullable) id<RBEventRouterDelegate> delegate;
@property (nonatomic) BOOL enforceTimestampWindow; // default YES; can be disabled for deterministic tests

@property (nonatomic, readonly, nullable) RBEvent *activeCall;
@property (nonatomic, readonly, nullable) NSDate *lastSeenDate;
@property (nonatomic, readonly) RBTransportKind lastTransport;
@property (nonatomic, readonly) NSArray<RBEvent *> *recentHistory;

- (instancetype)initWithStore:(RBStore *)store;

- (void)handleIncomingPacket:(NSData *)packet
                   transport:(RBTransportKind)transport
                  replyBlock:(RBReplyBlock)replyBlock;

- (BOOL)approvePendingPairing;
- (void)rejectPendingPairing;
- (void)clearActiveCallLocally;
- (void)clearHistory;

@end

NS_ASSUME_NONNULL_END
