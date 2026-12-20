#import "RBStatusBar.h"
#import "RBCallBanner.h"
#import <ServiceManagement/ServiceManagement.h>
#include <malloc/malloc.h>

@interface RBStatusBar () <NSMenuDelegate>
@end

@implementation RBStatusBar {
    RBEventRouter *_router;
    RBLanServer *_lanServer;
    RBBleServer *_bleServer;
    RBNotifier *_notifier;
    RBUpdater *_updater;
    NSStatusItem *_statusItem;
    NSMenu *_menu;
    NSString *_bleStatusText;
    NSTimer *_pauseExpiryTimer;
    BOOL _hasCachedIconState;
    BOOL _cachedIconRinging;
    BOOL _cachedIconPaused;
}

- (void)dealloc {
    [_pauseExpiryTimer invalidate];
    _pauseExpiryTimer = nil;
}

- (instancetype)initWithRouter:(RBEventRouter *)router
                     lanServer:(RBLanServer *)lanServer
                     bleServer:(RBBleServer *)bleServer
                      notifier:(RBNotifier *)notifier
                       updater:(RBUpdater *)updater {
    self = [super init];
    if (self) {
        _router = router;
        _lanServer = lanServer;
        _bleServer = bleServer;
        _notifier = notifier;
        _updater = updater;
        _bleStatusText = @"Bluetooth Starting…";

        _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
        _menu = [[NSMenu alloc] initWithTitle:@"RingBar"];
        _menu.delegate = self;
        NSStatusBarButton *btn = _statusItem.button;
        if (btn) {
            btn.target = self;
            btn.action = @selector(handleStatusItemClick:);
            [btn sendActionOn:(NSEventMaskLeftMouseDown | NSEventMaskRightMouseUp)];
        }
        [self syncPauseExpiryTimer];
        [self refreshIcon];
    }
    return self;
}

- (void)syncPauseExpiryTimer {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self syncPauseExpiryTimer]; });
        return;
    }
    [_pauseExpiryTimer invalidate];
    _pauseExpiryTimer = nil;

    int64_t nowMs = [RBProtocol currentTimeMillis];
    [_router.store clearExpiredPauseAtMs:nowMs];
    int64_t remSec = [_router.store remainingPauseSecondsAtMs:nowMs];
    if (remSec <= 0) return;

    __weak typeof(self) weakSelf = self;
    NSTimer *t = [NSTimer scheduledTimerWithTimeInterval:(NSTimeInterval)remSec + 1.0
                                                 repeats:NO
                                                   block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s->_pauseExpiryTimer = nil;
        [s->_router.store clearExpiredPauseAtMs:[RBProtocol currentTimeMillis]];
        [s refreshIcon];
    }];
    t.tolerance = MIN(30.0, (NSTimeInterval)remSec * 0.25);
    _pauseExpiryTimer = t;
}

- (void)updateBleStatusText:(NSString *)statusText {
    _bleStatusText = [statusText copy] ?: @"Bluetooth";
}

- (NSImage *)ringBarLogoImageForRinging:(BOOL)ringing paused:(BOOL)paused {
    NSImage *img = [NSImage imageWithSize:NSMakeSize(18.0, 18.0)
                                  flipped:NO
                           drawingHandler:^BOOL(NSRect dstRect) {
        (void)dstRect;
        NSColor *ink = ringing ? [NSColor systemGreenColor] : [NSColor blackColor];
        [ink setFill];
        [ink setStroke];

        NSPoint origin = NSMakePoint(5.2, 5.2);
        CGFloat dotR = 2.45;
        NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:
            NSMakeRect(origin.x - dotR, origin.y - dotR, dotR * 2.0, dotR * 2.0)];
        [dot fill];

        NSBezierPath *arc1 = [NSBezierPath bezierPath];
        [arc1 appendBezierPathWithArcWithCenter:origin radius:5.9 startAngle:0.0 endAngle:90.0];
        arc1.lineWidth = 1.9;
        arc1.lineCapStyle = NSLineCapStyleRound;
        [arc1 stroke];

        NSBezierPath *arc2 = [NSBezierPath bezierPath];
        [arc2 appendBezierPathWithArcWithCenter:origin radius:10.1 startAngle:0.0 endAngle:90.0];
        arc2.lineWidth = 1.9;
        arc2.lineCapStyle = NSLineCapStyleRound;
        [arc2 stroke];

        if (paused && !ringing) {
            NSBezierPath *slash = [NSBezierPath bezierPath];
            [slash moveToPoint:NSMakePoint(2.8, 15.2)];
            [slash lineToPoint:NSMakePoint(15.2, 2.8)];
            slash.lineWidth = 1.8;
            slash.lineCapStyle = NSLineCapStyleRound;
            [slash stroke];
        }
        return YES;
    }];
    img.template = !ringing;
    return img;
}

