#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <dlfcn.h>
#include <mach-o/loader.h>

#ifndef __arm64__
#error ARM fixture only
#endif

// CFBundle hands these entry points to native clients. A non-NULL
// pointer into an ARM slice still breaks those clients. Don't call it.
static BOOL checkFactory(NSString *path, CFStringRef factory) {
    NSURL *url = [NSURL fileURLWithPath:path isDirectory:YES];
    CFBundleRef bundle = CFBundleCreate(NULL, (__bridge CFURLRef)url);
    if (!bundle) return NO;
    BOOL ok = YES;
    for (int pass = 0; pass < 2 && ok; ++pass) {
        if (!CFBundleLoadExecutable(bundle)) { ok = NO; break; }
        void *fn = CFBundleGetFunctionPointerForName(bundle, factory);
        Dl_info info = {0};
        ok = fn && dladdr(fn, &info) && info.dli_fbase &&
             ((const struct mach_header_64 *)info.dli_fbase)->cputype == CPU_TYPE_X86_64;
        CFBundleUnloadExecutable(bundle);
    }
    CFRelease(bundle);
    return ok;
}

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
        if (!checkFactory(@"/System/Library/Components/CoreAudio.component", CFSTR("AUHALFactory")) ||
            !checkFactory(@"/System/Library/Extensions/IOHIDFamily.kext/Contents/PlugIns/IOHIDLib.plugin",
                          CFSTR("IOHIDLibFactory"))) {
            fprintf(stderr, "FAIL: CFBundle did not return native system plug-in factories\n");
            return 1;
        }
        puts("PASS: CFBundle returned native CoreAudio and HID factories on both opens");
    }
    return 0;
}
