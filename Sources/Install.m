#import "XPC.h"
#import "Dock.h"
#import "DiskImage.h"
#import "Archive.h"
#import "IPA.h"
#import <mach-o/dyld.h>
#import <sys/file.h>
#import <stdio.h>
#import <CommonCrypto/CommonDigest.h>

static BOOL silentInstall;
static void report(NSDictionary *record) {
    if (silentInstall) return;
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
    if ([guest[@"Platform"] isEqual:@"iOS"]) raw = [@"iOS/" stringByAppendingString:raw];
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

static NSError *prepareIPA(NSURL *payload, NSURL *resources, NSDictionary *info, NSMutableDictionary *outer) {
    // UIKit and SwiftUI resolve assets through the LaunchServices bundle,
    // while the signed guest remains independently verifiable by HAO.
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *error = nil;
    NSArray *items = [fm contentsOfDirectoryAtURL:payload includingPropertiesForKeys:nil options:0 error:&error];
    if (!items) return error;
    NSSet *privateItems = [NSSet setWithArray:@[@"Info.plist", @"Frameworks", @"_CodeSignature",
                                                 info[@"CFBundleExecutable"]]];
    NSSet *companions = [NSSet setWithArray:@[@"plugins", @"extensions", @"watch", @"appclips"]];
    for (NSURL *item in items) {
        if ([privateItems containsObject:item.lastPathComponent] || [item.pathExtension isEqual:@"dylib"] ||
            [companions containsObject:item.lastPathComponent.lowercaseString]) continue;
        if (![fm copyItemAtURL:item toURL:child(resources, item.lastPathComponent) error:&error]) return error;
    }
    // A packaged app can use a generic build target as its directory name.
    // The display name is metadata only. Never use it as a destination path.
    for (NSString *key in @[@"CFBundleDisplayName", @"CFBundleName"]) {
        NSString *title = info[key];
        if ([title isKindOfClass:NSString.class] && title.length && title.length <= 255 &&
            [title rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound) {
            outer[@"CFBundleDisplayName"] = title;
            outer[@"CFBundleName"] = title;
            break;
        }
    }
    // Never import arbitrary launch settings, URL handlers or entitlements.
    for (NSString *key in @[@"UIApplicationSceneManifest", @"UIMainStoryboardFile", @"UIMainStoryboardFile~ipad",
                             @"UILaunchStoryboardName", @"UILaunchScreen", @"UIAppFonts", @"UIUserInterfaceStyle",
                             @"UISupportedInterfaceOrientations", @"UISupportedInterfaceOrientations~ipad",
                             @"BGTaskSchedulerPermittedIdentifiers", @"CFBundleDevelopmentRegion", @"CFBundleLocalizations"]) {
        if (info[key]) outer[key] = info[key];
    }
    // Catalyst creates an iPad scene even for phone-only binaries. Use
    // that build's phone-specific storyboard and orientation overrides.
    NSArray *families = info[@"UIDeviceFamily"];
    BOOL phoneOnly = [families containsObject:@1] && ![families containsObject:@2];
    if (phoneOnly) {
        for (NSString *key in @[@"UIMainStoryboardFile", @"UILaunchStoryboardName",
                                 @"UISupportedInterfaceOrientations"]) {
            id phone = info[[key stringByAppendingString:@"~iphone"]] ?: info[key];
            if (!phone) continue;
            outer[key] = phone;
            [outer removeObjectForKey:[key stringByAppendingString:@"~ipad"]];
        }
    }
    outer[@"UIDeviceFamily"] = @[@2];
    if ([info[@"NSSupportsLiveActivities"] isEqual:@YES]) outer[@"NSSupportsLiveActivities"] = @YES;
    for (NSString *key in @[phoneOnly ? @"CFBundleIcons~iphone" : @"CFBundleIcons~ipad", @"CFBundleIcons"]) {
        NSDictionary *icons = info[key];
        if (![icons isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *primary = icons[@"CFBundlePrimaryIcon"];
        if (![primary isKindOfClass:NSDictionary.class]) continue;
        NSString *name = primary[@"CFBundleIconName"];
        if (safeExecutableName(name)) {
            outer[@"CFBundleIconName"] = name;
            break;
        }
    }
    outer[@"CFBundleSupportedPlatforms"] = @[@"MacOSX"];
    outer[@"DTPlatformName"] = @"macosx";
    outer[@"LSEnvironment"] = @{@"OBJC_DISABLE_TAG_OBFUSCATION":@"YES"};
    return nil;
}

static NSError *prepareServices(NSURL *payload, NSURL *tools, NSMutableDictionary *receipt) {
    if (receipt[@"Embedded"]) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *dir = child(payload, @"Contents/XPCServices");
    if (!isDir(dir) || ![standardURL(dir).path isEqual:dir.path]) return nil;
    NSError *error = nil;
    NSArray *files = [fm contentsOfDirectoryAtURL:dir includingPropertiesForKeys:nil
                                         options:NSDirectoryEnumerationSkipsHiddenFiles error:&error];
    if (!files) return error;
    NSMutableSet *identifiers = [NSMutableSet set];
    NSURL *development = nil;
    NSDictionary *owner = receipt[@"Guest"];
    unsigned flags = [signingInfo(payload)[(__bridge id)kSecCodeInfoFlags] unsignedIntValue];
    BOOL local = (flags & 2) && ![owner[@"Team"] length] && ![owner[@"Downloaded"] boolValue] &&
                 [owner[@"Mode"] isEqual:@"--arm-app"];
    for (NSURL *service in files) {
        if (![service.pathExtension isEqual:@"xpc"] || !isDir(service)) continue;
        BOOL native = NO;
        NSDictionary *info = serviceInfo(service, receipt[@"Guest"], &native);
        if (!info) {
            fprintf(stderr, "ArmBridge: skipped unsupported XPC service %s\n", service.lastPathComponent.UTF8String);
            continue;
        }
        NSString *identifier = info[@"CFBundleIdentifier"];
        if ([identifiers containsObject:identifier]) return problem(@"重複的 XPC 服務識別碼。");
        [identifiers addObject:identifier];
        // launchd discovers native services in the intact guest bundle.
        if (native || !local) continue;
        NSURL *binary = child(child(service, @"Contents/MacOS"), info[@"CFBundleExecutable"]);
        if (process(child(tools, @"hao").path, @[@"--arm-app", @"--check-only", @"--", binary.path], YES)) continue;
        if (!development) {
            NSString *filename = [@"Development-" stringByAppendingString:payload.lastPathComponent];
            development = child(payload.URLByDeletingLastPathComponent, filename);
            if (![fm copyItemAtURL:payload toURL:development error:&error]) return error;
        }
        // Only edit our own temporary duplicate of a local ad-hoc build.
        NSURL *target = child(child(development, @"Contents/XPCServices"), service.lastPathComponent);
        if (![standardURL(target).path isEqual:target.path] || ![fm removeItemAtURL:target error:&error])
            return error ?: problem(@"XPC 服務路徑錯誤。");
        NSURL *macos = child(target, @"Contents/MacOS");
        NSDictionary *metadata = @{@"CFBundleIdentifier":identifier, @"CFBundleExecutable":@"ArmBridgeXPC",
            @"CFBundleName":@"ArmBridgeXPC", @"CFBundleVersion":@"1", @"CFBundlePackageType":@"XPC!",
            @"XPCService":info[@"XPCService"], @"ArmBridgeService":codeID(service)};
        if (![fm createDirectoryAtURL:macos withIntermediateDirectories:YES attributes:nil error:&error] ||
            ![fm copyItemAtURL:child(tools, @"ArmBridgeXPC") toURL:child(macos, @"ArmBridgeXPC") error:&error] ||
            ![metadata writeToURL:child(target, @"Contents/Info.plist") error:&error]) return error;
        if ((error = signAndCheck(target))) return error;
    }
    if (development) {
        if ((error = signAndCheck(development))) return error;
        NSDictionary *guest = admit([[Target alloc] initWithURL:development], NO, &error);
        if (!guest || ![guest[@"Mode"] isEqual:@"--arm-app"] || ![guest[@"ID"] isEqual:owner[@"ID"]])
            return error ?: problem(@"本機 XPC 開發副本驗證失敗。");
        receipt[@"DevelopmentXPC"] = guest;
    }
    return nil;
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
    Target *installed = [[Target alloc] initWithURL:payload ios:source.ios];
    if (![source matchesFilesOf:[[Target alloc] initWithURL:source.url ios:source.ios]]) return problem(@"安裝期間來源已變更。");
    NSDictionary *guest = receipt[@"Guest"];
    NSDictionary *after = admit(installed, [guest[@"Downloaded"] boolValue], &error);
    if (!after || ![guest isEqual:after]) return error ?: problem(@"複製前後的程式簽章不一致。");

    for (NSString *file in @[ @"hao", @"libhao.dylib", @"libhao_identity.dylib", @"libhao_swift_compat.dylib",
                              @"ArmBridgeHost", @"HAO-LICENSE.txt", @"HAO-NOTICE.md" ]) {
        NSString *dir = [file isEqual:@"ArmBridgeHost"] ? @"MacOS" :
                        [file hasPrefix:@"HAO-"] ? @"Resources" : @"Helpers";
        NSString *tool = source.ios && [file isEqual:@"ArmBridgeHost"] ? @"ArmBridgeIPA" : file;
        if (![fm copyItemAtURL:child(tools, tool) toURL:child(child(contents, dir), file) error:&error]) return error;
    }
    NSMutableDictionary *generated = [receipt mutableCopy];
    if (!source.ios && (error = prepareServices(payload, tools, generated))) return error;
    if (!source.ios && (error = prepareHelpers(wrapper, payload, tools, receipt))) return error;
    NSDictionary *pl = [NSDictionary dictionaryWithContentsOfURL:child(payload, source.ios ? @"Info.plist" : @"Contents/Info.plist") error:&error];
    if (!pl) return error;
    NSMutableDictionary *outer = [@{
        @"CFBundleIdentifier":identifier(guest), @"CFBundleName":source.name,
        @"CFBundleDisplayName":source.name, @"CFBundleExecutable":@"ArmBridgeHost",
        @"CFBundleVersion":safeVersion(pl[@"CFBundleVersion"]),
        @"CFBundleShortVersionString":safeVersion(pl[@"CFBundleShortVersionString"]),
        @"CFBundlePackageType":@"APPL", @"LSMinimumSystemVersion":@"26.0",
        @"NSHighResolutionCapable":@YES, @"ArmBridge":generated
    } mutableCopy];
    if (source.ios) {
        if ((error = prepareIPA(payload, resources, pl, outer))) return error;
    } else if (copyIcon(payload, pl, resources, &error)) outer[@"CFBundleIconFile"] = @"Icon.icns";
    if (error) return error;
    if (!source.ios && [pl[@"LSUIElement"] isKindOfClass:NSNumber.class]) outer[@"LSUIElement"] = pl[@"LSUIElement"];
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

// Only final, published apps can become Dock targets. A concurrent change
// to the Dock must not turn a successful installation into a failure.
static void updateDock(NSURL *wrapper, NSURL *source) {
    if (silentInstall) return;
    NSError *error = repairInstalledDock(wrapper, source);
    if (error) fprintf(stderr, "ArmBridge: Dock: %s\n", error.localizedDescription.UTF8String);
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
        NSMutableDictionary *prior = [old mutableCopy];
        [prior removeObjectForKey:@"DevelopmentXPC"];
        if ([prior isEqual:receipt]) {
            updateDock(final, source.url);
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
    if (!result) updateDock(final, source.url);
    return result;
}

static int install(Target *t, NSURL *dest, BOOL downloaded, BOOL automatic, NSNumber *keychainPolicy) {
    if (t.native) { report(t.summary); return 0; }
    NSError *error = nil;
    NSDictionary *guest = admit(t, downloaded, &error);
    if (!guest) return fail(error.localizedDescription, EX_DATAERR);
    NSURL *tools = toolFolder();
    NSMutableDictionary *receipt = [engineIDs(tools) mutableCopy];
    NSString *host = codeID(child(tools, t.ios ? @"ArmBridgeIPA" : @"ArmBridgeHost"));
    if (!receipt || !host) return fail(@"安裝工具缺少已簽署的轉譯元件。", EX_CONFIG);
    [receipt addEntriesFromDictionary:@{@"Version":@1, @"Guest":guest, @"Payload":t.url.lastPathComponent,
                                       @"Host":host, @"Layout":@3}];
    if (t.ios) {
        receipt[@"iOS"] = @YES;
        receipt[@"Layout"] = @4;
    }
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

// Same-directory exchange keeps the launch path and the original inode.
// Never edit the input, delete an existing backup, or write through a link.
static int integrate(NSURL *path, BOOL restore, BOOL automatic) {
    NSURL *app = path.URLByStandardizingPath, *parent = app.URLByDeletingLastPathComponent;
    struct stat before, owner;
    if (!getuid() || getuid() != geteuid() || ![app.pathExtension.lowercaseString isEqual:@"app"] ||
        ![standardURL(app).path isEqual:app.path] || [app.pathComponents containsObject:@"Contents"] ||
        lstat(app.fileSystemRepresentation, &before) || before.st_uid != getuid() || !S_ISDIR(before.st_mode) ||
        lstat(parent.fileSystemRepresentation, &owner) || owner.st_uid != getuid() || (owner.st_mode & 0022))
        return fail(@"只接受保存在自己私人目錄的應用程式。", EX_NOPERM);
    int lock = open(parent.fileSystemRepresentation, directoryFlags);
    if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB)) {
        if (lock >= 0) close(lock);
        return fail(@"目錄正在使用中。", EX_TEMPFAIL);
    }
    @try {
        NSString *leaf = app.lastPathComponent;
        NSData *data = [leaf dataUsingEncoding:NSUTF8StringEncoding];
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
        NSString *key = hexData([NSData dataWithBytes:digest length:16]);
        NSURL *backup = child(parent, [@".armbridge-saved-" stringByAppendingString:key]);
        NSURL *saved = child(backup, leaf);
        Target *current = [[Target alloc] initWithURL:app];
        if (!current.valid) return fail(current.message, automatic ? EX_TEMPFAIL : EX_DATAERR);
        if (current.native && !restore) {
            NSDictionary *pl = [NSDictionary dictionaryWithContentsOfURL:child(app, @"Contents/Info.plist") error:nil];
            if ([pl[@"CFBundleExecutable"] isEqual:@"ArmBridgeHost"] && [pl[@"ArmBridge"] isKindOfClass:NSDictionary.class])
                updateDock(app, nil);
            report(current.summary);
            return 0;
        }
        if (restore && !current.native) return fail(@"目前已是 ARM 原件。", EX_USAGE);
        struct stat directory;
        BOOL exists = lstat(backup.fileSystemRepresentation, &directory) == 0;
        if (!exists && errno != ENOENT) return fail(@"無法檢查原件目錄。", EX_CANTCREAT);
        if (exists) {
            if (!S_ISDIR(directory.st_mode) || directory.st_uid != getuid() || (directory.st_mode & 0077))
                return fail(@"原件目錄不安全。", EX_NOPERM);
            if (automatic) {
                report(@{@"status":@"preserved", @"app":app.path});
                return 0;
            }
        } else {
            if (restore) return fail(@"找不到這個安裝位置的原件。", EX_NOINPUT);
            if (mkdir(backup.fileSystemRepresentation, 0700)) return fail(@"無法保留原件。", EX_CANTCREAT);
            silentInstall = YES;
            int status = install(current, backup, hasQuarantine(app), automatic, nil);
            silentInstall = NO;
            if (status) { rmdir(backup.fileSystemRepresentation); return status; }
        }
        NSURL *wrapped = restore ? app : saved, *original = restore ? saved : app;
        NSDictionary *metadata = [NSDictionary dictionaryWithContentsOfURL:child(wrapped, @"Contents/Info.plist") error:nil];
        NSDictionary *receipt = metadata[@"ArmBridge"];
        struct stat other, now;
        if (![receipt isKindOfClass:NSDictionary.class] || ![receipt[@"Guest"] isKindOfClass:NSDictionary.class] ||
            ![metadata[@"CFBundleExecutable"] isEqual:@"ArmBridgeHost"] || ![receipt[@"Payload"] isEqual:leaf] ||
            ![standardURL(saved).path isEqual:saved.path] || lstat(saved.fileSystemRepresentation, &other) ||
            other.st_uid != getuid() || !S_ISDIR(other.st_mode) ||
            process(@"/usr/bin/codesign", @[@"--verify", @"--strict", @"--deep", wrapped.path], YES))
            return fail(@"無法驗證相容版或保留的原件。", EX_DATAERR);
        NSError *error = nil;
        NSDictionary *guest = admit([[Target alloc] initWithURL:original],
                                     [receipt[@"Guest"][@"Downloaded"] boolValue], &error);
        if (!guest || !sameOwner(guest, receipt[@"Guest"]) ||
            (!restore && ![guest isEqual:receipt[@"Guest"]]) ||
            ![metadata[@"CFBundleIdentifier"] isEqual:identifier(guest)] ||
            lstat(app.fileSystemRepresentation, &now) || !sameFile(before, now) ||
            lstat(saved.fileSystemRepresentation, &now) || !sameFile(other, now) ||
            renamex_np(saved.fileSystemRepresentation, app.fileSystemRepresentation, RENAME_SWAP))
            return fail(error.localizedDescription ?: @"原件或安裝位置已改變，未作交換。", EX_DATAERR);
        if (!restore) updateDock(app, saved);
        report(@{@"status":restore ? @"restored" : @"integrated", @"app":app.path, @"saved":saved.path});
        return 0;
    } @finally { close(lock); }
}

int main(int argc, char **argv) {
    (void)argv;
    @autoreleasepool {
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        if (argc >= 3 && [args[1] isEqual:@"fix-dock"]) {
            if (argc > 4 || (argc == 4 && ![args[3] isEqual:@"--dry-run"])) return EX_USAGE;
            NSUInteger count = 0;
            NSError *error = repairDock([NSURL fileURLWithPath:args[2].stringByExpandingTildeInPath], argc == 3, &count);
            if (error) return fail(error.localizedDescription, EX_DATAERR);
            report(@{@"status": argc == 3 ? @"checked" : @"dry-run", @"matchingPins":@(count)});
            return 0;
        }
        if (argc >= 3 && ([args[1] isEqual:@"integrate"] || [args[1] isEqual:@"restore"])) {
            BOOL restore = [args[1] isEqual:@"restore"];
            if (argc != 3 && (restore || argc != 4 || ![args[3] isEqual:@"--automatic"])) return EX_USAGE;
            return integrate([NSURL fileURLWithPath:args[2].stringByExpandingTildeInPath], restore, argc == 4);
        }
        BOOL launch = argc >= 3 && [args[1] isEqual:@"open"];
        if (argc < 3 || !(launch || [args[1] isEqual:@"inspect"] || [args[1] isEqual:@"install"])) {
            fprintf(stderr, "armbridge fix-dock APP [--dry-run]\narmbridge integrate|restore APP\narmbridge open APP|DMG|ZIP|IPA [--destination DIR]\narmbridge inspect APP|DMG|ZIP|IPA\narmbridge install APP|DMG|ZIP|IPA [--destination DIR] [--automatic] [--downloaded] [--expect-app NAME.app] [--no-keychain-ui|--default-keychain-ui]\n");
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
        if (automatic && launch) return fail(@"背景安裝不會啟動程式。", EX_USAGE);
        if (automatic && keychainPolicy) return fail(@"自動安裝不能更改鑰匙圈互動設定。", EX_USAGE);
        NSURL *source = [NSURL fileURLWithPath:args[2].stringByExpandingTildeInPath];
        BOOL ipa = [source.pathExtension.lowercaseString isEqual:@"ipa"];
        NSURL *dest = [NSURL fileURLWithPath:path.stringByExpandingTildeInPath isDirectory:YES];
        int (^visit)(NSURL *, BOOL) = ^int(NSURL *app, BOOL quarantine) {
            if (expectedApp && ![app.lastPathComponent isEqual:expectedApp])
                return fail(@"安裝包內的程式名稱和套件說明不符。", EX_DATAERR);
            Target *t = [[Target alloc] initWithURL:app ios:ipa];
            if (ipa && t.valid) {
                if (downloaded || quarantine || hasQuarantine(app) || hasQuarantine(t.binary))
                    return fail(@"只接受本機自行建置且沒有下載隔離的開發版 IPA。", EX_DATAERR);
                NSMutableDictionary *summary = inspect ? [t.summary mutableCopy] : nil;
                NSError *issue = prepareDeviceCode(t, summary);
                if (inspect) {
                    if (issue) {
                        summary[@"route"] = @"unsupported";
                        summary[@"reason"] = issue.localizedDescription;
                    }
                    report(summary);
                    return issue ? EX_DATAERR : 0;
                }
                if (issue) return fail(issue.localizedDescription, EX_DATAERR);
                if (!t.signedImage) t = [[Target alloc] initWithURL:app ios:YES];
            }
            if (inspect) { report(t.summary); return t.valid ? 0 : EX_DATAERR; }
            if (!t.valid) return fail(t.message, automatic ? EX_TEMPFAIL : EX_DATAERR);
            if (expectedApp && t.native)
                return fail(@"套件含有原生 Intel 版本，請使用 Homebrew 原生安裝。", EX_DATAERR);
            if (launch && t.native && ![source.pathExtension.lowercaseString isEqual:@"app"])
                return fail(@"原生 App 請先從安裝包複製到應用程式目錄。", EX_DATAERR);
            int result = install(t, dest, downloaded || quarantine, automatic, keychainPolicy);
            if (result || !launch) return result;
            NSURL *target = t.native ? t.url : child(dest, t.url.lastPathComponent);
            if (process(@"/usr/bin/open", @[target.path], NO)) return fail(@"無法啟動應用程式。", EX_UNAVAILABLE);
            return 0;
        };
        if (ipa || [source.pathExtension.lowercaseString isEqual:@"zip"]) {
            NSError *error = nil;
            int result = withZIP(source, toolFolder(), visit, &error);
            return error ? fail(error.localizedDescription, EX_DATAERR) : result;
        }
        if ([source.pathExtension.lowercaseString isEqual:@"dmg"]) {
            NSError *error = nil;
            int result = withDiskImage(source, visit, &error);
            return error ? fail(error.localizedDescription, EX_DATAERR) : result;
        }
        return visit(source, hasQuarantine(source));
    }
}