- (void)refreshIcon {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshIcon]; });
        return;
    }

    NSStatusBarButton *btn = _statusItem.button;
    if (!btn) return;

    int64_t nowMs = [RBProtocol currentTimeMillis];
    [_router.store clearExpiredPauseAtMs:nowMs];

    BOOL ringing = (_router.activeCall != nil);
    BOOL paused = [_router.store isAlertsPausedAtMs:nowMs];
    if (_hasCachedIconState && _cachedIconRinging == ringing && _cachedIconPaused == paused) {
        return;
    }
    _hasCachedIconState = YES;
    _cachedIconRinging = ringing;
    _cachedIconPaused = paused;

    NSString *desc = @"RingBar (⌥-Click to pause)";
    if (ringing) {
        desc = @"RingBar — Incoming Call";
    } else if (paused) {
        desc = @"RingBar — Alerts Paused (⌥-Click to resume)";
    }

    NSImage *img = [self ringBarLogoImageForRinging:ringing paused:paused];
    img.accessibilityDescription = desc;
    btn.image = img;
    btn.toolTip = desc;
}

- (void)handleStatusItemClick:(id)sender {
    (void)sender;
    NSEvent *ev = [NSApp currentEvent];
    BOOL isRightClick = (ev.type == NSEventTypeRightMouseUp || ev.type == NSEventTypeRightMouseDown);
    BOOL isOptionClick = ((ev.modifierFlags & NSEventModifierFlagOption) != 0);
    if (isRightClick || isOptionClick) {
        int64_t nowMs = [RBProtocol currentTimeMillis];
        [_router.store clearExpiredPauseAtMs:nowMs];
        if ([_router.store isAlertsPausedAtMs:nowMs]) {
            [_router.store resumeAlerts];
        } else {
            _router.store.dndEnabled = YES;
        }
        [self syncPauseExpiryTimer];
        [self refreshIcon];
        return;
    }

    _statusItem.menu = _menu;
    [_statusItem.button performClick:nil];
}

- (NSString *)relativeTimeStringFromDate:(NSDate *)date {
    NSTimeInterval delta = [[NSDate date] timeIntervalSinceDate:date];
    if (delta < 15.0) return @"just now";
    if (delta < 60.0) return [NSString stringWithFormat:@"%ds ago", (int)delta];
    if (delta < 3600.0) return [NSString stringWithFormat:@"%dm ago", (int)(delta / 60.0)];
    return [NSString stringWithFormat:@"%dh ago", (int)(delta / 3600.0)];
}

- (NSString *)truncate:(NSString *)str maxLen:(NSUInteger)maxLen {
    if (str.length <= maxLen) return str;
    return [[str substringToIndex:maxLen - 1] stringByAppendingString:@"…"];
}

