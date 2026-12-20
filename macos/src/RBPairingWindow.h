#import <AppKit/AppKit.h>
#import "RBEventRouter.h"

NS_ASSUME_NONNULL_BEGIN

@interface RBPairingWindow : NSObject

@property (nonatomic, copy, nullable) void (^onApproveBlock)(void);
@property (nonatomic, copy, nullable) void (^onRejectBlock)(void);

- (void)showWaitingWithMacName:(NSString *)macName
                     ipAddress:(nullable NSString *)ipAddress
                          port:(uint16_t)port
                       bleName:(NSString *)bleName;

- (void)showPendingRequest:(RBPendingPairing *)request
                   macName:(NSString *)macName
                 ipAddress:(nullable NSString *)ipAddress
                      port:(uint16_t)port
                   bleName:(NSString *)bleName;

- (void)showPairingFinishedApproved:(BOOL)approved deviceName:(nullable NSString *)deviceName;
- (void)close;

@end

NS_ASSUME_NONNULL_END
