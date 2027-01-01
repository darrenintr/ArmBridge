#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <mach/mach_time.h>

static const uint64_t NanosecondsPerSecond = 1000000000;
static const int PermissionDenied = 77;

static int Fail(NSString *message) {
    fprintf(stderr, "window-frames: %s\n", message.UTF8String);
    return EXIT_FAILURE;
}

static void Usage(FILE *stream) {
    fprintf(stream, "Usage: window-frames --window ID --seconds 8 "
            "[--roi x,y,width,height] [--samples]\n"
            "Measure changes in a consenting application's on-screen window. "
            "ROI uses top-left window-relative points.\n"
            "Screen Recording permission must already be granted. "
            "Output contains timing and counts only.\n");
}

static BOOL ParseNumber(const char *value, double *number) {
    char *end;
    *number = strtod(value, &end);
    return end != value && *end == '\0' && isfinite(*number);
}

static BOOL ParseROI(const char *value, CGRect *roi) {
    NSArray<NSString *> *parts = [@(value) componentsSeparatedByString:@","];
    if (parts.count != 4) return NO;
    double coordinates[4];
    for (NSUInteger index = 0; index < parts.count; index++) {
        if (!ParseNumber(parts[index].UTF8String, &coordinates[index])) return NO;
    }
    if (coordinates[0] < 0 || coordinates[1] < 0 ||
        coordinates[2] <= 0 || coordinates[3] <= 0) return NO;
    *roi = CGRectMake(coordinates[0], coordinates[1], coordinates[2], coordinates[3]);
    return YES;
}

static BOOL Fingerprint(CVPixelBufferRef buffer, CGRect region, uint64_t *value) {
    if (!buffer ||
        CVPixelBufferGetPixelFormatType(buffer) != kCVPixelFormatType_32BGRA ||
        !CGRectContainsRect(CGRectMake(0, 0, CVPixelBufferGetWidth(buffer),
                                       CVPixelBufferGetHeight(buffer)), region) ||
        CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return NO;
    }
    const uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t stride = CVPixelBufferGetBytesPerRow(buffer);
    size_t rowBytes = (size_t)region.size.width * 4;
    uint64_t hash = 14695981039346656037ULL;
    if (base != NULL) {
        for (size_t y = CGRectGetMinY(region); y < (size_t)CGRectGetMaxY(region); y++) {
            const uint8_t *row = base + y * stride + (size_t)CGRectGetMinX(region) * 4;
            size_t offset = 0;
            // Compare every BGRA pixel without retaining a copy of the frame.
            for (; offset + sizeof(uint64_t) <= rowBytes; offset += sizeof(uint64_t)) {
                uint64_t pixels;
                memcpy(&pixels, row + offset, sizeof(pixels));
                hash = (hash ^ pixels) * 1099511628211ULL;
            }
            for (; offset < rowBytes; offset++) {
                hash = (hash ^ row[offset]) * 1099511628211ULL;
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    *value = hash;
    return base != NULL;
}

@interface FrameCounter : NSObject <SCStreamOutput, SCStreamDelegate>
@property(nonatomic) CGRect pixelRegion;
@property(nonatomic) CGSize windowSize;
@property(nonatomic) NSUInteger sizeChanges;
@property(nonatomic) uint64_t lastChangeNs;
@property(nonatomic) uint64_t longestGapNs;
@property(nonatomic) uint64_t durationNs;
@property(nonatomic) uint64_t startNs;
@property(nonatomic) uint64_t previousFingerprint;
@property(nonatomic) uint64_t lastFrameNs;
@property(nonatomic) NSUInteger completeFrames;
@property(nonatomic) NSUInteger changedFrames;
@property(nonatomic) NSUInteger skippedFrames;
@property(nonatomic) NSUInteger callbackTimestamps;
@property(nonatomic, strong) NSError *error;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *samples;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, strong) dispatch_semaphore_t firstFrame;
@property(nonatomic, strong) dispatch_semaphore_t stopSignal;
@end

@implementation FrameCounter {
    mach_timebase_info_data_t _timebase;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("armbridge.window-frames", DISPATCH_QUEUE_SERIAL);
        _firstFrame = dispatch_semaphore_create(0);
        _stopSignal = dispatch_semaphore_create(0);
        mach_timebase_info(&_timebase);
    }
    return self;
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample
        ofType:(SCStreamOutputType)type {
    (void)stream;
    if (type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(sample)) return;
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, false);
    if (!attachments || CFArrayGetCount(attachments) == 0) return;
    NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(attachments, 0);
    NSNumber *status = info[SCStreamFrameInfoStatus];
    if (!status || (status.integerValue != SCFrameStatusComplete &&
                    status.integerValue != SCFrameStatusStarted)) return;

    // A resize or a Stage Manager transition changes the meaning of the ROI.
    // A captured surface may stay the same size throughout that transition.
    NSDictionary *screen = info[SCStreamFrameInfoScreenRect];
    CGRect rect;
    if ([screen isKindOfClass:NSDictionary.class] &&
        CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)screen, &rect) &&
        (fabs(rect.size.width - self.windowSize.width) > 1 ||
         fabs(rect.size.height - self.windowSize.height) > 1)) self.sizeChanges++;

    // ScreenCaptureKit's display time is mach_absolute_time in ticks.
    uint64_t ticks = [info[SCStreamFrameInfoDisplayTime] unsignedLongLongValue];
    uint64_t timestamp = ticks == 0 ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) :
        (uint64_t)((__uint128_t)ticks * _timebase.numer / _timebase.denom);
    if (self.startNs && timestamp >= self.startNs + self.durationNs) return;
    if (timestamp <= self.lastFrameNs) {
        self.skippedFrames++;
        return;
    }

    uint64_t fingerprint;
    if (!Fingerprint(CMSampleBufferGetImageBuffer(sample), self.pixelRegion, &fingerprint)) {
        self.skippedFrames++;
        return;
    }

    self.completeFrames++;
    self.lastFrameNs = timestamp;
    if (ticks == 0) self.callbackTimestamps++;
    if (self.startNs == 0) {
        self.startNs = timestamp;
        self.lastChangeNs = timestamp;
        dispatch_semaphore_signal(self.firstFrame);
    } else if (fingerprint != self.previousFingerprint) {
        self.changedFrames++;
        self.longestGapNs = MAX(self.longestGapNs, timestamp - self.lastChangeNs);
        self.lastChangeNs = timestamp;
        [self.samples addObject:@(timestamp)];
    }
    self.previousFingerprint = fingerprint;
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    (void)stream;
    dispatch_async(self.queue, ^{
        self.error = error;
        dispatch_semaphore_signal(self.firstFrame);
        dispatch_semaphore_signal(self.stopSignal);
    });
}
@end

