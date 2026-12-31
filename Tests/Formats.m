#import <Foundation/Foundation.h>
#include <ctype.h>
#ifndef __arm64__
#error ARM fixture only
#endif
int main(void) {
    @autoreleasepool {
        NSMutableString *s = [NSMutableString stringWithCapacity:10];
        const char *p = "Bridge";
        for (; *p; ++p) [s appendFormat:@"%c", toupper(*p)];
        [s appendFormat:@" %d %@ %.2f / %llu %%", -43, @"數值", 6.25, 890123456789ULL];
        [s appendFormat:@" [%d%d%d%d%d%d%d%d%d]", 0,1,2,3,4,5,6,7,8];
        if (![s isEqual:@"BRIDGE -43 數值 6.25 / 890123456789 % [012345678]"]) {
            fprintf(stderr, "FAIL: %s\n", s.UTF8String);
            return 1;
        }
        puts("PASS: NSMutableString variadic character, number, object and spilled arguments");
    }
    return 0;
}
