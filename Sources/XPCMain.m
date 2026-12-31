// launchd starts the installed application service. Preserve the service PID
// and bootstrap context, and enter only its sealed local ARM executable.
#import "XPC.h"
int main(void) {
    @autoreleasepool {
        NSURL *service = standardURL(NSBundle.mainBundle.bundleURL);
        NSURL *directory = service.URLByDeletingLastPathComponent;
        NSURL *contents = directory.URLByDeletingLastPathComponent;
        NSURL *app = contents.URLByDeletingLastPathComponent;
        if (![directory.lastPathComponent isEqual:@"XPCServices"] ||
            ![contents.lastPathComponent isEqual:@"Contents"] ||
            ![app.pathExtension isEqual:@"app"] || !codeID(app)) return EX_NOPERM;
        NSURL *dev = app;
        NSURL *originals = dev.URLByDeletingLastPathComponent;
        if (![originals.lastPathComponent isEqual:@"ArmBridgeOriginal"] ||
            ![originals.URLByDeletingLastPathComponent.lastPathComponent isEqual:@"Resources"]) return EX_NOPERM;
        contents = originals.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent;
        NSDictionary *outer = [NSDictionary dictionaryWithContentsOfURL:child(contents, @"Info.plist") error:nil];
        NSDictionary *receipt = outer[@"ArmBridge"];
        NSString *name = receipt[@"Payload"];
        if (!safeExecutableName(name) || ![name.pathExtension isEqual:@"app"] ||
            ![receipt[@"Guest"][@"Mode"] isEqual:@"--arm-app"]) return EX_NOPERM;
        NSURL *payload = child(child(contents, @"Resources/ArmBridgeOriginal"), name);
        if (![dev.lastPathComponent isEqual:[@"Development-" stringByAppendingString:name]] ||
            ![codeID(dev) isEqual:receipt[@"DevelopmentXPC"][@"CDHash"]] ||
            [receipt[@"Guest"][@"Downloaded"] boolValue] || [receipt[@"Guest"][@"Team"] length]) return EX_NOPERM;
        NSURL *guest = child(child(payload, @"Contents/XPCServices"), service.lastPathComponent);
        NSURL *helpers = child(contents, @"Helpers");
        BOOL native = NO;
        NSDictionary *info = serviceInfo(guest, receipt[@"Guest"], &native);
        NSDictionary *ids = engineIDs(helpers);
        if (native || !info || !ids || ![ids isEqual:[receipt dictionaryWithValuesForKeys:ids.allKeys]] ||
            ![info[@"CFBundleIdentifier"] isEqual:NSBundle.mainBundle.bundleIdentifier] ||
            ![codeID(payload) isEqual:receipt[@"Guest"][@"CDHash"]] ||
            ![codeID(guest) isEqual:NSBundle.mainBundle.infoDictionary[@"ArmBridgeService"]]) return EX_NOPERM;
        NSURL *binary = child(child(guest, @"Contents/MacOS"), info[@"CFBundleExecutable"]);
        NSURL *engine = child(helpers, @"hao");
        char *args[] = {(char *)engine.fileSystemRepresentation, "--arm-app", "--", (char *)binary.fileSystemRepresentation, NULL};
        NSDictionary *env = guestEnvironment();
        char **vars = calloc(env.count + 1, sizeof(char *));
        if (!vars) return EX_OSERR;
        NSUInteger i = 0;
        for (NSString *key in env) {
            vars[i++] = strdup([NSString stringWithFormat:@"%@=%@", key, env[key]].UTF8String);
            if (!vars[i-1]) return EX_OSERR;
        }
        execve(args[0], args, vars);
        return EX_UNAVAILABLE;
    }
}