static void PrintJSON(NSDictionary *dictionary) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:dictionary options:NSJSONWritingSortedKeys
                                                     error:NULL];
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
}

static int Run(CGWindowID windowID, double seconds, CGRect roi, BOOL includeSamples) {
    if (!CGPreflightScreenCaptureAccess()) {
        fprintf(stderr, "window-frames: Screen Recording permission is not already granted\n");
        return PermissionDenied;
    }

    // Initialize the WindowServer connection without activating the CLI.
    [NSApplication sharedApplication];
    dispatch_semaphore_t completion = dispatch_semaphore_create(0);
    __block SCWindow *window;
    __block NSError *error;
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
        completionHandler:^(SCShareableContent *content, NSError *failure) {
            error = failure;
            for (SCWindow *candidate in content.windows) {
                if (candidate.windowID == windowID) {
                    window = candidate;
                    break;
                }
            }
            dispatch_semaphore_signal(completion);
        }];
    if (dispatch_semaphore_wait(completion, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
        return Fail(@"timed out finding the window");
    }
    if (error) return Fail(error.localizedDescription);
    if (!window.owningApplication || CGRectIsEmpty(window.frame)) {
        return Fail(@"window ID is unavailable in the on-screen application window list");
    }

    SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:window];
    CGRect bounds = CGRectMake(0, 0, window.frame.size.width, window.frame.size.height);
    if (CGRectIsNull(roi)) roi = bounds;
    if (!CGRectContainsRect(bounds, roi)) return Fail(@"ROI must fit inside the window");

    SCStreamConfiguration *configuration = [SCStreamConfiguration new];
    CGFloat scale = MAX(filter.pointPixelScale, 1.0);
    configuration.width = (size_t)ceil(bounds.size.width * scale);
    configuration.height = (size_t)ceil(bounds.size.height * scale);
    configuration.scalesToFit = YES;
    configuration.preservesAspectRatio = NO;
    configuration.minimumFrameInterval = kCMTimeZero;
    configuration.pixelFormat = kCVPixelFormatType_32BGRA;
    configuration.queueDepth = 3;
    configuration.showsCursor = NO;
    configuration.ignoreShadowsSingleWindow = YES;
    configuration.ignoreGlobalClipSingleWindow = YES;
    configuration.includeChildWindows = NO;

    FrameCounter *counter = [FrameCounter new];
    counter.windowSize = bounds.size;
    counter.durationNs = (uint64_t)llround(seconds * NanosecondsPerSecond);
    CGRect surface = CGRectMake(0, 0, configuration.width, configuration.height);
    CGRect scaledROI = CGRectApplyAffineTransform(roi, CGAffineTransformMakeScale(
        surface.size.width / bounds.size.width, surface.size.height / bounds.size.height));
    counter.pixelRegion = CGRectIntersection(surface, CGRectIntegral(scaledROI));
    counter.samples = [NSMutableArray array];
    SCStream *capture = [[SCStream alloc] initWithFilter:filter configuration:configuration
                                              delegate:counter];
    if (![capture addStreamOutput:counter type:SCStreamOutputTypeScreen
               sampleHandlerQueue:counter.queue error:&error]) return Fail(error.localizedDescription);

    [capture startCaptureWithCompletionHandler:^(NSError *failure) {
        error = failure;
        dispatch_semaphore_signal(completion);
    }];
    if (dispatch_semaphore_wait(completion, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
        return Fail(@"timed out starting capture");
    }
    if (error) return Fail(error.localizedDescription);
    BOOL timedOut = dispatch_semaphore_wait(
        counter.firstFrame, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) != 0;
    if (!timedOut) {
        __block uint64_t deadline;
        dispatch_sync(counter.queue, ^{
            // Allow callbacks for frames displayed just before the end to drain.
            deadline = counter.startNs + counter.durationNs + 50 * NSEC_PER_MSEC;
        });
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (deadline > now) {
            dispatch_semaphore_wait(counter.stopSignal,
                                    dispatch_time(DISPATCH_TIME_NOW, (int64_t)(deadline - now)));
        }
    }

    [capture stopCaptureWithCompletionHandler:^(NSError *failure) {
        error = failure;
        dispatch_semaphore_signal(completion);
    }];
    if (dispatch_semaphore_wait(completion, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
        return Fail(@"timed out stopping capture");
    }

    __block int result = EXIT_SUCCESS;
    dispatch_sync(counter.queue, ^{
        if (counter.error || error) {
            result = Fail((counter.error ?: error).localizedDescription);
            return;
        }
        if (timedOut || !counter.startNs) {
            result = Fail(@"no valid window frame received");
            return;
        }
        if (counter.sizeChanges) {
            result = Fail(@"window size changed during capture; repeat at fixed size");
            return;
        }
        // Only intervals between visible changes. The first and last
        // partial intervals remain part of max_unchanged_ms.
        NSMutableArray<NSNumber *> *gaps = [NSMutableArray array];
        uint64_t previous = 0;
        NSUInteger slow = 0;
        for (NSNumber *timestamp in counter.samples) {
            if (includeSamples) PrintJSON(@{@"type": @"sample", @"uptime_ns": timestamp});
            uint64_t current = timestamp.unsignedLongLongValue;
            if (previous) {
                uint64_t gap = current - previous;
                [gaps addObject:@(gap)];
                if (gap >= 100000000) slow++;
            }
            previous = current;
        }
        [gaps sortUsingSelector:@selector(compare:)];
        PrintJSON(@{
            @"type": @"summary", @"window_id": @(windowID), @"seconds": @(seconds),
            @"window_points": @[@(bounds.size.width), @(bounds.size.height)],
            @"gap_p95_ms": gaps.count ? @(gaps[(gaps.count*95-1)/100].doubleValue/1e6) : (id)NSNull.null,
            @"gap_p99_ms": gaps.count ? @(gaps[(gaps.count*99-1)/100].doubleValue/1e6) : (id)NSNull.null,
            @"gaps_ge_100ms": @(slow),
            @"max_unchanged_ms": @(MAX(counter.longestGapNs, counter.startNs + counter.durationNs - counter.lastChangeNs) / 1e6),
            @"roi": @[@(roi.origin.x), @(roi.origin.y), @(roi.size.width), @(roi.size.height)],
            @"start_uptime_ns": @(counter.startNs),
            @"end_uptime_ns": @(counter.startNs + counter.durationNs),
            @"complete_frames": @(counter.completeFrames), @"changed_frames": @(counter.changedFrames),
            @"skipped_frames": @(counter.skippedFrames), @"callback_timestamps": @(counter.callbackTimestamps),
            @"fps": @(counter.changedFrames / seconds)
        });
    });
    return result;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2 && strcmp(argv[1], "--help") == 0) {
            Usage(stdout);
            return EXIT_SUCCESS;
        }
        CGWindowID windowID = 0;
        double seconds = 0;
        CGRect roi = CGRectNull;
        BOOL samples = NO;
        for (int index = 1; index < argc; index++) {
            const char *flag = argv[index];
            if (strcmp(flag, "--samples") == 0) {
                samples = YES;
            } else if (index + 1 >= argc) {
                Usage(stderr);
                return EXIT_FAILURE;
            } else if (strcmp(flag, "--window") == 0) {
                const char *value = argv[++index];
                if (*value == '\0' || strspn(value, "0123456789") != strlen(value)) {
                    return Fail(@"--window requires a positive numeric window ID");
                }
                unsigned long long number = strtoull(value, NULL, 10);
                if (!number || number > UINT32_MAX) return Fail(@"window ID is out of range");
                windowID = (CGWindowID)number;
            } else if (strcmp(flag, "--seconds") == 0) {
                if (!ParseNumber(argv[++index], &seconds) || seconds < 0.001 || seconds > 3600) {
                    return Fail(@"--seconds must be between 0.001 and 3600");
                }
            } else if (strcmp(flag, "--roi") == 0) {
                if (!ParseROI(argv[++index], &roi)) return Fail(@"--roi requires x,y,width,height");
            } else {
                Usage(stderr);
                return EXIT_FAILURE;
            }
        }
        if (!windowID || !seconds) {
            Usage(stderr);
            return EXIT_FAILURE;
        }
        return Run(windowID, seconds, roi, samples);
    }
}