// Lazily rebuild menu items ONLY when clicked — zero idle menu view retention
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];

    RBStore *store = _router.store;
    int64_t nowMs = [RBProtocol currentTimeMillis];
    if ([store clearExpiredPauseAtMs:nowMs]) {
        [self refreshIcon];
    }
    BOOL hidePreviews = store.hidePreviewsEnabled;
    int64_t remPauseSec = [store remainingPauseSecondsAtMs:nowMs];
    NSString *statusTitle = nil;
    if (store.isPaired) {
        NSDate *seen = _router.lastSeenDate;
        if (seen) {
            NSString *via = (_router.lastTransport == RBTransportKindBluetooth) ? @"Bluetooth" : @"Wi-Fi";
            statusTitle = [NSString stringWithFormat:@"● %@ • %@ (%@)",
                           store.pairedDeviceName, via, [self relativeTimeStringFromDate:seen]];
        } else {
            statusTitle = [NSString stringWithFormat:@"○ Paired with %@", store.pairedDeviceName];
        }
    } else {
        statusTitle = @"○ Not Paired";
    }

    NSMenuItem *headerItem = [[NSMenuItem alloc] initWithTitle:statusTitle action:nil keyEquivalent:@""];
    headerItem.enabled = NO;
    [menu addItem:headerItem];

    NSString *lanText = _lanServer.isListening
        ? [NSString stringWithFormat:@"Wi-Fi :%u", (unsigned)_lanServer.listeningPort]
        : @"Wi-Fi Offline";
    NSMenuItem *transportItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%@  •  %@", lanText, _bleStatusText]
                                                           action:nil
                                                    keyEquivalent:@""];
    transportItem.enabled = NO;
    [menu addItem:transportItem];

    [_notifier refreshAuthorizationStatus:nil];
    if (!_notifier.notificationsEnabled) {
        NSMenuItem *warnItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"⚠ %@", _notifier.permissionSummary]
                                                          action:@selector(handleOpenNotifSettings:)
                                                   keyEquivalent:@""];
        warnItem.target = self;
        [menu addItem:warnItem];
    }

    if (_updater.state == RBUpdateStateAvailable && _updater.latestVersion.length > 0) {
        NSString *updBanner = [NSString stringWithFormat:@"⬆ Update Available (%@) — Download…", _updater.latestVersion];
        NSMenuItem *updTop = [[NSMenuItem alloc] initWithTitle:updBanner
                                                        action:@selector(handleCheckUpdates:)
                                                 keyEquivalent:@""];
        updTop.target = self;
        [menu addItem:updTop];
    }

    RBEvent *activeCall = _router.activeCall;
    if (activeCall) {
        [menu addItem:[NSMenuItem separatorItem]];
        NSString *callTitle = [NSString stringWithFormat:@"Incoming: %@ (Dismiss)",
                               [self truncate:[activeCall displayCallerLabel] maxLen:28]];
        NSMenuItem *callItem = [[NSMenuItem alloc] initWithTitle:callTitle
                                                          action:@selector(handleDismissCall:)
                                                   keyEquivalent:@""];
        callItem.target = self;
        [menu addItem:callItem];
    }

    NSArray<RBEvent *> *history = _router.recentHistory;
    if (!hidePreviews && history.count > 0) {
        NSUInteger scanLimit = MIN(history.count, (NSUInteger)5);
        for (NSUInteger i = 0; i < scanLimit; i++) {
            RBEvent *ev = history[i];
            if (ev.type != RBEventTypeNotification || ev.notifAction != RBNotifActionPosted) continue;
            if ((nowMs - ev.timestampMs) > 300000LL) continue;
            NSString *code = ev.verificationCode;
            if (code.length > 0) {
                [menu addItem:[NSMenuItem separatorItem]];
                NSString *app = ev.appName.length > 0 ? ev.appName : @"Android";
                NSString *codeTitle = [NSString stringWithFormat:@"Copy Code: %@ (%@)",
                                       code, [self truncate:app maxLen:18]];
                NSMenuItem *codeItem = [[NSMenuItem alloc] initWithTitle:codeTitle
                                                                  action:@selector(handleCopySensitiveItem:)
                                                           keyEquivalent:@""];
                codeItem.target = self;
                codeItem.representedObject = code;
                [menu addItem:codeItem];
                break;
            }
        }
    }

    [menu addItem:[NSMenuItem separatorItem]];
    if (history.count == 0) {
        NSMenuItem *emptyItem = [[NSMenuItem alloc] initWithTitle:@"No recent alerts" action:nil keyEquivalent:@""];
        emptyItem.enabled = NO;
        [menu addItem:emptyItem];
    } else {
        NSUInteger count = MIN(history.count, (NSUInteger)8);
        for (NSUInteger i = 0; i < count; i++) {
            RBEvent *ev = history[i];
            NSString *line = nil;
            NSString *copyPayload = nil;
            BOOL isSensitiveCopy = NO;
            if (ev.type == RBEventTypeCall) {
                NSString *prefix = (ev.callState == RBCallStateMissed) ? @"Missed Call: " : @"Call: ";
                if (hidePreviews) {
                    line = [prefix stringByAppendingString:@"(hidden)"];
                } else {
                    line = [prefix stringByAppendingString:[ev displayCallerLabel]];
                    copyPayload = [RBProtocol isCopyablePhoneNumber:ev.callerNumber]
                        ? ev.callerNumber
                        : [ev displayCallerLabel];
                }
            } else {
                NSString *app = ev.appName.length > 0 ? ev.appName : @"Android";
                if (hidePreviews) {
                    line = [NSString stringWithFormat:@"%@: Notification (hidden)", app];
                } else {
                    NSString *body = ev.title.length > 0 ? ev.title : ev.text;
                    if (ev.title.length > 0 && ev.text.length > 0) {
                        body = [NSString stringWithFormat:@"%@ — %@", ev.title, ev.text];
                    }
                    line = [NSString stringWithFormat:@"%@: %@", app, body];
                    NSString *code = ev.verificationCode;
                    if (code.length > 0) {
                        copyPayload = code;
                        isSensitiveCopy = YES;
                    } else {
                        copyPayload = body;
                    }
                }
            }
            SEL copySel = isSensitiveCopy ? @selector(handleCopySensitiveItem:) : @selector(handleCopyHistoryItem:);
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:[self truncate:line maxLen:48]
                                                          action:(copyPayload.length > 0 ? copySel : nil)
                                                   keyEquivalent:@""];
            if (copyPayload.length > 0) {
                item.target = self;
                item.representedObject = copyPayload;
            } else {
                item.enabled = NO;
            }
            [menu addItem:item];
        }

        NSMenuItem *clearItem = [[NSMenuItem alloc] initWithTitle:@"Clear History"
                                                           action:@selector(handleClearHistory:)
                                                    keyEquivalent:@""];
        clearItem.target = self;
        [menu addItem:clearItem];
    }

    [menu addItem:[NSMenuItem separatorItem]];

    BOOL isPaused = [store isAlertsPausedAtMs:nowMs];
    if (isPaused) {
        NSString *resumeTitle = @"Resume Alerts";
        if (remPauseSec > 0) {
            int64_t mins = MAX(1LL, (remPauseSec + 59LL) / 60LL);
            resumeTitle = [NSString stringWithFormat:@"Paused (%lldm left) — Resume", mins];
        } else {
            resumeTitle = @"Paused (Do Not Disturb) — Resume";
        }
        NSMenuItem *resumeItem = [[NSMenuItem alloc] initWithTitle:resumeTitle
                                                            action:@selector(handleResumeAlerts:)
                                                     keyEquivalent:@""];
        resumeItem.target = self;
        resumeItem.state = NSControlStateValueOn;
        [menu addItem:resumeItem];
    }

    NSMenuItem *pauseRootItem = [[NSMenuItem alloc] initWithTitle:@"Pause Alerts" action:nil keyEquivalent:@""];
    NSMenu *pauseMenu = [[NSMenu alloc] initWithTitle:@"Pause Alerts"];

    NSMenuItem *dndItem = [[NSMenuItem alloc] initWithTitle:@"Until Resumed (Do Not Disturb)"
                                                     action:@selector(handleToggleDnd:)
                                              keyEquivalent:@""];
    dndItem.target = self;
    dndItem.state = store.dndEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [pauseMenu addItem:dndItem];

    NSMenuItem *pause30m = [[NSMenuItem alloc] initWithTitle:@"For 30 Minutes"
                                                      action:@selector(handlePausePreset:)
                                               keyEquivalent:@""];
    pause30m.target = self;
    pause30m.tag = 1800;
    [pauseMenu addItem:pause30m];

    NSMenuItem *pause1h = [[NSMenuItem alloc] initWithTitle:@"For 1 Hour"
                                                     action:@selector(handlePausePreset:)
                                              keyEquivalent:@""];
    pause1h.target = self;
    pause1h.tag = 3600;
    [pauseMenu addItem:pause1h];

    NSMenuItem *pause4h = [[NSMenuItem alloc] initWithTitle:@"For 4 Hours"
                                                     action:@selector(handlePausePreset:)
                                              keyEquivalent:@""];
    pause4h.target = self;
    pause4h.tag = 14400;
    [pauseMenu addItem:pause4h];

    pauseRootItem.submenu = pauseMenu;
    [menu addItem:pauseRootItem];

    NSMenuItem *privacyItem = [[NSMenuItem alloc] initWithTitle:@"Hide Notification Previews"
                                                         action:@selector(handleToggleHidePreviews:)
                                                  keyEquivalent:@""];
    privacyItem.target = self;
    privacyItem.state = hidePreviews ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:privacyItem];

    NSMenuItem *autoCopyOtpItem = [[NSMenuItem alloc] initWithTitle:@"Auto-Copy Verification Codes"
                                                             action:@selector(handleToggleAutoCopyOtp:)
                                                      keyEquivalent:@""];
    autoCopyOtpItem.target = self;
    autoCopyOtpItem.state = store.autoCopyOtpEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:autoCopyOtpItem];

    NSMenuItem *soundRootItem = [[NSMenuItem alloc] initWithTitle:@"Sound & Alerts" action:nil keyEquivalent:@""];
    NSMenu *soundMenu = [[NSMenu alloc] initWithTitle:@"Sound & Alerts"];

    NSMenuItem *callSoundItem = [[NSMenuItem alloc] initWithTitle:@"Play Sound on Incoming Call"
                                                           action:@selector(handleToggleRingSound:)
                                                    keyEquivalent:@""];
    callSoundItem.target = self;
    callSoundItem.state = store.ringSoundEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [soundMenu addItem:callSoundItem];

    NSMenuItem *ringtoneRootItem = [[NSMenuItem alloc] initWithTitle:@"Call Ringtone" action:nil keyEquivalent:@""];
    NSMenu *ringtoneMenu = [[NSMenu alloc] initWithTitle:@"Call Ringtone"];
    NSString *currentTone = store.ringSoundName;
    for (NSString *toneName in [RBStore availableRingSoundNames]) {
        NSMenuItem *toneItem = [[NSMenuItem alloc] initWithTitle:toneName
                                                          action:@selector(handleSelectRingSound:)
                                                   keyEquivalent:@""];
        toneItem.target = self;
        toneItem.representedObject = toneName;
        toneItem.state = [toneName isEqualToString:currentTone] ? NSControlStateValueOn : NSControlStateValueOff;
        [ringtoneMenu addItem:toneItem];
    }
    ringtoneRootItem.submenu = ringtoneMenu;
    [soundMenu addItem:ringtoneRootItem];

    NSMenuItem *notifSoundItem = [[NSMenuItem alloc] initWithTitle:@"Play Sound on App Notifications"
                                                            action:@selector(handleToggleNotifSound:)
                                                     keyEquivalent:@""];
    notifSoundItem.target = self;
    notifSoundItem.state = store.notifSoundEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [soundMenu addItem:notifSoundItem];

    soundRootItem.submenu = soundMenu;
    [menu addItem:soundRootItem];

    if (@available(macOS 13.0, *)) {
        NSMenuItem *loginItem = [[NSMenuItem alloc] initWithTitle:@"Launch at Login"
                                                           action:@selector(handleToggleLaunchAtLogin:)
                                                    keyEquivalent:@""];
        loginItem.target = self;
        BOOL isAppBundle = [[[NSBundle mainBundle] bundleURL].pathExtension isEqualToString:@"app"];
        if (isAppBundle) {
            loginItem.state = ([SMAppService mainAppService].status == SMAppServiceStatusEnabled)
                ? NSControlStateValueOn : NSControlStateValueOff;
        } else {
            loginItem.enabled = NO;
        }
        [menu addItem:loginItem];
    }

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *pairItem = [[NSMenuItem alloc] initWithTitle:@"Pair Android Phone…"
                                                      action:@selector(handlePair:)
                                               keyEquivalent:@""];
    pairItem.target = self;
    [menu addItem:pairItem];

    if (store.isPaired) {
        NSMenuItem *unpairItem = [[NSMenuItem alloc] initWithTitle:@"Unpair Phone…"
                                                            action:@selector(handleUnpair:)
                                                     keyEquivalent:@""];
        unpairItem.target = self;
        [menu addItem:unpairItem];
    }

    NSMenuItem *testItem = [[NSMenuItem alloc] initWithTitle:@"Test Incoming Call Banner"
                                                      action:@selector(handleTestCall:)
                                               keyEquivalent:@""];
    testItem.target = self;
    [menu addItem:testItem];

    NSMenuItem *testNotifItem = [[NSMenuItem alloc] initWithTitle:@"Test Notification Alert"
                                                           action:@selector(handleTestNotif:)
                                                    keyEquivalent:@""];
    testNotifItem.target = self;
    [menu addItem:testNotifItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSString *verTitle = [NSString stringWithFormat:@"RingBar %@", _updater.currentVersion];
    if (_updater.state == RBUpdateStateUpToDate) {
        verTitle = [NSString stringWithFormat:@"RingBar %@ (Up to Date)", _updater.currentVersion];
    }
    NSMenuItem *verItem = [[NSMenuItem alloc] initWithTitle:verTitle action:nil keyEquivalent:@""];
    verItem.enabled = NO;
    [menu addItem:verItem];

    NSString *checkTitle = @"Check for Updates…";
    if (_updater.state == RBUpdateStateChecking) {
        checkTitle = @"Checking for Updates…";
    } else if (_updater.state == RBUpdateStateAvailable && _updater.latestVersion.length > 0) {
        checkTitle = [NSString stringWithFormat:@"Download Update (%@)…", _updater.latestVersion];
    } else if (_updater.state == RBUpdateStateOffline) {
        checkTitle = @"Check for Updates… (Offline)";
    }
    NSMenuItem *checkItem = [[NSMenuItem alloc] initWithTitle:checkTitle
                                                       action:@selector(handleCheckUpdates:)
                                                keyEquivalent:@""];
    checkItem.target = self;
    checkItem.enabled = (_updater.state != RBUpdateStateChecking);
    [menu addItem:checkItem];

    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"Quit RingBar"
                                                      action:@selector(handleQuit:)
                                               keyEquivalent:@"q"];
    quitItem.target = self;
    [menu addItem:quitItem];
}

