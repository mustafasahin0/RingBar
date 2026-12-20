#import <Foundation/Foundation.h>
#import "RBEventRouter.h"

NS_ASSUME_NONNULL_BEGIN

@interface RBBleServer : NSObject

@property (nonatomic, readonly) BOOL isAdvertising;
@property (nonatomic, copy, nullable) void (^onStateChangeBlock)(BOOL ready, NSString *statusText);

- (instancetype)initWithRouter:(RBEventRouter *)router;
- (void)start;
- (void)ensureAdvertisingAfterWake;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
