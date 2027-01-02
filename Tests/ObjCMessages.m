#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <time.h>

@interface MessageSample : NSObject
- (NSUInteger)length;
- (NSUInteger)secondLength;
@end

@implementation MessageSample
- (NSUInteger)length { return [super self] == self ? 11 : 0; }
- (NSUInteger)secondLength { return 13; }
@end

// Call one send site with a native receiver, a guest override and nil.
static __attribute__((noinline)) NSUInteger readLength(id value)
{
    return [value length];
}

static __attribute__((noinline)) int rangeFailure(NSString *value)
{
    @try {
        return [value characterAtIndex:100];
    } @catch (NSException *e) {
        return e.name.length > 0 ? -1 : -2;
    }
}

int main(void)
{
    @autoreleasepool {
        NSString *s = @"SwiftUI";
        MessageSample *sample = [MessageSample new];
        if (readLength(nil) != 0 || readLength(s) != 7 || readLength(sample) != 11) return 1;
        Method first = class_getInstanceMethod([MessageSample class], @selector(length));
        Method second = class_getInstanceMethod([MessageSample class], @selector(secondLength));
        method_exchangeImplementations(first, second);
        if (readLength(sample) != 13 || readLength(s) != 7) return 2;
        method_exchangeImplementations(first, second);
        if (rangeFailure(s) != -1 || readLength(sample) != 11 || readLength(nil) != 0) return 3;

        // The block follows a two-register NSRange and the options. Check
        // both first dispatch and a reused method record with a fresh capture.
        for (NSUInteger i = 1; i <= 3; i++) {
            __block NSUInteger seen = 0;
            [s enumerateSubstringsInRange:NSMakeRange(0, s.length)
                                  options:NSStringEnumerationByComposedCharacterSequences
                               usingBlock:^(NSString *part, NSRange range, NSRange enclosing, BOOL *stop) {
                if (range.location * i != seen || !NSEqualRanges(range, enclosing) || part.length != 1) {
                    *stop = YES;
                    return;
                }
                seen += part.length * i;
            }];
            if (seen != 7 * i) return 5;
        }

        // A block may be self, even when a previously seen -copy has
        // no explicit argument registers. Vary the capture on each hit.
        for (NSInteger i = 1; i <= 4; ++i) {
            __unsafe_unretained NSInteger (^stack)(NSInteger) = ^NSInteger(NSInteger x) { return i + x; };
            NSInteger (^copy)(NSInteger) = [stack copy];
            if (copy(7) != i + 7) return 6;
            NSNumber *value = [NSNumber numberWithInteger:-i];
            if (value.charValue != -i || value.shortValue != -i || !value.boolValue) return 7;
        }

        uint64_t start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
        NSUInteger sum = 0;
        for (int i = 0; i < 100000; ++i)
            sum += readLength(s) + readLength(sample) + readLength(nil);
        uint64_t took = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start;
        if (sum != 1800000) return 4;
        printf("PASS: ObjC messages, guest and super, nil, changed IMP and native exception ns=%llu\n", (unsigned long long)took);
    }
    return 0;
}
