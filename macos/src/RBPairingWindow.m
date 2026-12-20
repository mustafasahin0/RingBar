#import "RBPairingWindow.h"
#include <malloc/malloc.h>

@interface RBPairingWindow () <NSWindowDelegate>
@end

@implementation RBPairingWindow {
    NSWindow *_window;
    NSTextField *_titleLabel;
    NSTextField *_detailLabel;
    NSTextField *_endpointLabel;
    NSTextField *_sasLabel;
    NSButton *_approveButton;
    NSButton *_rejectButton;
}

- (void)ensureWindow {
    if (_window) return;

    NSRect frame = NSMakeRect(0, 0, 380, 232);
    NSWindow *win = [[NSWindow alloc] initWithContentRect:frame
                                                styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.title = @"Pair Android Phone";
    win.releasedWhenClosed = NO;
    win.delegate = self;
    [win center];

    NSView *content = [[NSView alloc] initWithFrame:frame];

    NSTextField *title = [NSTextField labelWithString:@"Pair with RingBar"];
    title.frame = NSMakeRect(20, 188, 340, 24);
    title.font = [NSFont systemFontOfSize:16.0 weight:NSFontWeightSemibold];
    [content addSubview:title];

    NSTextField *detail = [NSTextField wrappingLabelWithString:@""];
    detail.frame = NSMakeRect(20, 136, 340, 44);
    detail.font = [NSFont systemFontOfSize:12.5];
    detail.textColor = [NSColor secondaryLabelColor];
    [content addSubview:detail];

    NSTextField *sas = [NSTextField labelWithString:@""];
    sas.frame = NSMakeRect(20, 84, 340, 42);
    sas.alignment = NSTextAlignmentCenter;
    sas.font = [NSFont monospacedDigitSystemFontOfSize:32.0 weight:NSFontWeightBold];
    sas.hidden = YES;
    [content addSubview:sas];

    NSTextField *endpoint = [NSTextField labelWithString:@""];
    endpoint.frame = NSMakeRect(20, 56, 340, 20);
    endpoint.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightRegular];
    endpoint.textColor = [NSColor tertiaryLabelColor];
    endpoint.selectable = YES;
    [content addSubview:endpoint];

    NSButton *approve = [NSButton buttonWithTitle:@"Approve & Pair" target:self action:@selector(handleApprove:)];
    approve.frame = NSMakeRect(236, 16, 124, 30);
    approve.bezelStyle = NSBezelStyleRounded;
    approve.keyEquivalent = @"\r";
    approve.hidden = YES;
    [content addSubview:approve];

    NSButton *reject = [NSButton buttonWithTitle:@"Reject" target:self action:@selector(handleReject:)];
    reject.frame = NSMakeRect(146, 16, 82, 30);
    reject.bezelStyle = NSBezelStyleRounded;
    reject.hidden = YES;
    [content addSubview:reject];

    win.contentView = content;
    _window = win;
    _titleLabel = title;
    _detailLabel = detail;
    _endpointLabel = endpoint;
    _sasLabel = sas;
    _approveButton = approve;
    _rejectButton = reject;
}

- (void)updateEndpointWithIp:(nullable NSString *)ipAddress port:(uint16_t)port bleName:(NSString *)bleName {
    if (ipAddress.length > 0 && port > 0) {
        _endpointLabel.stringValue = [NSString stringWithFormat:@"Manual LAN: %@:%u  •  BLE: %@", ipAddress, (unsigned)port, bleName];
    } else {
        _endpointLabel.stringValue = [NSString stringWithFormat:@"BLE Name: %@", bleName];
    }
}

- (void)showWaitingWithMacName:(NSString *)macName
                     ipAddress:(nullable NSString *)ipAddress
                          port:(uint16_t)port
                       bleName:(NSString *)bleName {
    [self ensureWindow];
    _titleLabel.stringValue = [NSString stringWithFormat:@"Waiting for Android (%@)", macName];
    _detailLabel.stringValue = @"Open RingBar on your Android phone, tap this Mac in the discovery list (Wi-Fi or Bluetooth), and confirm the 6-digit code.";
    _sasLabel.hidden = YES;
    _approveButton.hidden = YES;
    _rejectButton.hidden = YES;
    [self updateEndpointWithIp:ipAddress port:port bleName:bleName];

    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
}

- (void)showPendingRequest:(RBPendingPairing *)request
                   macName:(NSString *)macName
                 ipAddress:(nullable NSString *)ipAddress
                      port:(uint16_t)port
                   bleName:(NSString *)bleName {
    (void)macName;
    [self ensureWindow];
    NSString *via = (request.transport == RBTransportKindBluetooth) ? @"Bluetooth" : @"Wi-Fi";
    _titleLabel.stringValue = [NSString stringWithFormat:@"Pair with %@?", request.androidDeviceName];
    _detailLabel.stringValue = [NSString stringWithFormat:@"Verify this 6-digit code matches the code shown on %@ (%@), then click Approve.",
                                request.androidDeviceName, via];
    _sasLabel.stringValue = request.formattedSasCode;
    _sasLabel.hidden = NO;
    _approveButton.hidden = NO;
    _rejectButton.hidden = NO;
    [self updateEndpointWithIp:ipAddress port:port bleName:bleName];

    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
}

- (void)showPairingFinishedApproved:(BOOL)approved deviceName:(nullable NSString *)deviceName {
    if (!_window) return;
    _approveButton.hidden = YES;
    _rejectButton.hidden = YES;
    if (approved) {
        _titleLabel.stringValue = @"Paired Successfully";
        _detailLabel.stringValue = [NSString stringWithFormat:@"RingBar is now paired with %@. Incoming calls and notifications will appear automatically.",
                                    deviceName ?: @"Android Phone"];
        _sasLabel.stringValue = @"✓";
        _sasLabel.hidden = NO;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf close];
        });
    } else {
        _titleLabel.stringValue = @"Pairing Cancelled";
        _detailLabel.stringValue = @"The pairing request was rejected.";
        _sasLabel.hidden = YES;
    }
}

- (void)handleApprove:(id)sender {
    (void)sender;
    if (self.onApproveBlock) {
        self.onApproveBlock();
    }
}

- (void)handleReject:(id)sender {
    (void)sender;
    if (self.onRejectBlock) {
        self.onRejectBlock();
    }
    [self close];
}

- (void)close {
    [_window close];
}

- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    _window.delegate = nil;
    _window.contentView = nil;
    _window = nil;
    _titleLabel = nil;
    _detailLabel = nil;
    _endpointLabel = nil;
    _sasLabel = nil;
    _approveButton = nil;
    _rejectButton = nil;
    malloc_zone_pressure_relief(NULL, 0);
}

@end
