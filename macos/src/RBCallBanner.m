#import "RBCallBanner.h"
#import "RBStore.h"
#import <QuartzCore/QuartzCore.h>
#include <errno.h>
#include <fcntl.h>
#include <malloc/malloc.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

@implementation RBCallBanner {
    NSPanel *_panel;
    NSTextField *_nameLabel;
    NSTextField *_subtitleLabel;
    NSView *_iconBadge;
    NSButton *_copyButton;
    NSButton *_muteButton;
    NSTimer *_ringSoundTimer;
    NSTimer *_safetyTimeoutTimer;
    NSString *_soundName;
    NSString *_copyableNumber;
    BOOL _soundMutedByUser;
    pid_t _activeSoundPid;
    NSObject *_soundLock;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _activeSoundPid = -1;
        _soundLock = [[NSObject alloc] init];
    }
    return self;
}

+ (pid_t)spawnSystemSoundNamed:(nullable NSString *)soundName {
    NSString *safe = @"Glass";
    if (soundName.length > 0 && [[RBStore availableRingSoundNames] containsObject:soundName]) {
        safe = soundName;
    }
    char path[128];
    snprintf(path, sizeof(path), "/System/Library/Sounds/%s.aiff", safe.UTF8String);
    if (access(path, R_OK) != 0) {
        strlcpy(path, "/System/Library/Sounds/Glass.aiff", sizeof(path));
        if (access(path, R_OK) != 0) return -1;
    }

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

    char *const argv[] = { (char *)"afplay", path, NULL };
    pid_t pid = -1;
    int rc = posix_spawn(&pid, "/usr/bin/afplay", &actions, NULL, argv, NULL);
    posix_spawn_file_actions_destroy(&actions);
    return (rc == 0 && pid > 0) ? pid : -1;
}

+ (void)previewSystemSoundNamed:(nullable NSString *)soundName {
    // Out-of-process afplay keeps CoreAudio/AVFAudio/AVFCore/CFNetwork completely out of RingBar RAM
    pid_t pid = [self spawnSystemSoundNamed:soundName];
    if (pid <= 0) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{
        int status = 0;
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    });
}

- (BOOL)isVisible {
    return _panel != nil && _panel.isVisible;
}

- (void)showRingingEvent:(RBEvent *)event
               playSound:(BOOL)playSound
               soundName:(nullable NSString *)soundName
            hidePreviews:(BOOL)hidePreviews {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showRingingEvent:event playSound:playSound soundName:soundName hidePreviews:hidePreviews];
        });
        return;
    }

    _soundName = (soundName.length > 0) ? [soundName copy] : @"Glass";

    BOOL newlyCreated = NO;
    if (!_panel) {
        _soundMutedByUser = NO;
        [self buildPanel];
        newlyCreated = YES;
    }

    NSString *transport = [event transportDisplayName];
    BOOL canCopyNumber = (!hidePreviews && [RBProtocol isCopyablePhoneNumber:event.callerNumber]);
    _copyableNumber = canCopyNumber ? [event.callerNumber copy] : nil;

    if (hidePreviews) {
        _nameLabel.stringValue = @"Incoming Call";
        _subtitleLabel.stringValue = [NSString stringWithFormat:@"Caller hidden  •  %@", transport];
    } else {
        _nameLabel.stringValue = [event displayCallerLabel];
        if (event.callerName.length > 0 && event.callerNumber.length > 0) {
            _subtitleLabel.stringValue = [NSString stringWithFormat:@"%@  •  Incoming (%@)", event.callerNumber, transport];
        } else {
            _subtitleLabel.stringValue = [NSString stringWithFormat:@"Incoming Call  •  %@", transport];
        }
    }

    _copyButton.hidden = !canCopyNumber;
    if (canCopyNumber) {
        _copyButton.image = [NSImage imageWithSystemSymbolName:@"doc.on.doc" accessibilityDescription:@"Copy Number"];
        _copyButton.contentTintColor = [NSColor secondaryLabelColor];
        _copyButton.toolTip = @"Copy Number";
    }
    [self updateLabelAndButtonFramesPlaySound:playSound showCopy:canCopyNumber];

    [self resetSafetyTimer];

    if (newlyCreated) {
        _muteButton.hidden = !playSound;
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

        if (playSound && !_soundMutedByUser) {
            [self startRingSound];
        }
    }
}

