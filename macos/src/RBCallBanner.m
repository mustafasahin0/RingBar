#import "RBCallBanner.h"
#import <QuartzCore/QuartzCore.h>

@implementation RBCallBanner {
    NSPanel *_panel;
    NSTextField *_nameLabel;
    NSTextField *_subtitleLabel;
    NSView *_iconBadge;
    NSTimer *_ringSoundTimer;
    NSTimer *_safetyTimeoutTimer;
}

- (BOOL)isVisible {
    return _panel != nil && _panel.isVisible;
}

- (void)showRingingEvent:(RBEvent *)event playSound:(BOOL)playSound {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showRingingEvent:event playSound:playSound];
        });
        return;
    }

    BOOL newlyCreated = NO;
    if (!_panel) {
        [self buildPanel];
        newlyCreated = YES;
    }

    _nameLabel.stringValue = [event displayCallerLabel];

    NSString *transport = [event transportDisplayName];
    if (event.callerName.length > 0 && event.callerNumber.length > 0) {
        _subtitleLabel.stringValue = [NSString stringWithFormat:@"%@  •  Incoming (%@)", event.callerNumber, transport];
    } else {
        _subtitleLabel.stringValue = [NSString stringWithFormat:@"Incoming Call  •  %@", transport];
    }

    [self resetSafetyTimer];

    if (newlyCreated) {
        NSRect finalFrame = [self targetPanelFrame];
        NSRect startFrame = finalFrame;
        startFrame.origin.y += 16.0;
        [_panel setFrame:startFrame display:NO];
        _panel.alphaValue = 0.0;
        [_panel orderFrontRegardless];

        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = 0.22;
            context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [self->_panel.animator setFrame:finalFrame display:YES];
            self->_panel.animator.alphaValue = 1.0;
        } completionHandler:nil];

        if (playSound) {
            [self startRingSound];
        }
    }
}

- (NSRect)targetPanelFrame {
    NSScreen *screen = [NSScreen mainScreen] ?: NSScreen.screens.firstObject;
    NSRect visible = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    CGFloat width = 348.0;
    CGFloat height = 84.0;
    CGFloat x = NSMaxX(visible) - width - 16.0;
    CGFloat y = NSMaxY(visible) - height - 12.0;
    return NSMakeRect(x, y, width, height);
}

- (void)buildPanel {
    NSRect frame = [self targetPanelFrame];
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame
                                                styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    panel.level = NSStatusWindowLevel;
    panel.opaque = NO;
    panel.backgroundColor = [NSColor clearColor];
    panel.hasShadow = YES;
    panel.hidesOnDeactivate = NO;
    panel.releasedWhenClosed = NO;
    panel.movableByWindowBackground = YES;
    panel.collectionBehavior = (NSWindowCollectionBehaviorCanJoinAllSpaces |
                                NSWindowCollectionBehaviorFullScreenAuxiliary |
                                NSWindowCollectionBehaviorTransient);

    NSVisualEffectView *bg = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    bg.material = NSVisualEffectMaterialHUDWindow;
    bg.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    bg.state = NSVisualEffectStateActive;
    bg.wantsLayer = YES;
    bg.layer.cornerRadius = 18.0;
    bg.layer.masksToBounds = YES;
    bg.layer.borderWidth = 0.5;
    bg.layer.borderColor = [[NSColor colorWithWhite:1.0 alpha:0.18] CGColor];

    // Pulsing green phone badge
    NSView *badge = [[NSView alloc] initWithFrame:NSMakeRect(16, 20, 44, 44)];
    badge.wantsLayer = YES;
    badge.layer.cornerRadius = 22.0;
    badge.layer.backgroundColor = [[NSColor systemGreenColor] CGColor];

    NSImage *phoneImg = [NSImage imageWithSystemSymbolName:@"phone.fill" accessibilityDescription:@"Incoming Call"];
    NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:19.0 weight:NSFontWeightSemibold];
    phoneImg = [phoneImg imageWithSymbolConfiguration:cfg];

    NSImageView *iconView = [[NSImageView alloc] initWithFrame:NSMakeRect(10, 10, 24, 24)];
    iconView.image = phoneImg;
    iconView.contentTintColor = [NSColor whiteColor];
    [badge addSubview:iconView];

    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @1.0;
    pulse.toValue = @0.55;
    pulse.duration = 0.65;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    [badge.layer addAnimation:pulse forKey:@"ringbar.pulse"];
    [bg addSubview:badge];

    // Caller Name
    NSTextField *nameLabel = [NSTextField labelWithString:@""];
    nameLabel.frame = NSMakeRect(72, 43, frame.size.width - 114, 22);
    nameLabel.font = [NSFont systemFontOfSize:15.0 weight:NSFontWeightSemibold];
    nameLabel.textColor = [NSColor labelColor];
    nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [bg addSubview:nameLabel];

    // Subtitle (Phone number + transport)
    NSTextField *subLabel = [NSTextField labelWithString:@""];
    subLabel.frame = NSMakeRect(72, 21, frame.size.width - 114, 18);
    subLabel.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightRegular];
    subLabel.textColor = [NSColor secondaryLabelColor];
    subLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [bg addSubview:subLabel];

    // Dismiss button
    NSButton *closeBtn = [[NSButton alloc] initWithFrame:NSMakeRect(frame.size.width - 36, 28, 24, 24)];
    closeBtn.bordered = NO;
    closeBtn.bezelStyle = NSBezelStyleInline;
    closeBtn.image = [NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:@"Dismiss"];
    closeBtn.contentTintColor = [NSColor tertiaryLabelColor];
    closeBtn.target = self;
    closeBtn.action = @selector(handleDismissClicked:);
    [bg addSubview:closeBtn];

    panel.contentView = bg;

    _panel = panel;
    _nameLabel = nameLabel;
    _subtitleLabel = subLabel;
    _iconBadge = badge;
}

- (void)handleDismissClicked:(id)sender {
    (void)sender;
    [self dismiss];
    if (self.onUserDismissBlock) {
        self.onUserDismissBlock();
    }
}

- (void)startRingSound {
    [self stopRingSound];
    [self playOneChime];
    __weak typeof(self) weakSelf = self;
    _ringSoundTimer = [NSTimer scheduledTimerWithTimeInterval:2.6 repeats:YES block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        [weakSelf playOneChime];
    }];
}

- (void)playOneChime {
    NSSound *sound = [NSSound soundNamed:@"Glass"] ?: [NSSound soundNamed:@"Ping"];
    [sound play];
}

- (void)stopRingSound {
    [_ringSoundTimer invalidate];
    _ringSoundTimer = nil;
}

- (void)resetSafetyTimer {
    [_safetyTimeoutTimer invalidate];
    __weak typeof(self) weakSelf = self;
    _safetyTimeoutTimer = [NSTimer scheduledTimerWithTimeInterval:75.0 repeats:NO block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        [weakSelf dismiss];
    }];
}

- (void)dismiss {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self dismiss]; });
        return;
    }

    [self stopRingSound];
    [_safetyTimeoutTimer invalidate];
    _safetyTimeoutTimer = nil;

    if (!_panel) return;

    // Detach immediately so idle RAM is fully reclaimed once fade finishes
    NSPanel *closingPanel = _panel;
    [_iconBadge.layer removeAllAnimations];
    _panel = nil;
    _nameLabel = nil;
    _subtitleLabel = nil;
    _iconBadge = nil;

    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0.16;
        closingPanel.animator.alphaValue = 0.0;
    } completionHandler:^{
        [closingPanel orderOut:nil];
        closingPanel.contentView = nil;
    }];
}

@end
