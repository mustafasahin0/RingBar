#import "RBNotifier.h"
#import <AppKit/AppKit.h>
#import <UserNotifications/UserNotifications.h>

static NSString *const kRBCategoryCode = @"RINGBAR_CODE_CATEGORY";
static NSString *const kRBCategoryCall = @"RINGBAR_CALL_CATEGORY";
static NSString *const kRBActionCopyCode = @"RINGBAR_COPY_CODE";
static NSString *const kRBActionCopyNumber = @"RINGBAR_COPY_NUMBER";

@interface RBNotifier () <UNUserNotificationCenterDelegate>
@property (nonatomic, readwrite) BOOL notificationsEnabled;
@property (nonatomic, readwrite, copy) NSString *permissionSummary;
@end

@implementation RBNotifier {
    BOOL _supported;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURL *bundleURL = [[NSBundle mainBundle] bundleURL];
        NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
        _supported = ([bundleURL.pathExtension isEqualToString:@"app"] && bundleId.length > 0);
        _notificationsEnabled = _supported;
        _permissionSummary = _supported ? @"Notifications Ready" : @"Unavailable outside .app";
        if (_supported) {
            UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
            center.delegate = self;
            UNNotificationAction *copyCode = [UNNotificationAction actionWithIdentifier:kRBActionCopyCode
                                                                                  title:@"Copy Code"
                                                                                options:UNNotificationActionOptionNone];
            UNNotificationCategory *codeCat = [UNNotificationCategory categoryWithIdentifier:kRBCategoryCode
                                                                                     actions:@[copyCode]
                                                                           intentIdentifiers:@[]
                                                                                     options:UNNotificationCategoryOptionNone];
            UNNotificationAction *copyNum = [UNNotificationAction actionWithIdentifier:kRBActionCopyNumber
                                                                                 title:@"Copy Number"
                                                                               options:UNNotificationActionOptionNone];
            UNNotificationCategory *callCat = [UNNotificationCategory categoryWithIdentifier:kRBCategoryCall
                                                                                     actions:@[copyNum]
                                                                           intentIdentifiers:@[]
                                                                                     options:UNNotificationCategoryOptionNone];
            [center setNotificationCategories:[NSSet setWithObjects:codeCat, callCat, nil]];
        }
    }
    return self;
}

- (void)requestAuthorizationIfAvailable {
    if (!_supported) return;
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
                          completionHandler:^(BOOL granted, NSError * _Nullable error) {
        (void)granted; (void)error;
        [self refreshAuthorizationStatus:nil];
    }];
}

- (void)refreshAuthorizationStatus:(void (^ _Nullable)(BOOL enabled, NSString *summary))completion {
    if (!_supported) {
        if (completion) completion(NO, self.permissionSummary);
        return;
    }
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings * _Nonnull settings) {
        BOOL enabled = NO;
        NSString *summary = @"Enable Notifications in System Settings…";
        if (settings.authorizationStatus == UNAuthorizationStatusAuthorized ||
            settings.authorizationStatus == UNAuthorizationStatusProvisional) {
            if (settings.alertStyle == UNAlertStyleNone) {
                enabled = NO;
                summary = @"Set Alert Style to Banners in System Settings…";
            } else {
                enabled = YES;
                summary = @"Notifications Enabled";
            }
        } else if (settings.authorizationStatus == UNAuthorizationStatusNotDetermined) {
            enabled = NO;
            summary = @"Allow Notifications in System Settings…";
        } else {
            enabled = NO;
            summary = @"Notifications Blocked — Open System Settings…";
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.notificationsEnabled = enabled;
            self.permissionSummary = summary;
            if (completion) completion(enabled, summary);
        });
    }];
}

