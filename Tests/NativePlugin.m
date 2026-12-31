#import <Foundation/Foundation.h>
#import <Security/Security.h>

#ifndef __arm64__
#error ARM fixture only
#endif

int main(void) {
    @autoreleasepool {
        SecRequirementRef requirement = NULL;
        OSStatus status = SecRequirementCreateWithString(CFSTR("anchor apple"), kSecCSDefaultFlags, &requirement);
        if (status != errSecSuccess || !requirement) {
            fprintf(stderr, "FAIL: parse valid requirement (status %d)\n", (int)status);
            if (requirement) CFRelease(requirement);
            return 1;
        }

        CFStringRef text = NULL;
        status = SecRequirementCopyString(requirement, kSecCSDefaultFlags, &text);
        BOOL roundTrip = status == errSecSuccess && text && CFEqual(text, CFSTR("anchor apple"));
        if (text) CFRelease(text);
        CFRelease(requirement);
        if (!roundTrip) {
            fprintf(stderr, "FAIL: copy canonical requirement text (status %d)\n", (int)status);
            return 1;
        }

        requirement = NULL;
        status = SecRequirementCreateWithString(CFSTR("anchor apple and"), kSecCSDefaultFlags, &requirement);
        BOOL rejected = status == errSecCSReqInvalid && !requirement;
        if (requirement) CFRelease(requirement);
        if (!rejected) {
            fprintf(stderr, "FAIL: reject incomplete requirement (status %d)\n", (int)status);
            return 1;
        }
        puts("PASS: Security requirement parser accepted, copied and rejected expected inputs");
    }
    return 0;
}