- (void)menuDidClose:(NSMenu *)menu {
    (void)menu;
    _statusItem.menu = nil;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s && s->_statusItem.menu == nil) {
            [s->_menu removeAllItems];
        }
        malloc_zone_pressure_relief(NULL, 0);
    });
}

- (void)handleCopyHistoryItem:(NSMenuItem *)sender {
    NSString *text = [sender.representedObject isKindOfClass:[NSString class]] ? sender.representedObject : nil;
    if (text.length > 0) {
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        [pb clearContents];
        [pb setString:text forType:NSPasteboardTypeString];
    }
}

- (void)handleCopySensitiveItem:(NSMenuItem *)sender {
    NSString *text = [sender.representedObject isKindOfClass:[NSString class]] ? sender.representedObject : nil;
    if (text.length > 0) {
        [RBNotifier copySensitiveStringToPasteboard:text autoClearAfterSeconds:120.0];
    }
}

- (void)handleClearHistory:(id)sender {
    (void)sender;
    [_router clearHistory];
}

- (void)handleDismissCall:(id)sender {
    (void)sender;
    if (self.onDismissActiveCallAction) self.onDismissActiveCallAction();
}

- (void)handleToggleDnd:(id)sender {
    (void)sender;
    _router.store.dndEnabled = !_router.store.dndEnabled;
    [self syncPauseExpiryTimer];
    [self refreshIcon];
}

