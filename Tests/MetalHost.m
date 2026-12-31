#import <Foundation/Foundation.h>

extern int hao_cli_main(int argc, char **argv, char **envp);
extern int metalProbe(const char *libraryPath, BOOL offscreen, BOOL report);

static BOOL loadOffscreenBundle(const char *path) {
    NSBundle *bundle = [NSBundle bundleWithPath:@(path)];
    if (![bundle.bundleIdentifier isEqualToString:@"org.rednavi.RedNaviMTLPreflight"]) {
        fputs("FAIL: expected a RedNavi offscreen preflight bundle\n", stderr);
        return NO;
    }
    NSError *error = nil;
    if ([bundle loadAndReturnError:&error])
        return YES;
    fprintf(stderr, "FAIL: load offscreen preflight bundle: %s\n", error.description.UTF8String);
    return NO;
}

int main(int argc, char **argv, char **envp) {
    if (argc == 4 && !strcmp(argv[1], "--native")) {
        @autoreleasepool {
            if (!loadOffscreenBundle(argv[3]))
                return EXIT_FAILURE;
            return metalProbe(argv[2], YES, YES);
        }
    }

    // The standard HAO CLI re-execs this host with the guest's argv. Load
    // the host-side fixture in that second process before running guest code.
    if (argc == 4 && !strcmp(argv[2], "--rednavi-offscreen")) {
        @autoreleasepool {
            if (!loadOffscreenBundle(argv[3]))
                return EXIT_FAILURE;
            // Initialize the native driver and its lazy dependencies before
            // the translated program starts; its own buffers are allocated
            // by a second execution of the probe in the ARM64 guest.
            int status = metalProbe(argv[1], YES, NO);
            if (status != EXIT_SUCCESS)
                return status;
        }
    }
    return hao_cli_main(argc, argv, envp);
}
