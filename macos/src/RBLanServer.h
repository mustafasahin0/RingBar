#import <Foundation/Foundation.h>
#import "RBEventRouter.h"

NS_ASSUME_NONNULL_BEGIN

@interface RBLanServer : NSObject

@property (nonatomic, readonly) uint16_t listeningPort;
@property (nonatomic, readonly) BOOL isListening;
@property (nonatomic, copy, nullable) void (^onReadyBlock)(uint16_t port);

- (instancetype)initWithRouter:(RBEventRouter *)router;
- (BOOL)startWithPort:(uint16_t)port advertiseBonjour:(BOOL)advertiseBonjour;
- (BOOL)startWithPreferredPort:(uint16_t)preferredPort advertiseBonjour:(BOOL)advertiseBonjour;
- (void)ensureListeningAfterWake;
- (void)stop;

+ (nullable NSString *)localIPv4Address;

@end

NS_ASSUME_NONNULL_END
