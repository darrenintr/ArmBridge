#import "Inspect.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 6) return 2;
        NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
        NSString *expectedRoute = [NSString stringWithUTF8String:argv[2]];
        NSString *expectedArchitecture = [NSString stringWithUTF8String:argv[3]];
        NSString *expectedIssue = [NSString stringWithUTF8String:argv[4]];
        NSString *expectedPreflight = [NSString stringWithUTF8String:argv[5]];

        Target *target = [[Target alloc] initWithURL:url];
        if (![target.summary[@"route"] isEqualToString:expectedRoute] ||
            ![target.arch isEqualToString:expectedArchitecture] ||
            (expectedIssue.length && ![target.message containsString:expectedIssue]) ||
            (!expectedIssue.length && target.message.length)) {
            NSLog(@"Unexpected inspection for %@: %@", url.path, target.summary);
            return 1;
        }

        NSDictionary *environment = guestEnvironment();
        if (![environment[@"PATH"] isEqualToString:@"/usr/bin:/bin:/usr/sbin:/sbin"] ||
            environment[@"ARM_BRIDGE_INSPECT_TEST"]) {
            NSLog(@"Unexpected guest environment");
            return 1;
        }

        if ([expectedPreflight isEqualToString:@"changed"]) {
            if (chmod(target.binary.fileSystemRepresentation, 0600)) {
                perror("chmod");
                return 1;
            }
            expectedPreflight = @"已變更";
        }
        if (![expectedPreflight isEqualToString:@"skip"]) {
            NSError *issue = checkForRun(target);
            BOOL correct = expectedPreflight.length
                ? [issue.localizedDescription containsString:expectedPreflight] : issue == nil;
            if (!correct) {
                NSLog(@"Unexpected preflight for %@: %@", url.path, issue);
                return 1;
            }
        }

        printf("%s: %s %s %s %s\n", target.name.UTF8String, target.arch.UTF8String,
               [target.summary[@"route"] UTF8String], target.minimum.UTF8String, target.bundleID.UTF8String);
        return 0;
    }
}
