#import "RBAppDelegate.h"
#import "RBStore.h"
#import "RBEventRouter.h"
#import "RBLanServer.h"
#import "RBBleServer.h"
#import "RBCallBanner.h"
#import "RBNotifier.h"
#import "RBPairingWindow.h"
#import "RBStatusBar.h"
#import "RBUpdater.h"
#include <malloc/malloc.h>

@interface RBAppDelegate () <RBEventRouterDelegate>
@end

@implementation RBAppDelegate {
    RBStore *_store;
    RBEventRouter *_router;
    RBLanServer *_lanServer;
    RBBleServer *_bleServer;
    RBCallBanner *_callBanner;
    RBNotifier *_notifier;
    RBPairingWindow *_pairingWindow;
    RBStatusBar *_statusBar;
    RBUpdater *_updater;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;

    _store = [[RBStore alloc] initWithFilePath:[RBStore defaultStateFilePath]];
    _router = [[RBEventRouter alloc] initWithStore:_store];
    _router.delegate = self;

    _notifier = [[RBNotifier alloc] init];
    [_notifier requestAuthorizationIfAvailable];

    _callBanner = [[RBCallBanner alloc] init];
    __weak typeof(self) weakSelf = self;
    _callBanner.onUserDismissBlock = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s->_router clearActiveCallLocally];
        [s->_statusBar refreshIcon];
    };

    _pairingWindow = [[RBPairingWindow alloc] init];
    _pairingWindow.onApproveBlock = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s->_router approvePendingPairing];
    };
    _pairingWindow.onRejectBlock = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s->_router rejectPendingPairing];
    };

    _lanServer = [[RBLanServer alloc] initWithRouter:_router];
    [_lanServer startWithPreferredPort:_store.preferredLanPort advertiseBonjour:YES];

    _bleServer = [[RBBleServer alloc] initWithRouter:_router];
    _bleServer.onStateChangeBlock = ^(BOOL ready, NSString *statusText) {
        (void)ready;
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s->_statusBar updateBleStatusText:statusText];
    };
    [_bleServer start];

    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self
                                                           selector:@selector(handleSystemDidWake:)
                                                               name:NSWorkspaceDidWakeNotification
                                                             object:nil];

    _updater = [[RBUpdater alloc] initWithCurrentVersion:nil];

    _statusBar = [[RBStatusBar alloc] initWithRouter:_router
                                           lanServer:_lanServer
                                           bleServer:_bleServer
                                            notifier:_notifier
                                             updater:_updater];
    _statusBar.onPairAction = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s->_pairingWindow showWaitingWithMacName:s->_store.macName
                                        ipAddress:[RBLanServer localIPv4Address]
                                             port:s->_lanServer.listeningPort
                                          bleName:s->_store.bleLocalName];
    };
    _statusBar.onUnpairAction = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s->_store.isPaired) return;
        NSString *devName = s->_store.pairedDeviceName ?: @"this phone";
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = [NSString stringWithFormat:@"Unpair %@?", devName];
        alert.informativeText = @"You will need to pair again to receive incoming calls and notifications on this Mac.";
        [alert addButtonWithTitle:@"Unpair"];
        [alert addButtonWithTitle:@"Cancel"];
        [NSApp activateIgnoringOtherApps:YES];
        if ([alert runModal] == NSAlertFirstButtonReturn) {
            [s->_store clearPairing];
            [s->_statusBar refreshIcon];
        }
        malloc_zone_pressure_relief(NULL, 0);
    };
    _statusBar.onDismissActiveCallAction = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s->_callBanner dismiss];
        [s->_router clearActiveCallLocally];
        [s->_statusBar refreshIcon];
    };
    _statusBar.onTestCallAction = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        RBEvent *demo = [[RBEvent alloc] init];
        demo.eventId = @"demo-call";
        demo.type = RBEventTypeCall;
        demo.callState = RBCallStateRinging;
        demo.callerName = @"Alice Smith";
        demo.callerNumber = @"+1 (555) 019-2834";
        demo.transport = RBTransportKindWiFi;
        demo.timestampMs = [RBProtocol currentTimeMillis];
        [s->_callBanner showRingingEvent:demo
                               playSound:s->_store.ringSoundEnabled
                               soundName:s->_store.ringSoundName
                            hidePreviews:s->_store.hidePreviewsEnabled];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (s->_router.activeCall == nil) {
                [s->_callBanner dismiss];
            }
        });
    };
    _statusBar.onTestNotifAction = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        RBEvent *demo = [[RBEvent alloc] init];
        demo.eventId = [NSString stringWithFormat:@"demo-notif-%lld", [RBProtocol currentTimeMillis]];
        demo.notifKey = @"demo-notif";
        demo.type = RBEventTypeNotification;
        demo.notifAction = RBNotifActionPosted;
        demo.appName = @"Messages";
        demo.packageName = @"com.ringbar.demo";
        demo.title = @"Alice Smith";
        demo.text = @"Hey! RingBar macOS notifications are working.";
        demo.timestampMs = [RBProtocol currentTimeMillis];
        [s->_notifier postNotificationEvent:demo
                                  playSound:s->_store.notifSoundEnabled
                               hidePreviews:s->_store.hidePreviewsEnabled];
    };
    _statusBar.onOpenNotifSettingsAction = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s->_notifier openNotificationSettings];
    };
    _statusBar.onCheckUpdatesAction = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (s->_updater.state == RBUpdateStateAvailable) {
            [s->_updater openReleasesPage];
            return;
        }
        [s->_updater checkForUpdatesInteractive:YES completion:^(RBUpdateState state, NSString *latestVersion) {
            NSAlert *alert = [[NSAlert alloc] init];
            if (state == RBUpdateStateAvailable) {
                alert.messageText = [NSString stringWithFormat:@"RingBar %@ is available", latestVersion];
                alert.informativeText = [NSString stringWithFormat:@"You are currently running RingBar %@. Open GitHub Releases to download the latest macOS DMG and Android APK.", s->_updater.currentVersion];
                [alert addButtonWithTitle:@"Open Releases"];
                [alert addButtonWithTitle:@"Later"];
                [NSApp activateIgnoringOtherApps:YES];
                if ([alert runModal] == NSAlertFirstButtonReturn) {
                    [s->_updater openReleasesPage];
                }
            } else if (state == RBUpdateStateUpToDate) {
                alert.messageText = @"You're up to date";
                alert.informativeText = [NSString stringWithFormat:@"RingBar %@ is the latest version.", s->_updater.currentVersion];
                [alert addButtonWithTitle:@"OK"];
                [NSApp activateIgnoringOtherApps:YES];
                [alert runModal];
            } else {
                alert.messageText = @"Could not check for updates";
                alert.informativeText = @"Unable to reach GitHub Releases (offline or no release published yet).";
                [alert addButtonWithTitle:@"Open GitHub Releases"];
                [alert addButtonWithTitle:@"OK"];
                [NSApp activateIgnoringOtherApps:YES];
                if ([alert runModal] == NSAlertFirstButtonReturn) {
                    [s->_updater openReleasesPage];
                }
            }
            malloc_zone_pressure_relief(NULL, 0);
        }];
    };
    _statusBar.onQuitAction = ^{
        [NSApp terminate:nil];
    };

    // Trim fragmented AppKit startup heap pages after launch settles (matching BasicTimer)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        malloc_zone_pressure_relief(NULL, 0);
    });

    // Silent one-shot out-of-process update check 3s after launch (zero CFNetwork in RAM)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s->_updater checkForUpdatesInteractive:NO completion:nil];
    });
}

