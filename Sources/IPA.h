#pragma once
#import "Policy.h"

// Device code always lives inside the flat guest, never in the host's
// Frameworks, MacOS or Helpers directories. Check the whole embedded set
// before signing any member of a new development copy.
static NSError *ipaLibrary(NSURL *item, BOOL sealed, NSMutableArray<NSURL *> *unsignedCode) {
    NSURL *binary = item;
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL framework = [item.pathExtension isEqual:@"framework"];
    if (framework) {
        NSURL *url = child(item, @"Info.plist");
        struct stat st;
        if (lstat(url.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) ||
            st.st_size <= 0 || st.st_size > 4 * 1024 * 1024) return problem(@"Framework 缺少有效的 Info.plist。");
        NSDictionary *pl = [NSDictionary dictionaryWithContentsOfURL:url error:nil];
        if (!pl) return problem(@"Framework 的 Info.plist 格式無效。");
        NSString *name = pl[@"CFBundleExecutable"];
        if (!safeExecutableName(name) || ![name isEqual:item.lastPathComponent.stringByDeletingPathExtension])
            return problem(@"CFBundleExecutable 必須是與 Framework 同名的執行檔。");
        // A flat framework can omit its package type and platform metadata.
        // Always verify the actual dylib and its device slices below.
        if (pl[@"CFBundlePackageType"] && ![pl[@"CFBundlePackageType"] isEqual:@"FMWK"])
            return problem(@"Framework 的 CFBundlePackageType 必須是 FMWK。");
        if (pl[@"CFBundleSupportedPlatforms"] && ![pl[@"CFBundleSupportedPlatforms"] isEqual:@[@"iPhoneOS"]])
            return problem(@"Framework 的 CFBundleSupportedPlatforms 只支援 iPhoneOS。");
        if ([fm fileExistsAtPath:child(item, @"embedded.mobileprovision").path])
            return problem(@"Framework 含有描述檔 embedded.mobileprovision。");
        if ([fm fileExistsAtPath:child(item, @"SC_Info").path])
            return problem(@"Framework 含有商店資料 SC_Info。");
        if ([fm fileExistsAtPath:child(item, @"Frameworks").path])
            return problem(@"Framework 內不支援另一層 Frameworks。");
        if (versionNumber(pl[@"MinimumOSVersion"]) > systemVersion()) return problem(@"Framework 需要較新的 iOS。");
        binary = child(item, name);
    } else if (![item.pathExtension isEqual:@"dylib"]) {
        return problem(@"Frameworks 中只支援 .framework 和 .dylib。");
    }
    struct stat st;
    InfoPair pair = {0};
    int fd = open(binary.fileSystemRepresentation, fileFlags);
    BOOL ok = fd >= 0 && !fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size > 0 &&
              readMachOfType(fd, st.st_size, &pair, MH_DYLIB);
    if (fd >= 0) close(fd);
    if (!ok) return problem(@"無效的 iOS 動態程式庫。");
    NSError *error = nil;
    NSString *issue = deviceIssue(pair);
    if (issue) return problem(issue);
    if (pair.anySigned) {
        NSDictionary *code = signingInfo(item);
        if (!codeID(item) || !([code[(__bridge id)kSecCodeInfoFlags] unsignedIntValue] & 2) ||
            code[(__bridge id)kSecCodeInfoTeamIdentifier] || code[(__bridge id)kSecCodeInfoEntitlementsDict])
            return problem(@"內附程式庫必須有完整、無額外權限的本機臨時簽章。");
    } else {
        if (sealed || (framework && [fm fileExistsAtPath:child(item, @"_CodeSignature").path]))
            return problem(@"已簽署的 IPA 內有未簽署的程式庫或不完整的簽章。");
        if (![fm setAttributes:@{NSFilePosixPermissions:@0755} ofItemAtPath:binary.path error:&error]) return error;
        [unsignedCode addObject:item];
    }
    return nil;
}

static NSError *prepareDeviceCode(Target *t, NSMutableDictionary *inspection) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *error = nil;
    if (t.signedImage != [fm fileExistsAtPath:child(t.url, @"_CodeSignature/CodeResources").path] ||
        (!t.signedImage && [fm fileExistsAtPath:child(t.url, @"_CodeSignature").path]))
        return problem(@"開發版 IPA 的套件與執行檔簽章不一致。");
    // Diagnose broken seals before reporting individual library layouts.
    // install() independently verifies the source and the staged copy.
    if (inspection && t.signedImage && !admit(t, NO, &error)) return error;
    NSMutableArray *libraries = [NSMutableArray array];
    // Build paths from the checked bundle root. Directory URL enumeration
    // may give /private/var aliases for an NSTemporaryDirectory under /var.
    NSArray *items = [fm contentsOfDirectoryAtPath:t.url.path error:&error];
    if (!items) return error;
    for (NSString *name in items) {
        NSURL *item = child(t.url, name);
        if ([name.lowercaseString isEqual:@"frameworks"]) {
            if (![name isEqual:@"Frameworks"]) return problem(@"Frameworks 目錄名稱不正確。");
            NSArray *members = [fm contentsOfDirectoryAtPath:item.path error:&error];
            if (!members) return error;
            for (NSString *member in members) {
                if (![member isEqual:@".DS_Store"]) [libraries addObject:child(item, member)];
            }
        } else if ([item.pathExtension isEqual:@"dylib"] && ![item.path isEqual:t.binary.path]) {
            // Xcode's debug dylib and preview library live beside the app.
            [libraries addObject:item];
        }
    }
    if (libraries.count > 512) return problem(@"IPA 內附的程式庫過多。");
    NSMutableArray *unsignedCode = [NSMutableArray array];
    for (NSURL *item in libraries) {
        error = ipaLibrary(item, t.signedImage, unsignedCode);
        if (error) return problem([NSString stringWithFormat:@"%@ — %@", item.lastPathComponent, error.localizedDescription]);
    }
    if (inspection) {
        // install() performs this same admission before copying. Never
        // label a publisher signature as a local ad-hoc signature.
        inspection[@"sourceSigning"] = t.signedImage ? @"ad-hoc" : @"unsigned";
        inspection[@"deviceFamilies"] = t.deviceFamilies ?: @[];
        inspection[@"hostInterface"] = @"iPad";
        NSMutableArray *paths = [NSMutableArray array];
        for (NSURL *item in libraries) [paths addObject:[item.path substringFromIndex:t.url.path.length + 1]];
        inspection[@"embeddedLibraries"] = [paths sortedArrayUsingSelector:@selector(compare:)];
    }
    // No signing or resource edits for an already sealed developer build.
    if (!t.signedImage && !inspection) {
        [unsignedCode addObject:t.url];
        for (NSURL *item in unsignedCode) {
            error = process(@"/usr/bin/codesign", @[@"--sign", @"-", @"--timestamp=none", item.path], NO);
            if (error || !codeID(item)) return error ?: problem([NSString stringWithFormat:
                @"無法驗證 %@ 的本機臨時簽章。", item.lastPathComponent]);
        }
    }
    return nil;
}
