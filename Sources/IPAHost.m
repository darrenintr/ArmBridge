// A Catalyst scene must be created by a LaunchServices-launched Catalyst
// process. An exec of a separate helper loses that launch context. Keep the
// native bundle as NSBundle.main and enter HAO in the original process.
#import "Policy.h"

extern int hao_ipa_main(int argc, char **argv, bool no_keychain_ui);
__attribute__((used, section("__TEXT,__hao_noreexec"))) static const char marker = 1;
__attribute__((used, visibility("default"))) const char *const hao_oslog_format = "%{public}s";

static int reject(NSString *reason) {
    fprintf(stderr, "ArmBridge IPA: %s\n", reason.UTF8String);
    return EX_DATAERR;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
        NSURL *root = standardURL(bundle.bundleURL);
        NSDictionary *record = bundle.infoDictionary[@"ArmBridge"];
        if (![record isKindOfClass:NSDictionary.class] || ![record[@"Version"] isEqual:@1] ||
            ![record[@"iOS"] isEqual:@YES] || !safeExecutableName(record[@"Payload"]) ||
            ![record[@"Guest"] isKindOfClass:NSDictionary.class] || hasQuarantine(root) || !codeID(root))
            return reject(@"安裝紀錄或外層簽章無效，請從本機開發版 IPA 重新安裝。");
        NSURL *app = child(child(root, @"Contents/Resources/ArmBridgeOriginal"), record[@"Payload"]);
        if (![standardURL(app).path isEqual:app.path]) return reject(@"無效的 IPA 路徑。");
        Target *target = [[Target alloc] initWithURL:app ios:YES];
        NSError *error = nil;
        NSDictionary *guest = admit(target, NO, &error);
        if (!guest || ![guest isEqual:record[@"Guest"]] || ![guest[@"Mode"] isEqual:@"--arm-app"] ||
            [guest[@"Team"] length]) return reject(error.localizedDescription ?: @"IPA 開發副本未通過驗證。");
        NSDictionary *ids = engineIDs(child(root, @"Contents/Helpers"));
        if (!ids || ![ids isEqual:[record dictionaryWithValuesForKeys:ids.allKeys]])
            return reject(@"ArmBridge 引擎簽章已改變。");

        // Use the same signed-image checks as --arm-app. The stage-two
        // arguments always come from the verified bundle, never the caller.
        char **args = calloc(argc + 1, sizeof(char *));
        if (!args || !(args[0] = strdup(target.binary.fileSystemRepresentation))) return EX_OSERR;
        for (int i = 1; i < argc; i++) args[i] = argv[i];
        return hao_ipa_main(argc, args, [record[@"NoKeychainUI"] isEqual:@YES]);
    }
}
