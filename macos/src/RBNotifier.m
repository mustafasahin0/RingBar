#import "RBNotifier.h"
#import <AppKit/AppKit.h>
#import <UserNotifications/UserNotifications.h>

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
            [UNUserNotificationCenter currentNotificationCenter].delegate = self;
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

- (void)postNotificationEvent:(RBEvent *)event {
    if (!_supported) return;

    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = event.appName.length > 0 ? event.appName : @"Android";
    if (event.title.length > 0) {
        content.subtitle = event.title;
    }
    content.body = event.text.length > 0 ? event.text : @"";
    if (event.packageName.length > 0) {
        content.threadIdentifier = event.packageName;
    }
    content.sound = [UNNotificationSound defaultSound];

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

- (void)postMissedCallEvent:(RBEvent *)event {
    if (!_supported) return;

    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = @"Missed Call";
    content.subtitle = [event displayCallerLabel];
    if (event.callerName.length > 0 && event.callerNumber.length > 0) {
        content.body = event.callerNumber;
    }
    content.threadIdentifier = @"com.ringbar.calls";
    content.sound = [UNNotificationSound defaultSound];

    NSString *identifier = [NSString stringWithFormat:@"ringbar-missed-%@", event.eventId];
    UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:identifier
                                                                      content:content
                                                                      trigger:nil];
    [[UNUserNotificationCenter currentNotificationCenter] addNotificationRequest:req withCompletionHandler:nil];
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    (void)center; (void)notification;
    completionHandler(UNNotificationPresentationOptionBanner |
                      UNNotificationPresentationOptionSound |
                      UNNotificationPresentationOptionList);
}

@end
