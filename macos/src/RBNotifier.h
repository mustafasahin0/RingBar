#import <Foundation/Foundation.h>
#import "RBProtocol.h"

NS_ASSUME_NONNULL_BEGIN

@interface RBNotifier : NSObject

@property (nonatomic, readonly) BOOL notificationsEnabled;
@property (nonatomic, readonly, copy) NSString *permissionSummary;

- (void)requestAuthorizationIfAvailable;
- (void)refreshAuthorizationStatus:(void (^ _Nullable)(BOOL enabled, NSString *summary))completion;
- (void)openNotificationSettings;
- (void)postNotificationEvent:(RBEvent *)event;
- (void)removeNotificationWithKey:(NSString *)notifKey;
- (void)postMissedCallEvent:(RBEvent *)event;

@end

NS_ASSUME_NONNULL_END
