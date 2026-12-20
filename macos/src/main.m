#import <AppKit/AppKit.h>
#import "RBAppDelegate.h"

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        RBAppDelegate *delegate = [[RBAppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