- (void)openNotificationSettings {
    [self requestAuthorizationIfAvailable];
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.Notifications-Settings.extension"];
    if (url) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

- (void)postNotificationEvent:(RBEvent *)event playSound:(BOOL)playSound hidePreviews:(BOOL)hidePreviews {
    if (!_supported) return;

    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = event.appName.length > 0 ? event.appName : @"Android";
    if (hidePreviews) {
        content.body = @"New notification (preview hidden)";
    } else {
        if (event.title.length > 0) {
            content.subtitle = event.title;
        }
        content.body = event.text.length > 0 ? event.text : @"";
        NSString *code = event.verificationCode;
        if (code.length > 0) {
            content.categoryIdentifier = kRBCategoryCode;
            content.userInfo = @{ @"copyValue": code, @"sensitive": @YES };
        }
    }
    if (event.packageName.length > 0) {
        content.threadIdentifier = event.packageName;
    }
    if (playSound) {
        content.sound = [UNNotificationSound defaultSound];
    }

    NSString *key = event.notifKey.length > 0 ? event.notifKey : event.eventId;
    NSString *identifier = [NSString stringWithFormat:@"ringbar-notif-%@", key];
    UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:identifier
                                                                      content:content
                                                                      trigger:nil];
    [[UNUserNotificationCenter currentNotificationCenter] addNotificationRequest:req
                                                           withCompletionHandler:^(NSError * _Nullable error) {
        if (error) {
            NSLog(@"RingBar notification error: %@", error.localizedDescription);
        }
        [self refreshAuthorizationStatus:nil];
    }];
}

- (void)removeNotificationWithKey:(NSString *)notifKey {
    if (!_supported || notifKey.length == 0) return;
    NSString *identifier = [NSString stringWithFormat:@"ringbar-notif-%@", notifKey];
    [[UNUserNotificationCenter currentNotificationCenter] removeDeliveredNotificationsWithIdentifiers:@[identifier]];
}

- (void)postMissedCallEvent:(RBEvent *)event playSound:(BOOL)playSound hidePreviews:(BOOL)hidePreviews {
    if (!_supported) return;

    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = @"Missed Call";
    if (hidePreviews) {
        content.body = @"Incoming call missed (preview hidden)";
    } else {
        content.subtitle = [event displayCallerLabel];
        if (event.callerName.length > 0 && event.callerNumber.length > 0) {
            content.body = event.callerNumber;
        }
        if ([RBProtocol isCopyablePhoneNumber:event.callerNumber]) {
            content.categoryIdentifier = kRBCategoryCall;
            content.userInfo = @{ @"copyValue": event.callerNumber, @"sensitive": @NO };
        }
    }
    content.threadIdentifier = @"com.ringbar.calls";
    if (playSound) {
        content.sound = [UNNotificationSound defaultSound];
    }

    NSString *identifier = [NSString stringWithFormat:@"ringbar-missed-%@", event.eventId];
    UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:identifier
                                                                      content:content
                                                                      trigger:nil];
    [[UNUserNotificationCenter currentNotificationCenter] addNotificationRequest:req withCompletionHandler:nil];
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    (void)center;
    UNNotificationPresentationOptions opts = (UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList);
    if (notification.request.content.sound != nil) {
        opts |= UNNotificationPresentationOptionSound;
    }
    completionHandler(opts);
}

+ (void)copySensitiveStringToPasteboard:(NSString *)value autoClearAfterSeconds:(NSTimeInterval)seconds {
    if (value.length == 0) return;
    void (^writeBlock)(void) = ^{
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        [pb clearContents];
        [pb setString:value forType:NSPasteboardTypeString];
        [pb setData:[NSData data] forType:@"org.nspasteboard.TransientType"];
        [pb setData:[NSData data] forType:@"org.nspasteboard.ConcealedType"];
        if (seconds > 0.0) {
            NSInteger writtenChangeCount = pb.changeCount;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                NSPasteboard *curPb = [NSPasteboard generalPasteboard];
                if (curPb.changeCount == writtenChangeCount) {
                    [curPb clearContents];
                }
            });
        }
    };
    if ([NSThread isMainThread]) {
        writeBlock();
    } else {
        dispatch_async(dispatch_get_main_queue(), writeBlock);
    }
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler {
    (void)center;
    NSString *actionId = response.actionIdentifier;
    if ([actionId isEqualToString:kRBActionCopyCode]
        || [actionId isEqualToString:kRBActionCopyNumber]
        || [actionId isEqualToString:UNNotificationDefaultActionIdentifier]) {
        NSDictionary *info = response.notification.request.content.userInfo;
        id val = info[@"copyValue"];
        if ([val isKindOfClass:[NSString class]] && [(NSString *)val length] > 0) {
            BOOL sensitive = [info[@"sensitive"] isKindOfClass:[NSNumber class]] && [info[@"sensitive"] boolValue];
            if (sensitive) {
                [RBNotifier copySensitiveStringToPasteboard:(NSString *)val autoClearAfterSeconds:120.0];
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSPasteboard *pb = [NSPasteboard generalPasteboard];
                    [pb clearContents];
                    [pb setString:(NSString *)val forType:NSPasteboardTypeString];
                });
            }
        }
    }
    completionHandler();
}

@end
