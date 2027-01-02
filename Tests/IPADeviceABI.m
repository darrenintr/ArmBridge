// Exercise actual device imports that differ from Intel register or
// structure-return conventions. Keep these independent of the host code.
#import <UIKit/UIKit.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreText/CoreText.h>
#import <SceneKit/SceneKit.h>
#import <Vision/Vision.h>
#import <AVFoundation/AVFoundation.h>

#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "device ABI failed at %d: %s\n", __LINE__, #expr); exit(22); } } while (0)

void ipaDeviceABI(void) {
    extern void ipaFloat16(void);
    ipaFloat16();
    NSDirectionalEdgeInsets d = NSDirectionalEdgeInsetsMake(-2, 3.5, 4, 5);
    NSDirectionalEdgeInsets r = NSDirectionalEdgeInsetsFromString(NSStringFromDirectionalEdgeInsets(d));
    CHECK(r.top == -2 && r.leading == 3.5 && r.bottom == 4 && r.trailing == 5);
    UIEdgeInsets i = UIEdgeInsetsFromString(NSStringFromUIEdgeInsets(UIEdgeInsetsMake(2, 3, 4, 5)));
    CHECK(i.top == 2 && i.left == 3 && i.bottom == 4 && i.right == 5);

    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(32, 27)];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        UIRectClip(CGRectMake(3, 4, 15, 9));
        CHECK(CGRectEqualToRect(CGContextGetClipBoundingBox(ctx.CGContext), CGRectMake(3, 4, 15, 9)));
        [UIColor.redColor setFill];
        UIRectFill(CGRectMake(0, 0, 20, 20));
    }];
    CHECK(image.CGImage && image.size.width == 32);
    CGAffineTransform transform = CGAffineTransformMake(1, 2, 3, 4, 5, 6);
    CHECK(CGAffineTransformEqualToTransform(CGAffineTransformFromString(NSStringFromCGAffineTransform(transform)), transform));
    // Core Text keeps the linear part of the matrix, without translation.
    transform.tx = transform.ty = 0;
    CTFontRef font = CTFontCreateWithName(CFSTR("Helvetica"), 12, &transform);
    CHECK(font && CGAffineTransformEqualToTransform(CTFontGetMatrix(font), transform));
    CFRelease(font);

    CMTime epoch = CMTimeMakeWithEpoch(120, 60, 9);
    CHECK(epoch.value == 120 && epoch.timescale == 60 && epoch.epoch == 9);
    CMTimeRange source = CMTimeRangeMake(kCMTimeZero, CMTimeMake(3, 1));
    CMTimeRange target = CMTimeRangeMake(kCMTimeZero, CMTimeMake(6, 1));
    CHECK(CMTimeRangeContainsTimeRange(target, source));
    CHECK(!CMTimeRangeContainsTimeRange(source, target));
    CHECK(CMTimeGetSeconds(CMTimeMapDurationFromRangeToRange(CMTimeMake(1, 1), source, target)) == 2);
    CMTimeMapping mapping = CMTimeMappingMakeEmpty(target);
    CHECK(CMTimeGetSeconds(mapping.target.duration) == 6);
    AVCaptionDimension x = AVCaptionDimensionMake(12.5, AVCaptionUnitsTypeCells);
    AVCaptionDimension y = AVCaptionDimensionMake(4.5, AVCaptionUnitsTypeCells);
    AVCaptionSize size = AVCaptionSizeMake(x, y);
    CHECK(size.width.value == 12.5 && size.height.value == 4.5);

    CGRect roi = CGRectMake(.25, .25, .5, .5), rect = CGRectMake(0, .25, .5, .25);
    CGRect pixels = VNImageRectForNormalizedRectUsingRegionOfInterest(rect, 200, 100, roi);
    CHECK(CGRectEqualToRect(pixels, CGRectMake(50, 37.5, 50, 12.5)));
    CHECK(CGRectEqualToRect(VNNormalizedRectForImageRectUsingRegionOfInterest(pixels, 200, 100, roi), rect));

    _Static_assert(sizeof(SCNMatrix4) == 16 * sizeof(float), "device SceneKit requires floats");
    SCNMatrix4 rotation = SCNMatrix4MakeRotation(0, 1, 0, 0);
    CHECK(SCNMatrix4IsIdentity(rotation));
    SCNMatrix4 scaled = SCNMatrix4Scale(rotation, 2, 4, 8);
    CHECK(scaled.m11 == 2 && scaled.m22 == 4 && scaled.m33 == 8);
    SCNMatrix4 inv = SCNMatrix4Invert(scaled);
    SCNMatrix4 product = SCNMatrix4Mult(scaled, inv);
    // Native Catalyst inversion also rounds. Check every component.
    float values[16];
    memcpy(values, &product, sizeof values);
    for (int index = 0; index < 16; ++index)
        CHECK(fabsf(values[index] - (index % 5 == 0 ? 1.f : 0.f)) < 1e-5f);
    CHECK(SCNVector3EqualToVector3(SCNVector3Make(1, 2, 3), SCNVector3Make(1, 2, 3)));
}
