// The guest must prepare block invokes before handing them to ARC.  Test
// both a stack block and __block storage before timing plain C crossings.
#import <Foundation/Foundation.h>
#include <os/lock.h>
#include <time.h>
#include <stdio.h>
#include <stdint.h>

extern id objc_retain(id);
extern void objc_release(id);
extern id objc_retainBlock(id);
extern void objc_storeStrong(id *, id);

static unsigned destroyed;
@interface Value : NSObject
@end
@implementation Value
- (void)dealloc { ++destroyed; [super dealloc]; }
@end

__attribute__((noinline)) static int exercise(unsigned rounds) {
    os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    Value *value = [Value new];
    id stored = nil;
    objc_storeStrong(&stored, value);
    objc_release(value);
    for (unsigned i = 0; i < rounds; ++i) {
        os_unfair_lock_lock(&lock);
        id object = objc_retain(stored);
        if (object != value) return 1;
        objc_release(object);
        os_unfair_lock_unlock(&lock);
    }
    objc_storeStrong(&stored, nil);
    return stored != nil;
}

int main(void) {
    @autoreleasepool {
        for (unsigned i = 0; i < 64; ++i) {
            __block unsigned result = i;
            void (^stack)(void) = ^{ result += 7; };
            id copied = objc_retainBlock(stack);
            if (!copied) return 1;
            id holder = nil;
            objc_storeStrong(&holder, copied);
            objc_release(copied);
            ((void (^)(void))holder)();
            objc_storeStrong(&holder, nil);
            if (result != i + 7 || holder) return 2;
        }
        if (exercise(64) || destroyed != 1) return 3;
        uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (exercise(200000) || destroyed != 2) return 4;
        uint64_t elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
        printf("PASS: ARC blocks, deallocation and 200000 retain/release and lock pairs us=%llu\n",
               (unsigned long long)(elapsed / 1000));
    }
}