- (void)handleResumeAlerts:(id)sender {
    (void)sender;
    [_router.store resumeAlerts];
    [self syncPauseExpiryTimer];
    [self refreshIcon];
}

- (void)handlePausePreset:(NSMenuItem *)sender {
    int64_t seconds = (int64_t)sender.tag;
    if (seconds <= 0) return;
    [_router.store pauseForSeconds:seconds fromMs:[RBProtocol currentTimeMillis]];
    [self syncPauseExpiryTimer];
    [self refreshIcon];
}

- (void)handleToggleHidePreviews:(id)sender {
    (void)sender;
    _router.store.hidePreviewsEnabled = !_router.store.hidePreviewsEnabled;
}

- (void)handleToggleAutoCopyOtp:(id)sender {
    (void)sender;
    _router.store.autoCopyOtpEnabled = !_router.store.autoCopyOtpEnabled;
}

- (void)handleToggleRingSound:(id)sender {
    (void)sender;
    _router.store.ringSoundEnabled = !_router.store.ringSoundEnabled;
}

- (void)handleToggleNotifSound:(id)sender {
    (void)sender;
    _router.store.notifSoundEnabled = !_router.store.notifSoundEnabled;
}

- (void)handleSelectRingSound:(NSMenuItem *)sender {
    NSString *tone = [sender.representedObject isKindOfClass:[NSString class]] ? sender.representedObject : nil;
    if (tone.length == 0) return;
    _router.store.ringSoundName = tone;
    [RBCallBanner previewSystemSoundNamed:tone];
}

