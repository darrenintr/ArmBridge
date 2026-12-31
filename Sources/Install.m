#import "Policy.h"
#import "DiskImage.h"
#import <mach-o/dyld.h>
#import <sys/file.h>
#import <stdio.h>
#import <CommonCrypto/CommonDigest.h>

static void report(NSDictionary *record) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:record options:NSJSONWritingSortedKeys error:nil];
    fwrite(data.bytes, 1, data.length, stdout);
    putchar('\n');
}

static int fail(NSString *why, int status) {
    fprintf(stderr, "ArmBridge: %s\n", why.UTF8String);
    return status;
}

static NSURL *toolFolder(void) {
    uint32_t n = 0;
    _NSGetExecutablePath(NULL, &n);
    NSMutableData *data = [NSMutableData dataWithLength:n];
    if (!n || _NSGetExecutablePath(data.mutableBytes, &n)) return nil;
    NSURL *url = [NSURL fileURLWithFileSystemRepresentation:data.bytes isDirectory:NO relativeToURL:nil];
    return standardURL(url).URLByDeletingLastPathComponent;
}

static BOOL isDir(NSURL *url) {
    struct stat s;
    return !lstat(url.fileSystemRepresentation, &s) && S_ISDIR(s.st_mode);
}

static NSString *identifier(NSDictionary *guest) {
    NSString *raw = [NSString stringWithFormat:@"%@/%@", guest[@"Team"], guest[@"ID"]];
    NSData *bytes = [raw dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
    return [@"dev.local.ArmBridge.app." stringByAppendingString:hexData([NSData dataWithBytes:digest length:12])];
}

static NSString *safeVersion(id text) {
    return [text isKindOfClass:NSString.class] && [text length] && [text length] < 64 ? text : @"1";
}

static BOOL copyIcon(NSURL *source, NSDictionary *info, NSURL *resources, NSError **error) {
    NSString *file = info[@"CFBundleIconFile"];
    if (![file isKindOfClass:NSString.class] || !file.length || ![file.lastPathComponent isEqual:file]) return NO;
    if (!file.pathExtension.length) file = [file stringByAppendingPathExtension:@"icns"];
    if (![file.pathExtension.lowercaseString isEqual:@"icns"]) return NO;
    NSURL *icon = child(child(source, @"Contents/Resources"), file);
    struct stat st;
    if (![standardURL(icon).path isEqual:icon.path] || lstat(icon.fileSystemRepresentation, &st) ||
        !S_ISREG(st.st_mode) || st.st_size > 16 * 1024 * 1024) return NO;
    return [NSFileManager.defaultManager copyItemAtURL:icon toURL:child(resources, @"Icon.icns") error:error];
}

static NSError *signAndCheck(NSURL *bundle) {
    NSError *error = process(@"/usr/bin/codesign", @[@"--force", @"--sign", @"-", @"--timestamp=none", bundle.path], YES);
    if (!error) error = process(@"/usr/bin/codesign", @[@"--verify", @"--deep", @"--strict", bundle.path], NO);
    return error;
}

static NSError *assemble(NSURL *wrapper, Target *source, NSURL *tools, NSDictionary *receipt);

static NSError *preflight(NSURL *tools, Target *t, NSDictionary *guest, NSDictionary *receipt) {
    NSMutableArray *args = [NSMutableArray arrayWithObject:guest[@"Mode"]];
    if ([receipt[@"NoKeychainUI"] isEqual:@YES]) [args addObject:@"--no-keychain-ui"];
    [args addObjectsFromArray:@[@"--check-only", @"--", t.binary.path]];
    return process(child(tools, @"hao").path, args, NO);
}

// Only direct helper apps signed by the same developer qualify. Work on
// isolated copies so public inspection still rejects arbitrary nested input.
// Do not recursively adapt grandchildren, XPC services or app extensions.
static NSError *prepareHelpers(NSURL *wrapper, NSURL *payload, NSURL *tools, NSDictionary *receipt) {
    NSDictionary *parent = receipt[@"Guest"];
    if (receipt[@"Embedded"] || ![parent[@"Team"] length]) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *dir = child(payload, @"Contents/Helpers");
    if (!isDir(dir) || ![standardURL(dir).path isEqual:dir.path]) return nil;
    NSError *error = nil;
    NSArray *files = [fm contentsOfDirectoryAtURL:dir includingPropertiesForKeys:nil
                                         options:NSDirectoryEnumerationSkipsHiddenFiles error:&error];
    if (!files) return error;
    for (NSURL *helper in files) {
        if (![helper.pathExtension.lowercaseString isEqual:@"app"] || !isDir(helper) ||
            ![standardURL(helper).path isEqual:helper.path]) continue;
        NSURL *scratch = child(wrapper.URLByDeletingLastPathComponent, NSUUID.UUID.UUIDString);
        NSURL *copy = child(scratch, helper.lastPathComponent);
        if (![fm createDirectoryAtURL:scratch withIntermediateDirectories:NO attributes:nil error:&error] ||
            ![fm copyItemAtURL:helper toURL:copy error:&error]) return error;
        Target *t = [[Target alloc] initWithURL:copy];
        if (t.valid && !t.native) {
            NSError *issue = nil;
            NSDictionary *guest = admit(t, [parent[@"Downloaded"] boolValue], &issue);
            if (guest && [guest[@"Team"] isEqual:parent[@"Team"]] &&
                !preflight(tools, t, guest, receipt)) {
                NSMutableDictionary *nested = [receipt mutableCopy];
                [nested addEntriesFromDictionary:@{@"Embedded":@YES, @"Payload":helper.lastPathComponent, @"Guest":guest}];
                NSURL *target = child(child(wrapper, @"Contents/Helpers/ArmBridgeApps"), helper.lastPathComponent);
                error = assemble(target, t, tools, nested);
                if (error) return error;
            } else {
                fprintf(stderr, "ArmBridge: skipped unsupported embedded helper %s\n", helper.lastPathComponent.UTF8String);
            }
        }
        if (![fm removeItemAtURL:scratch error:&error]) return error;
    }
    return nil;
}

static NSError *assemble(NSURL *wrapper, Target *source, NSURL *tools, NSDictionary *receipt) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *error = nil;
    NSURL *contents = child(wrapper, @"Contents"), *resources = child(contents, @"Resources");
    NSURL *payloadFolder = child(resources, @"ArmBridgeOriginal");
    for (NSURL *dir in @[child(contents, @"MacOS"), child(contents, @"Helpers"), payloadFolder])
        if (![fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:&error]) return error;

    // The executable and nested helpers retain their original signatures.
    NSURL *payload = child(payloadFolder, receipt[@"Payload"]);
    if (![fm copyItemAtURL:source.url toURL:payload error:&error]) return error;
    Target *installed = [[Target alloc] initWithURL:payload];
    if (![source matchesFilesOf:[[Target alloc] initWithURL:source.url]]) return problem(@"安裝期間來源已變更。");
    NSDictionary *guest = receipt[@"Guest"];
    NSDictionary *after = admit(installed, [guest[@"Downloaded"] boolValue], &error);
    if (!after || ![guest isEqual:after]) return error ?: problem(@"複製前後的程式簽章不一致。");

    for (NSString *file in @[ @"hao", @"libhao.dylib", @"libhao_identity.dylib", @"libhao_swift_compat.dylib",
                              @"ArmBridgeHost", @"HAO-LICENSE.txt", @"HAO-NOTICE.md" ]) {
        NSString *dir = [file isEqual:@"ArmBridgeHost"] ? @"MacOS" :
                        [file hasPrefix:@"HAO-"] ? @"Resources" : @"Helpers";
        if (![fm copyItemAtURL:child(tools, file) toURL:child(child(contents, dir), file) error:&error]) return error;
    }
    if ((error = prepareHelpers(wrapper, payload, tools, receipt))) return error;
    NSDictionary *pl = [NSDictionary dictionaryWithContentsOfURL:child(payload, @"Contents/Info.plist") error:&error];
    if (!pl) return error;
    NSMutableDictionary *outer = [@{
        @"CFBundleIdentifier":identifier(guest), @"CFBundleName":source.name,
        @"CFBundleDisplayName":source.name, @"CFBundleExecutable":@"ArmBridgeHost",
        @"CFBundleVersion":safeVersion(pl[@"CFBundleVersion"]),
        @"CFBundleShortVersionString":safeVersion(pl[@"CFBundleShortVersionString"]),
        @"CFBundlePackageType":@"APPL", @"LSMinimumSystemVersion":@"26.0",
        @"NSHighResolutionCapable":@YES, @"ArmBridge":receipt
    } mutableCopy];
    if (copyIcon(payload, pl, resources, &error)) outer[@"CFBundleIconFile"] = @"Icon.icns";
    if (error) return error;
    if ([pl[@"LSUIElement"] isKindOfClass:NSNumber.class]) outer[@"LSUIElement"] = pl[@"LSUIElement"];
    for (NSString *key in pl) {
        if ([key hasPrefix:@"NS"] && [key hasSuffix:@"UsageDescription"] &&
            [pl[key] isKindOfClass:NSString.class] && [guest[@"Team"] length]) outer[key] = pl[key];
    }
    // URL/document handlers are declared by the actual guest and can be
    // delivered to the same PID after exec. Avoid claiming generic files.
    if (!receipt[@"Embedded"] && [pl[@"CFBundleURLTypes"] isKindOfClass:NSArray.class] && [guest[@"Team"] length])
        outer[@"CFBundleURLTypes"] = pl[@"CFBundleURLTypes"];
    if (![outer writeToURL:child(contents, @"Info.plist") error:&error]) return error;
    return signAndCheck(wrapper);
}

