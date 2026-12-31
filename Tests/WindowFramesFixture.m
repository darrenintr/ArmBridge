#import <AppKit/AppKit.h>
#include <stdbool.h>

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        CGRect visible = NSScreen.mainScreen.visibleFrame;
        CGRect frame = CGRectMake(CGRectGetMinX(visible) + 4, CGRectGetMinY(visible) + 4, 220, 160);
        NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered defer:NO];
        window.backgroundColor = NSColor.whiteColor;
        NSView *stripe = [[NSView alloc] initWithFrame:CGRectMake(0, 80, 220, 80)];
        stripe.wantsLayer = YES;
        stripe.layer.backgroundColor = NSColor.blueColor.CGColor;
        [window.contentView addSubview:stripe];
        [window orderBack:nil];
        NSWindow *cover = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless
                                                     backing:NSBackingStoreBuffered defer:NO];
        cover.backgroundColor = NSColor.blackColor;
        [cover orderWindow:NSWindowAbove relativeTo:window.windowNumber];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
        NSArray *windowInfo = CFBridgingRelease(CGWindowListCopyWindowInfo(
            kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
        NSUInteger targetIndex = NSNotFound, coverIndex = NSNotFound;
        for (NSUInteger index = 0; index < windowInfo.count; index++) {
            NSNumber *number = windowInfo[index][(__bridge NSString *)kCGWindowNumber];
            if (number.longValue == window.windowNumber) targetIndex = index;
            if (number.longValue == cover.windowNumber) coverIndex = index;
        }
        if (targetIndex == NSNotFound || coverIndex >= targetIndex) {
            fprintf(stderr, "unexpected stacking for %ld %ld, order %lu %lu\n",
                    window.windowNumber, cover.windowNumber, targetIndex, coverIndex);
            return 2;
        }
        printf("%ld %ld %d\n", window.windowNumber, cover.windowNumber, NSApp.active);
        fflush(stdout);
        __block bool alternate = false;
        [NSTimer scheduledTimerWithTimeInterval:0.08 repeats:YES block:^(NSTimer *timer) {
            (void)timer;
            alternate = !alternate;
            stripe.layer.backgroundColor = (alternate ? NSColor.redColor : NSColor.blueColor).CGColor;
        }];
        [NSTimer scheduledTimerWithTimeInterval:30 repeats:NO block:^(NSTimer *timer) {
            (void)timer;
            [NSApp terminate:nil];
        }];
        [NSApp run];
        (void)cover.windowNumber;
    }
}