- (void)handleToggleLaunchAtLogin:(id)sender {
    (void)sender;
    if (@available(macOS 13.0, *)) {
        SMAppService *svc = [SMAppService mainAppService];
        if (svc.status == SMAppServiceStatusEnabled) {
            [svc unregisterAndReturnError:nil];
        } else {
            [svc registerAndReturnError:nil];
        }
    }
}

- (void)handlePair:(id)sender {
    (void)sender;
    if (self.onPairAction) self.onPairAction();
}

- (void)handleUnpair:(id)sender {
    (void)sender;
    if (self.onUnpairAction) self.onUnpairAction();
}

- (void)handleTestCall:(id)sender {
    (void)sender;
    if (self.onTestCallAction) self.onTestCallAction();
}

- (void)handleTestNotif:(id)sender {
    (void)sender;
    if (self.onTestNotifAction) self.onTestNotifAction();
}

- (void)handleOpenNotifSettings:(id)sender {
    (void)sender;
    if (self.onOpenNotifSettingsAction) self.onOpenNotifSettingsAction();
}

- (void)handleCheckUpdates:(id)sender {
    (void)sender;
    if (self.onCheckUpdatesAction) self.onCheckUpdatesAction();
}

- (void)handleQuit:(id)sender {
    (void)sender;
    if (self.onQuitAction) self.onQuitAction();
}

@end