static BOOL sameOwner(NSDictionary *old, NSDictionary *guest) {
    return [old[@"ID"] isEqual:guest[@"ID"]] && [old[@"Team"] isEqual:guest[@"Team"]];
}

static int installLocked(Target *source, NSURL *dest, NSURL *tools, NSMutableDictionary *receipt, BOOL automatic, NSNumber *keychainPolicy) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *final = child(dest, source.url.lastPathComponent);
    struct stat st;
    BOOL update = lstat(final.fileSystemRepresentation, &st) == 0;
    if (!update && errno != ENOENT) return fail(@"無法讀取安裝位置。", EX_CANTCREAT);
    if (update) {
        if (!S_ISDIR(st.st_mode) || st.st_uid != getuid() || [source.url.path isEqual:final.path])
            return fail(@"目的地已有其他檔案，已保留原檔。", EX_CANTCREAT);
        NSDictionary *pl = [NSDictionary dictionaryWithContentsOfURL:child(final, @"Contents/Info.plist") error:nil];
        NSDictionary *old = pl[@"ArmBridge"];
        if (![old isKindOfClass:NSDictionary.class] || ![old[@"Version"] isEqual:@1] ||
            ![old[@"Guest"] isKindOfClass:NSDictionary.class] || !sameOwner(old[@"Guest"], receipt[@"Guest"]) ||
            ![pl[@"CFBundleIdentifier"] isEqual:identifier(receipt[@"Guest"])] ||
            ![pl[@"CFBundleExecutable"] isEqual:@"ArmBridgeHost"] ||
            process(@"/usr/bin/codesign", @[@"--verify", @"--deep", @"--strict", final.path], YES))
            return fail(@"同名程式不是相符的 ArmBridge 安裝，已保留原檔。", EX_CANTCREAT);
        // Retain the user's per-app choice across same-owner updates.
        if (!keychainPolicy && [old[@"NoKeychainUI"] isEqual:@YES]) receipt[@"NoKeychainUI"] = @YES;
        if (automatic && ![receipt[@"Guest"][@"Team"] length] &&
            ![old[@"Guest"][@"CDHash"] isEqual:receipt[@"Guest"][@"CDHash"]])
            return fail(@"無法確認本機簽署更新的發行者，請手動安裝。", EX_NOPERM);
        if ([old isEqual:receipt]) {
            report(@{@"status":@"current", @"app":final.path});
            return 0;
        }
    }
    if (preflight(tools, source, receipt[@"Guest"], receipt))
        return fail(@"此 ARM 應用程式未通過轉譯引擎的相容性檢查。", EX_DATAERR);
    NSError *error = nil;
    NSURL *stage = child(dest, [@".armbridge-" stringByAppendingString:NSUUID.UUID.UUIDString]);
    if (![fm createDirectoryAtURL:stage withIntermediateDirectories:NO
                       attributes:@{NSFilePosixPermissions:@0700} error:&error])
        return fail(error.localizedDescription, EX_CANTCREAT);
    NSURL *temp = child(stage, final.lastPathComponent);
    error = assemble(temp, source, tools, receipt);
    int result = 0;
    if (error) result = fail(error.localizedDescription, automatic ? EX_TEMPFAIL : EX_DATAERR);
    else {
        struct stat now;
        BOOL changed = update && (lstat(final.fileSystemRepresentation, &now) || !sameFile(st, now));
        if (changed || renamex_np(temp.fileSystemRepresentation, final.fileSystemRepresentation,
                                  update ? RENAME_SWAP : RENAME_EXCL)) {
            result = fail(@"安裝位置在準備期間已改變或無法寫入，原檔已保留。", EX_TEMPFAIL);
        } else {
            report(@{@"status":update ? @"updated" : @"installed", @"app":final.path,
                     @"mode":receipt[@"Guest"][@"Mode"], @"architecture":source.arch});
        }
    }
    if (![fm removeItemAtURL:stage error:&error]) fprintf(stderr, "ArmBridge: %s\n", error.localizedDescription.UTF8String);
    return result;
}