- (void)handleSystemDidWake:(NSNotification *)notification {
    (void)notification;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s->_lanServer ensureListeningAfterWake];
        [s->_bleServer ensureAdvertisingAfterWake];
        [s->_statusBar syncPauseExpiryTimer];
        [s->_statusBar refreshIcon];
    });
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
    [_callBanner dismiss];
    [_lanServer stop];
    [_bleServer stop];
}

#pragma mark - RBEventRouterDelegate

- (void)eventRouter:(RBEventRouter *)router didReceivePairingRequest:(RBPendingPairing *)request {
    (void)router;
    [_pairingWindow showPendingRequest:request
                               macName:_store.macName
                             ipAddress:[RBLanServer localIPv4Address]
                                  port:_lanServer.listeningPort
                               bleName:_store.bleLocalName];
}

- (void)eventRouter:(RBEventRouter *)router didFinishPairingApproved:(BOOL)approved deviceName:(nullable NSString *)deviceName {
    (void)router;
    [_pairingWindow showPairingFinishedApproved:approved deviceName:deviceName];
    [_statusBar refreshIcon];
}

- (void)eventRouter:(RBEventRouter *)router didReceiveCallEvent:(RBEvent *)event {
    (void)router;
    int64_t nowMs = [RBProtocol currentTimeMillis];
    [_store clearExpiredPauseAtMs:nowMs];
    [_statusBar refreshIcon];
    if ([_store isAlertsPausedAtMs:nowMs]) {
        if (event.callState != RBCallStateRinging) {
            [_callBanner dismiss];
        }
        return;
    }

    if (event.callState == RBCallStateRinging) {
        [_callBanner showRingingEvent:event
                            playSound:_store.ringSoundEnabled
                            soundName:_store.ringSoundName
                         hidePreviews:_store.hidePreviewsEnabled];
    } else {
        [_callBanner dismiss];
        if (event.callState == RBCallStateMissed) {
            [_notifier postMissedCallEvent:event
                                 playSound:_store.notifSoundEnabled
                              hidePreviews:_store.hidePreviewsEnabled];
        }
    }
}

- (void)eventRouter:(RBEventRouter *)router didReceiveNotificationEvent:(RBEvent *)event {
    (void)router;
    if (event.notifAction == RBNotifActionRemoved) {
        [_notifier removeNotificationWithKey:(event.notifKey.length > 0 ? event.notifKey : event.eventId)];
        return;
    }
    int64_t nowMs = [RBProtocol currentTimeMillis];
    if ([_store clearExpiredPauseAtMs:nowMs]) {
        [_statusBar refreshIcon];
    }
    if ([_store isAlertsPausedAtMs:nowMs]) return;
    if (_store.autoCopyOtpEnabled && !_store.hidePreviewsEnabled && event.verificationCode.length > 0) {
        [RBNotifier copySensitiveStringToPasteboard:event.verificationCode autoClearAfterSeconds:120.0];
    }
    [_notifier postNotificationEvent:event
                           playSound:_store.notifSoundEnabled
                        hidePreviews:_store.hidePreviewsEnabled];
}

- (void)eventRouter:(RBEventRouter *)router didReceivePing:(RBEvent *)event {
    (void)router; (void)event;
    [_statusBar refreshIcon];
}

@end