- (void)updateLabelAndButtonFramesPlaySound:(BOOL)playSound showCopy:(BOOL)showCopy {
    if (!_panel) return;
    CGFloat width = _panel.frame.size.width;
    CGFloat rightEdge = width - 40.0; // space for Dismiss button
    if (playSound) {
        _muteButton.frame = NSMakeRect(rightEdge - 26.0, 28.0, 24.0, 24.0);
        rightEdge -= 28.0;
    }
    if (showCopy) {
        _copyButton.frame = NSMakeRect(rightEdge - 26.0, 28.0, 24.0, 24.0);
        rightEdge -= 28.0;
    }
    CGFloat textWidth = MAX(120.0, rightEdge - 72.0 - 6.0);
    _nameLabel.frame = NSMakeRect(72.0, 43.0, textWidth, 22.0);
    _subtitleLabel.frame = NSMakeRect(72.0, 21.0, textWidth, 18.0);
}

- (NSRect)targetPanelFrame {
    NSPoint mouseLoc = [NSEvent mouseLocation];
    NSScreen *screen = nil;
    for (NSScreen *candidate in NSScreen.screens) {
        if (NSPointInRect(mouseLoc, candidate.frame)) {
            screen = candidate;
            break;
        }
    }
    if (!screen) {
        screen = [NSScreen mainScreen] ?: NSScreen.screens.firstObject;
    }
    NSRect visible = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    CGFloat width = 372.0;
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
    nameLabel.frame = NSMakeRect(72, 43, frame.size.width - 144, 22);
    nameLabel.font = [NSFont systemFontOfSize:15.0 weight:NSFontWeightSemibold];
    nameLabel.textColor = [NSColor labelColor];
    nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [bg addSubview:nameLabel];

    // Subtitle (Phone number + transport)
    NSTextField *subLabel = [NSTextField labelWithString:@""];
    subLabel.frame = NSMakeRect(72, 21, frame.size.width - 144, 18);
    subLabel.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightRegular];
    subLabel.textColor = [NSColor secondaryLabelColor];
    subLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [bg addSubview:subLabel];

    // Copy number button (shown only for phone numbers when previews are visible)
    NSButton *copyBtn = [[NSButton alloc] initWithFrame:NSMakeRect(frame.size.width - 94, 28, 24, 24)];
    copyBtn.bordered = NO;
    copyBtn.bezelStyle = NSBezelStyleInline;
    copyBtn.image = [NSImage imageWithSystemSymbolName:@"doc.on.doc" accessibilityDescription:@"Copy Number"];
    copyBtn.contentTintColor = [NSColor secondaryLabelColor];
    copyBtn.toolTip = @"Copy Number";
    copyBtn.target = self;
    copyBtn.action = @selector(handleCopyNumberClicked:);
    copyBtn.hidden = YES;
    [bg addSubview:copyBtn];

    // Mute chime button (silences Mac chime while keeping caller ID visible)
    NSButton *muteBtn = [[NSButton alloc] initWithFrame:NSMakeRect(frame.size.width - 66, 28, 24, 24)];
    muteBtn.bordered = NO;
    muteBtn.bezelStyle = NSBezelStyleInline;
    muteBtn.image = [NSImage imageWithSystemSymbolName:@"speaker.wave.2.fill" accessibilityDescription:@"Mute Chime"];
    muteBtn.contentTintColor = [NSColor secondaryLabelColor];
    muteBtn.toolTip = @"Mute Chime";
    muteBtn.target = self;
    muteBtn.action = @selector(handleMuteClicked:);
    [bg addSubview:muteBtn];

    // Dismiss button
    NSButton *closeBtn = [[NSButton alloc] initWithFrame:NSMakeRect(frame.size.width - 36, 28, 24, 24)];
    closeBtn.bordered = NO;
    closeBtn.bezelStyle = NSBezelStyleInline;
    closeBtn.image = [NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:@"Dismiss"];
    closeBtn.contentTintColor = [NSColor tertiaryLabelColor];
    closeBtn.toolTip = @"Dismiss Banner";
    closeBtn.target = self;
    closeBtn.action = @selector(handleDismissClicked:);
    [bg addSubview:closeBtn];

    panel.contentView = bg;

    _panel = panel;
    _nameLabel = nameLabel;
    _subtitleLabel = subLabel;
    _iconBadge = badge;
    _copyButton = copyBtn;
    _muteButton = muteBtn;
}

