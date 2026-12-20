#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>

static void saveBitmapPNG(NSBitmapImageRep *rep, NSString *path) {
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:path atomically:YES];
}

static void drawRoundedRect(CGContextRef ctx, CGRect r, CGFloat radius) {
    CGPathRef path = CGPathCreateWithRoundedRect(r, radius, radius, NULL);
    CGContextAddPath(ctx, path);
    CGPathRelease(path);
}

static void drawText(NSString *text, CGPoint pt, CGFloat size, NSFontWeight weight, NSColor *color, BOOL mono) {
    NSFont *font = mono
        ? [NSFont monospacedSystemFontOfSize:size weight:weight]
        : [NSFont systemFontOfSize:size weight:weight];
    NSDictionary *attrs = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color
    };
    [text drawAtPoint:pt withAttributes:attrs];
}

static void generateIconAtSize(NSString *outPath, int s) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:s pixelsHigh:s bitsPerSample:8
                 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                  colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *gctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:gctx];
    CGContextRef ctx = gctx.CGContext;
    CGFloat sc = (CGFloat)s / 512.0;
    CGContextScaleCTM(ctx, sc, sc);

    CGRect tile = CGRectMake(28, 28, 512 - 56, 512 - 56);
    drawRoundedRect(ctx, tile, 112);
    CGContextSaveGState(ctx);
    CGContextClip(ctx);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGFloat comps[] = {
        0.11, 0.77, 0.44, 1.0,
        0.05, 0.54, 0.58, 1.0
    };
    CGGradientRef grad = CGGradientCreateWithColorComponents(cs, comps, NULL, 2);
    CGContextDrawLinearGradient(ctx, grad, CGPointMake(0, 512), CGPointMake(512, 0), 0);
    CGGradientRelease(grad);
    CGColorSpaceRelease(cs);
    CGContextRestoreGState(ctx);

    // Crisp minimalist ring waves + phone dot
    CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
    CGContextFillEllipseInRect(ctx, CGRectMake(144, 144, 96, 96));

    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 1);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineWidth(ctx, 30);
    CGContextAddArc(ctx, 192, 192, 108, 0.0, M_PI_2, 0);
    CGContextStrokePath(ctx);
    CGContextAddArc(ctx, 192, 192, 178, 0.0, M_PI_2, 0);
    CGContextStrokePath(ctx);

    [NSGraphicsContext restoreGraphicsState];
    saveBitmapPNG(rep, outPath);
}

static void generateIconset(NSString *iconsetDir) {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:iconsetDir withIntermediateDirectories:YES attributes:nil error:nil];
    int baseSizes[] = {16, 32, 128, 256, 512};
    for (int i = 0; i < 5; i++) {
        int b = baseSizes[i];
        NSString *p1 = [iconsetDir stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"icon_%dx%d.png", b, b]];
        NSString *p2 = [iconsetDir stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"icon_%dx%d@2x.png", b, b]];
        generateIconAtSize(p1, b);
        generateIconAtSize(p2, b * 2);
    }
}