static int install(Target *t, NSURL *dest, BOOL downloaded, BOOL automatic, NSNumber *keychainPolicy) {
    if (t.native) { report(t.summary); return 0; }
    NSError *error = nil;
    NSDictionary *guest = admit(t, downloaded, &error);
    if (!guest) return fail(error.localizedDescription, EX_DATAERR);
    NSURL *tools = toolFolder();
    NSMutableDictionary *receipt = [engineIDs(tools) mutableCopy];
    NSString *host = codeID(child(tools, @"ArmBridgeHost"));
    if (!receipt || !host) return fail(@"安裝工具缺少已簽署的轉譯元件。", EX_CONFIG);
    [receipt addEntriesFromDictionary:@{@"Version":@1, @"Guest":guest, @"Payload":t.url.lastPathComponent,
                                       @"Host":host, @"Layout":@2}];
    if (keychainPolicy.boolValue) receipt[@"NoKeychainUI"] = @YES;
    dest = dest.URLByStandardizingPath;
    if (![standardURL(dest).path isEqual:dest.path] || [dest.pathComponents containsObject:@"Contents"] ||
        [dest.path isEqual:t.url.path] || [dest.path hasPrefix:[t.url.path stringByAppendingString:@"/"]] ||
        [t.url.path hasPrefix:[child(dest, t.url.lastPathComponent).path stringByAppendingString:@"/"]])
        return fail(@"目的地不能是符號連結、來源套件或程式的內部目錄。", EX_CANTCREAT);
    if (![NSFileManager.defaultManager createDirectoryAtURL:dest withIntermediateDirectories:YES
                                               attributes:nil error:&error] || !isDir(dest))
        return fail(error.localizedDescription ?: @"無法建立目的地。", EX_CANTCREAT);
    int fd = open(dest.fileSystemRepresentation, O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    if (fd < 0) return fail(@"無法開啟安裝目錄。", EX_CANTCREAT);
    if (flock(fd, LOCK_EX|LOCK_NB)) { close(fd); return fail(@"另一個安裝仍在進行。", EX_TEMPFAIL); }
    int status = installLocked(t, dest, tools, receipt, automatic, keychainPolicy);
    close(fd);
    return status;
}

int main(int argc, char **argv) {
    (void)argv;
    @autoreleasepool {
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        if (argc < 3 || !([args[1] isEqual:@"inspect"] || [args[1] isEqual:@"install"])) {
            fprintf(stderr, "armbridge inspect APP|DMG\narmbridge install APP|DMG [--destination DIR] [--automatic] [--downloaded] [--expect-app NAME.app] [--no-keychain-ui|--default-keychain-ui]\n");
            return EX_USAGE;
        }
        BOOL inspect = [args[1] isEqual:@"inspect"], automatic = NO;
        BOOL downloaded = NO;
        NSString *expectedApp = nil;
        NSNumber *keychainPolicy = nil;
        NSString *path = @"~/Applications/ArmBridge";
        for (int i = 3; i < argc; i++) {
            if ([args[i] isEqual:@"--destination"] && i+1 < argc) path = args[++i];
            else if ([args[i] isEqual:@"--automatic"]) automatic = YES;
            else if (!inspect && [args[i] isEqual:@"--downloaded"]) downloaded = YES;
            else if (!inspect && !expectedApp && [args[i] isEqual:@"--expect-app"] && i+1 < argc) {
                expectedApp = args[++i];
                if (![expectedApp isEqual:expectedApp.lastPathComponent] || ![expectedApp.pathExtension.lowercaseString isEqual:@"app"])
                    return fail(@"預期的程式名稱必須為單一 .app 檔名。", EX_USAGE);
            }
            else if (!inspect && !keychainPolicy && [args[i] isEqual:@"--no-keychain-ui"]) keychainPolicy = @YES;
            else if (!inspect && !keychainPolicy && [args[i] isEqual:@"--default-keychain-ui"]) keychainPolicy = @NO;
            else return fail(@"參數無效。", EX_USAGE);
        }
        if (automatic && keychainPolicy) return fail(@"自動安裝不能更改鑰匙圈互動設定。", EX_USAGE);
        NSURL *source = [NSURL fileURLWithPath:args[2].stringByExpandingTildeInPath];
        NSURL *dest = [NSURL fileURLWithPath:path.stringByExpandingTildeInPath isDirectory:YES];
        int (^visit)(NSURL *, BOOL) = ^int(NSURL *app, BOOL quarantine) {
            if (expectedApp && ![app.lastPathComponent isEqual:expectedApp])
                return fail(@"安裝包內的程式名稱和套件說明不符。", EX_DATAERR);
            Target *t = [[Target alloc] initWithURL:app];
            if (inspect) { report(t.summary); return t.valid ? 0 : EX_DATAERR; }
            if (!t.valid) return fail(t.message, automatic ? EX_TEMPFAIL : EX_DATAERR);
            if (expectedApp && t.native)
                return fail(@"套件含有原生 Intel 版本，請使用 Homebrew 原生安裝。", EX_DATAERR);
            return install(t, dest, downloaded || quarantine, automatic, keychainPolicy);
        };
        if ([source.pathExtension.lowercaseString isEqual:@"dmg"]) {
            NSError *error = nil;
            int result = withDiskImage(source, visit, &error);
            return error ? fail(error.localizedDescription, EX_DATAERR) : result;
        }
        return visit(source, hasQuarantine(source));
    }
}