- (void)handleCopyNumberClicked:(id)sender {
    (void)sender;
    if (_copyableNumber.length == 0) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:_copyableNumber forType:NSPasteboardTypeString];
    _copyButton.image = [NSImage imageWithSystemSymbolName:@"checkmark" accessibilityDescription:@"Copied"];
    _copyButton.contentTintColor = [NSColor systemGreenColor];
    _copyButton.toolTip = @"Copied!";
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s->_copyButton) return;
        s->_copyButton.image = [NSImage imageWithSystemSymbolName:@"doc.on.doc" accessibilityDescription:@"Copy Number"];
        s->_copyButton.contentTintColor = [NSColor secondaryLabelColor];
        s->_copyButton.toolTip = @"Copy Number";
    });
}

- (void)handleMuteClicked:(id)sender {
    (void)sender;
    _soundMutedByUser = YES;
    [self stopRingSound];
    _muteButton.image = [NSImage imageWithSystemSymbolName:@"speaker.slash.fill" accessibilityDescription:@"Chime Muted"];
    _muteButton.contentTintColor = [NSColor tertiaryLabelColor];
    _muteButton.toolTip = @"Chime Muted";
    _muteButton.enabled = NO;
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
    [self terminateActiveSoundProcess];
    pid_t pid = [RBCallBanner spawnSystemSoundNamed:_soundName];
    if (pid <= 0) return;

    @synchronized (_soundLock) {
        _activeSoundPid = pid;
    }

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{
        siginfo_t si;
        memset(&si, 0, sizeof(si));
        // Wait without reaping first so _activeSoundPid is cleared before PID can ever be reused
        while (waitid(P_PID, (id_t)pid, &si, WEXITED | WNOWAIT) < 0 && errno == EINTR) {}
        __strong typeof(weakSelf) s = weakSelf;
        if (s) {
            @synchronized (s->_soundLock) {
                if (s->_activeSoundPid == pid) {
                    s->_activeSoundPid = -1;
                }
            }
        }
        int status = 0;
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    });
}

- (void)terminateActiveSoundProcess {
    @synchronized (_soundLock) {
        if (_activeSoundPid > 0) {
            kill(_activeSoundPid, SIGTERM);
            _activeSoundPid = -1;
        }
    }
}

- (void)stopRingSound {
    [_ringSoundTimer invalidate];
    _ringSoundTimer = nil;
    [self terminateActiveSoundProcess];
}

- (void)resetSafetyTimer {
    [_safetyTimeoutTimer invalidate];
    __weak typeof(self) weakSelf = self;
    _safetyTimeoutTimer = [NSTimer scheduledTimerWithTimeInterval:75.0 repeats:NO block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s dismiss];
        if (s.onUserDismissBlock) {
            s.onUserDismissBlock();
        }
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
    _copyButton = nil;
    _muteButton = nil;
    _copyableNumber = nil;
    _soundMutedByUser = NO;

    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0.16;
        closingPanel.animator.alphaValue = 0.0;
    } completionHandler:^{
        [closingPanel orderOut:nil];
        closingPanel.contentView = nil;
        malloc_zone_pressure_relief(NULL, 0);
    }];
}

@end
