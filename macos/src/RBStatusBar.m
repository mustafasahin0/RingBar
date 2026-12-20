#import "RBStatusBar.h"
#import <ServiceManagement/ServiceManagement.h>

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
        _statusItem.menu = _menu;
        [self refreshIcon];
    }
    return self;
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

    BOOL ringing = (_router.activeCall != nil);
    BOOL paused = _router.store.dndEnabled;
    NSString *desc = @"RingBar";
    if (ringing) {
        desc = @"RingBar — Incoming Call";
    } else if (paused) {
        desc = @"RingBar — Alerts Paused";
    }

    NSImage *img = [self ringBarLogoImageForRinging:ringing paused:paused];
    img.accessibilityDescription = desc;
    btn.image = img;
    btn.toolTip = desc;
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
            if (ev.type == RBEventTypeCall) {
                NSString *prefix = (ev.callState == RBCallStateMissed) ? @"Missed Call: " : @"Call: ";
                line = [prefix stringByAppendingString:[ev displayCallerLabel]];
            } else {
                NSString *app = ev.appName.length > 0 ? ev.appName : @"Android";
                NSString *body = ev.title.length > 0 ? ev.title : ev.text;
                if (ev.title.length > 0 && ev.text.length > 0) {
                    body = [NSString stringWithFormat:@"%@ — %@", ev.title, ev.text];
                }
                line = [NSString stringWithFormat:@"%@: %@", app, body];
            }
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:[self truncate:line maxLen:48]
                                                          action:@selector(handleCopyHistoryItem:)
                                                   keyEquivalent:@""];
            item.target = self;
            item.representedObject = line;
            [menu addItem:item];
        }

        NSMenuItem *clearItem = [[NSMenuItem alloc] initWithTitle:@"Clear History"
                                                           action:@selector(handleClearHistory:)
                                                    keyEquivalent:@""];
        clearItem.target = self;
        [menu addItem:clearItem];
    }

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *dndItem = [[NSMenuItem alloc] initWithTitle:@"Pause Alerts (Do Not Disturb)"
                                                     action:@selector(handleToggleDnd:)
                                              keyEquivalent:@""];
    dndItem.target = self;
    dndItem.state = store.dndEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:dndItem];

    NSMenuItem *soundItem = [[NSMenuItem alloc] initWithTitle:@"Play Sound on Incoming Call"
                                                       action:@selector(handleToggleRingSound:)
                                                keyEquivalent:@""];
    soundItem.target = self;
    soundItem.state = store.ringSoundEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:soundItem];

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
        NSMenuItem *unpairItem = [[NSMenuItem alloc] initWithTitle:@"Unpair Phone"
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

- (void)handleCopyHistoryItem:(NSMenuItem *)sender {
    NSString *text = [sender.representedObject isKindOfClass:[NSString class]] ? sender.representedObject : nil;
    if (text.length > 0) {
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        [pb clearContents];
        [pb setString:text forType:NSPasteboardTypeString];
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
    [self refreshIcon];
}

- (void)handleToggleRingSound:(id)sender {
    (void)sender;
    _router.store.ringSoundEnabled = !_router.store.ringSoundEnabled;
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