static void generatePreview(NSString *outPath) {
    int W = 1520, H = 632;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:W pixelsHigh:H bitsPerSample:8
                 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                  colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *gctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:gctx];
    CGContextRef ctx = gctx.CGContext;

    // Rich dark background with subtle emerald radial glow
    CGContextSetRGBFillColor(ctx, 0.043, 0.047, 0.059, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, W, H));

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGFloat glowComps[] = { 0.11, 0.77, 0.44, 0.20, 0.11, 0.77, 0.44, 0.0 };
    CGGradientRef glow = CGGradientCreateWithColorComponents(cs, glowComps, NULL, 2);
    CGContextDrawRadialGradient(ctx, glow, CGPointMake(W * 0.5, H * 0.92), 0, CGPointMake(W * 0.5, H * 0.92), 620, 0);
    CGGradientRelease(glow);
    CGColorSpaceRelease(cs);

    // Top macOS menu bar strip
    CGContextSetRGBFillColor(ctx, 0.10, 0.11, 0.14, 0.95);
    CGContextFillRect(ctx, CGRectMake(0, H - 44, W, 44));
    CGContextSetRGBFillColor(ctx, 1, 1, 1, 0.08);
    CGContextFillRect(ctx, CGRectMake(0, H - 45, W, 1));
    drawText(@"RingBar", CGPointMake(32, H - 32), 15, NSFontWeightSemibold, [NSColor colorWithWhite:0.95 alpha:1], NO);
    drawText(@"Wi-Fi  •  BLE  •  Tue 10:42 PM", CGPointMake(W - 260, H - 31), 14, NSFontWeightMedium, [NSColor colorWithWhite:0.85 alpha:1], NO);

    // Left hero branding + metrics
    drawText(@"RingBar", CGPointMake(76, 448), 58, NSFontWeightBold, [NSColor colorWithWhite:0.97 alpha:1], NO);
    drawText(@"Android Calls & Notifications on macOS", CGPointMake(78, 404), 24, NSFontWeightMedium,
             [NSColor colorWithRed:0.15 green:0.82 blue:0.49 alpha:1], NO);
    drawText(@"Pure Objective-C macOS menu bar app + Pure Java Android app.", CGPointMake(78, 358), 18, NSFontWeightRegular,
             [NSColor colorWithWhite:0.65 alpha:1], NO);
    drawText(@"Encrypted Local Wi-Fi with automatic Bluetooth LE fallback.", CGPointMake(78, 328), 18, NSFontWeightRegular,
             [NSColor colorWithWhite:0.65 alpha:1], NO);

    // 4 compact stat pills
    NSArray *vals = @[@"8.5 MB", @"0.0%", @"42 KB", @"Zero"];
    NSArray *lbls = @[@"macOS RAM", @"Idle CPU", @"Android APK", @"Cloud / Deps"];
    for (int i = 0; i < 4; i++) {
        CGRect card = CGRectMake(78 + i * 168, 176, 152, 92);
        drawRoundedRect(ctx, card, 14);
        CGContextSetRGBFillColor(ctx, 0.09, 0.10, 0.125, 1.0);
        CGContextFillPath(ctx);
        drawRoundedRect(ctx, card, 14);
        CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 0.10);
        CGContextSetLineWidth(ctx, 1);
        CGContextStrokePath(ctx);
        drawText(vals[i], CGPointMake(card.origin.x + 18, card.origin.y + 46), 24, NSFontWeightBold, [NSColor whiteColor], YES);
        drawText(lbls[i], CGPointMake(card.origin.x + 18, card.origin.y + 18), 13, NSFontWeightMedium, [NSColor colorWithWhite:0.58 alpha:1], NO);
    }

    drawText(@"github.com/mustafasahin0/RingBar", CGPointMake(78, 86), 16, NSFontWeightMedium,
             [NSColor colorWithWhite:0.48 alpha:1], YES);

    // Right side: Live Floating Incoming Call Banner HUD
    CGRect hud = CGRectMake(830, 396, 610, 134);
    CGContextSaveGState(ctx);
    CGContextSetShadowWithColor(ctx, CGSizeMake(0, -14), 36, [[NSColor colorWithWhite:0 alpha:0.65] CGColor]);
    drawRoundedRect(ctx, hud, 26);
    CGContextSetRGBFillColor(ctx, 0.125, 0.135, 0.165, 0.96);
    CGContextFillPath(ctx);
    CGContextRestoreGState(ctx);

    drawRoundedRect(ctx, hud, 26);
    CGContextSetRGBStrokeColor(ctx, 0.15, 0.82, 0.49, 0.45);
    CGContextSetLineWidth(ctx, 1.5);
    CGContextStrokePath(ctx);

    // Green circular call badge with crisp white SF Symbol phone.fill
    CGContextSetRGBFillColor(ctx, 0.14, 0.78, 0.44, 1.0);
    CGContextFillEllipseInRect(ctx, CGRectMake(hud.origin.x + 26, hud.origin.y + 31, 72, 72));
    NSImage *phoneSym = [NSImage imageWithSystemSymbolName:@"phone.fill" accessibilityDescription:@"Phone"];
    NSImageSymbolConfiguration *symCfg = [NSImageSymbolConfiguration configurationWithPointSize:30 weight:NSFontWeightSemibold];
    phoneSym = [phoneSym imageWithSymbolConfiguration:symCfg];
    if (phoneSym) {
        NSImage *tinted = [phoneSym copy];
        [tinted lockFocus];
        [[NSColor whiteColor] set];
        NSRectFillUsingOperation(NSMakeRect(0, 0, tinted.size.width, tinted.size.height), NSCompositingOperationSourceAtop);
        [tinted unlockFocus];
        [tinted drawInRect:NSMakeRect(hud.origin.x + 44, hud.origin.y + 49, 36, 36)
                  fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
    }

    drawText(@"Alice Smith", CGPointMake(hud.origin.x + 118, hud.origin.y + 72), 26, NSFontWeightSemibold, [NSColor whiteColor], NO);
    drawText(@"+1 (555) 019-2834  •  Incoming Call (Wi-Fi)", CGPointMake(hud.origin.x + 118, hud.origin.y + 36),
             17, NSFontWeightRegular, [NSColor colorWithWhite:0.70 alpha:1], NO);

    // Right side: Native macOS Notification Card below it
    CGRect notif = CGRectMake(830, 224, 610, 128);
    CGContextSaveGState(ctx);
    CGContextSetShadowWithColor(ctx, CGSizeMake(0, -10), 28, [[NSColor colorWithWhite:0 alpha:0.55] CGColor]);
    drawRoundedRect(ctx, notif, 22);
    CGContextSetRGBFillColor(ctx, 0.11, 0.12, 0.15, 0.95);
    CGContextFillPath(ctx);
    CGContextRestoreGState(ctx);

    drawRoundedRect(ctx, notif, 22);
    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 0.11);
    CGContextSetLineWidth(ctx, 1.0);
    CGContextStrokePath(ctx);

    drawRoundedRect(ctx, CGRectMake(notif.origin.x + 26, notif.origin.y + 36, 56, 56), 14);
    CGContextSetRGBFillColor(ctx, 0.08, 0.62, 0.54, 1.0);
    CGContextFillPath(ctx);
    drawText(@"R", CGPointMake(notif.origin.x + 44, notif.origin.y + 47), 28, NSFontWeightBold, [NSColor whiteColor], NO);

    drawText(@"Messages  •  now", CGPointMake(notif.origin.x + 102, notif.origin.y + 84), 15, NSFontWeightSemibold,
             [NSColor colorWithWhite:0.62 alpha:1], NO);
    drawText(@"Alex Rivera", CGPointMake(notif.origin.x + 102, notif.origin.y + 56), 19, NSFontWeightSemibold, [NSColor whiteColor], NO);
    drawText(@"Running 5 mins late — see you at the coffee shop!", CGPointMake(notif.origin.x + 102, notif.origin.y + 26),
             16, NSFontWeightRegular, [NSColor colorWithWhite:0.76 alpha:1], NO);

    // Subtle footer pill showing encrypted link
    CGRect linkPill = CGRectMake(830, 126, 610, 56);
    drawRoundedRect(ctx, linkPill, 14);
    CGContextSetRGBFillColor(ctx, 0.08, 0.09, 0.115, 1.0);
    CGContextFillPath(ctx);
    drawRoundedRect(ctx, linkPill, 14);
    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 0.08);
    CGContextSetLineWidth(ctx, 1.0);
    CGContextStrokePath(ctx);
    drawText(@"E2E Encrypted: P-256 ECDH + AES-256-CTR/HMAC  •  Wi-Fi + BLE",
             CGPointMake(linkPill.origin.x + 24, linkPill.origin.y + 19), 14.0, NSFontWeightMedium,
             [NSColor colorWithRed:0.45 green:0.88 blue:0.65 alpha:1], YES);

    [NSGraphicsContext restoreGraphicsState];
    saveBitmapPNG(rep, outPath);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 3) return 1;
        generateIconAtSize([NSString stringWithUTF8String:argv[1]], 512);
        generatePreview([NSString stringWithUTF8String:argv[2]]);
        if (argc >= 4) {
            generateIconset([NSString stringWithUTF8String:argv[3]]);
        }
    }
    return 0;
}
