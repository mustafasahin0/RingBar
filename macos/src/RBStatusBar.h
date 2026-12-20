#import <AppKit/AppKit.h>
#import "RBEventRouter.h"
#import "RBLanServer.h"
#import "RBBleServer.h"
#import "RBNotifier.h"
#import "RBUpdater.h"

NS_ASSUME_NONNULL_BEGIN

@interface RBStatusBar : NSObject

@property (nonatomic, copy, nullable) void (^onPairAction)(void);
@property (nonatomic, copy, nullable) void (^onUnpairAction)(void);
@property (nonatomic, copy, nullable) void (^onTestCallAction)(void);
@property (nonatomic, copy, nullable) void (^onTestNotifAction)(void);
@property (nonatomic, copy, nullable) void (^onOpenNotifSettingsAction)(void);
@property (nonatomic, copy, nullable) void (^onDismissActiveCallAction)(void);
@property (nonatomic, copy, nullable) void (^onCheckUpdatesAction)(void);
@property (nonatomic, copy, nullable) void (^onQuitAction)(void);

- (instancetype)initWithRouter:(RBEventRouter *)router
                     lanServer:(RBLanServer *)lanServer
                     bleServer:(RBBleServer *)bleServer
                      notifier:(RBNotifier *)notifier
                       updater:(RBUpdater *)updater;

- (void)updateBleStatusText:(NSString *)statusText;
- (void)syncPauseExpiryTimer;
- (void)refreshIcon;

@end

NS_ASSUME_NONNULL_END
