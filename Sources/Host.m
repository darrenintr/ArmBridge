// Finder launches this thin entry point inside the installed app. execve
// preserves the launch PID, Apple-event delivery and the caller's arguments.
#import <AppKit/AppKit.h>
#import "Policy.h"

static int refuse(NSString *reason) {
    fprintf(stderr, "ArmBridge: %s\n", reason.UTF8String);
    if (getppid() == 1) {
        [NSApplication sharedApplication];
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"無法啟動轉譯";
        alert.informativeText = reason;
        [alert addButtonWithTitle:@"關閉"];
        [alert runModal];
    }
    return EX_UNAVAILABLE;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
        NSURL *root = standardURL(bundle.bundleURL);
        NSDictionary *receipt = bundle.infoDictionary[@"ArmBridge"];
        NSString *name = receipt[@"Payload"];
        if (![name isKindOfClass:NSString.class] || ![name isEqual:name.lastPathComponent] ||
            ![name.pathExtension.lowercaseString isEqual:@"app"] || ![receipt[@"Version"] isEqual:@1])
            return refuse(@"找不到有效的安裝紀錄。");
        NSURL *payload = child(child(root, @"Contents/Resources/ArmBridgeOriginal"), name);
        if (![standardURL(payload).path isEqual:payload.path]) return refuse(@"原始程式的路徑已被更改。");
        Target *t = [[Target alloc] initWithURL:payload];
        NSError *error = nil;
        NSDictionary *expected = receipt[@"Guest"];
        NSDictionary *actual = admit(t, [expected[@"Downloaded"] boolValue], &error);
        if (!actual || ![actual isEqual:expected]) return refuse(error.localizedDescription ?: @"原始套件的簽章已改變，請重新安裝。");
        NSURL *engine = child(root, @"Contents/Helpers/hao");
        NSDictionary *helpers = engineIDs(child(root, @"Contents/Helpers"));
        if (!helpers || ![helpers isEqual:[receipt dictionaryWithValuesForKeys:helpers.allKeys]])
            return refuse(@"轉譯引擎或支援程式已被改動，請重新安裝。");
        NSDictionary *env = guestEnvironment();
        char **args = calloc(argc + 4, sizeof(char *));
        char **vars = calloc(env.count + 1, sizeof(char *));
        if (!args || !vars) return EX_OSERR;
        args[0] = (char *)engine.fileSystemRepresentation;
        args[1] = (char *)[actual[@"Mode"] UTF8String];
        args[2] = "--";
        args[3] = (char *)t.binary.fileSystemRepresentation;
        for (int i = 1; i < argc; i++) args[3+i] = argv[i];
        NSUInteger i = 0;
        NSMutableArray *storage = [NSMutableArray array];
        for (NSString *key in env) {
            NSString *value = [NSString stringWithFormat:@"%@=%@", key, env[key]];
            [storage addObject:value];
            vars[i++] = (char *)value.UTF8String;
        }
        execve(args[0], args, vars);
        return refuse([NSString stringWithFormat:@"無法執行轉譯引擎（%s）。", strerror(errno)]);
    }
}
