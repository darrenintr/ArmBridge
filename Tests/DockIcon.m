#import <AppKit/AppKit.h>
#import "../Runtime/src/app_role.h"
#import <CoreGraphics/CoreGraphics.h>
#import <stdint.h>
#import <stdio.h>
#import <string.h>

#ifndef __arm64__
#error The Dock icon probe must use an arm64-only guest.
#endif

enum { side = 64, imageBytes = side * side * 4 };

static CGContextRef bitmap(void *bytes) {
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(bytes, side, side, 8, side * 4, colorSpace,
                                                  (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colorSpace);
    return context;
}

static BOOL raster(NSImage *image, uint8_t pixels[imageBytes]) {
    if (!image.valid) return NO;
    NSRect proposed = NSMakeRect(0, 0, side, side);
    CGImageRef art = [image CGImageForProposedRect:&proposed context:nil hints:nil];
    if (!art) return NO;

    memset(pixels, 0, imageBytes);
    CGContextRef context = bitmap(pixels);
    if (!context) return NO;
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0, 0, side, side), art);
    CGContextRelease(context);
    for (size_t i = 3; i < imageBytes; i += 4)
        if (pixels[i]) return YES;
    return NO;
}

static NSImage *placeholderImage(void) {
    CGContextRef context = bitmap(NULL);
    if (!context) return nil;
    CGContextSetRGBFillColor(context, 0.9, 0.15, 0.65, 1);
    CGContextFillRect(context, CGRectMake(0, 0, side, side));
    CGImageRef art = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (!art) return nil;

    NSImage *image = [[NSImage alloc] initWithCGImage:art size:NSMakeSize(side, side)];
    CGImageRelease(art);
    return image;
}

static BOOL sameRaster(const uint8_t actual[imageBytes], const uint8_t expected[imageBytes]) {
    // AppKit can round color channels when converting an assigned icon back to NSImage.
    for (size_t i = 0; i < imageBytes; ++i)
        if (abs((int)actual[i] - (int)expected[i]) > 2) return NO;
    return YES;
}

static BOOL matches(NSApplication *app, const uint8_t expected[imageBytes]) {
    uint8_t actual[imageBytes];
    return raster(app.applicationIconImage, actual) && sameRaster(actual, expected);
}

static void describeMismatch(NSApplication *app, const uint8_t first[imageBytes],
                             const uint8_t second[imageBytes]) {
    uint8_t actual[imageBytes];
    if (!raster(app.applicationIconImage, actual)) return;
    unsigned toFirst = 0, toSecond = 0, maxFirst = 0;
    for (size_t i = 0; i < imageBytes; ++i) {
        unsigned difference = (unsigned)abs((int)actual[i] - (int)first[i]);
        toFirst += difference;
        if (difference > maxFirst) maxFirst = difference;
        toSecond += (unsigned)abs((int)actual[i] - (int)second[i]);
    }
    fprintf(stderr, "RGBA error from reference=%u (max channel=%u), from placeholder=%u\n",
            toFirst, maxFirst, toSecond);
}

static BOOL setPolicy(NSApplication *app, NSApplicationActivationPolicy policy) {
    return app.activationPolicy == policy || [app setActivationPolicy:policy];
}

static void pump(NSTimeInterval seconds) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static int fail(const char *reason) {
    fprintf(stderr, "FAIL: %s\n", reason);
    return 1;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return 64;
        BOOL artwork = !strcmp(argv[1], "artwork");
        if (!artwork && strcmp(argv[1], "fallback")) return 64;
        NSString *wrapper = @(argv[2]);

        if (NSApp) return fail("AppKit initialized its application before the delayed launch");
        NSRunLoop *loop = NSRunLoop.currentRunLoop;
        NSMachPort *port = [NSMachPort new];
        [loop addPort:port forMode:NSDefaultRunLoopMode];
        pump(0.7);
        if (NSApp) return fail("the runtime created an application while waiting");

        NSApplication *app = NSApplication.sharedApplication;
        if (!setPolicy(app, NSApplicationActivationPolicyAccessory) || app.active)
            return fail("cannot initialize an inactive accessory application");
        NSString *iconPath = [wrapper stringByAppendingPathComponent:@"Contents/Resources/Icon.icns"];
        if ([NSFileManager.defaultManager fileExistsAtPath:iconPath] != artwork)
            return fail("wrapper artwork does not match fixture mode");
        NSImage *expected = artwork ? [[NSImage alloc] initWithContentsOfFile:iconPath] :
                                      [NSWorkspace.sharedWorkspace iconForFile:wrapper];
        NSImage *placeholder = placeholderImage();
        if (!expected.valid || !placeholder.valid) return fail("cannot load both reference images");
        if (!artwork) {
            // Give the runtime a retry in accessory mode before the policy changes.
            pump(0.8);
        }
        if (!setPolicy(app, NSApplicationActivationPolicyRegular) || app.active)
            return fail("cannot enter regular policy while remaining inactive");

        // Reference artwork and placeholder use the same AppKit icon conversion as a repaired image.
        uint8_t correct[imageBytes], initial[imageBytes];
        app.applicationIconImage = expected;
        if (!raster(app.applicationIconImage, correct)) return fail("cannot rasterize the expected application icon");
        app.applicationIconImage = placeholder;
        if (!raster(app.applicationIconImage, initial) || sameRaster(correct, initial))
            return fail("expected artwork and placeholder must produce distinct rasters");

        if (artwork) {
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1.5];
            while (!matches(app, correct) && [deadline timeIntervalSinceNow] > 0) pump(0.05);
            if (!matches(app, correct)) {
                describeMismatch(app, correct, initial);
                return fail("artwork did not replace the placeholder after delayed initialization");
            }
        }

        app.applicationIconImage = placeholder;
        if (!matches(app, initial)) return fail("cannot reset the placeholder");
        // Verify the notification itself repairs the icon before running more queued work.
        int role = hao_app_role();
        [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidBecomeActiveNotification object:app];
        if (hao_app_role() != role) return fail("an inactive windowless process changed task role");
        if (!matches(app, correct)) {
            describeMismatch(app, correct, initial);
            return fail("activation notification did not restore the wrapper raster");
        }
        if (app.active || app.windows.count) return fail("probe activated or opened a window");
        [loop removePort:port forMode:NSDefaultRunLoopMode];
        [port invalidate];
        printf("PASS: %s wrapper artwork replaced the placeholder; app remained inactive\n", argv[1]);
        return 0;
    }
}
