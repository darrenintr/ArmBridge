#pragma once
#import "Inspect.h"
#import <sysexits.h>

static NSURL *child(NSURL *root, NSString *name) {
    return [root URLByAppendingPathComponent:name];
}

#if !TARGET_OS_MACCATALYST
static NSError *process(NSString *executable, NSArray<NSString *> *args, BOOL quiet) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:executable];
    task.arguments = args;
    task.environment = guestEnvironment();
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    if (quiet) {
        task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
        task.standardError = NSFileHandle.fileHandleWithNullDevice;
    }
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) return error;
    [task waitUntilExit];
    if (task.terminationReason == NSTaskTerminationReasonExit && !task.terminationStatus) return nil;
    return problem([NSString stringWithFormat:@"%@ 驗證或執行失敗（%d）。", executable.lastPathComponent, task.terminationStatus]);
}
#endif

static NSString *hexData(NSData *data) {
    if (![data isKindOfClass:NSData.class] || !data.length) return nil;
    const uint8_t *p = data.bytes;
    NSMutableString *text = [NSMutableString string];
    for (NSUInteger i = 0; i < data.length; i++) [text appendFormat:@"%02x", p[i]];
    return text;
}

static NSDictionary *signingInfo(NSURL *url) {
    SecStaticCodeRef code = NULL;
    CFDictionaryRef info = NULL;
    if (SecStaticCodeCreateWithPath((__bridge CFURLRef)url, kSecCSDefaultFlags, &code)) return nil;
    OSStatus status = SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info);
    CFRelease(code);
    NSDictionary *result = CFBridgingRelease(info);
    return status ? nil : result;
}

static NSString *codeID(NSURL *url) {
    if (![standardURL(url).path isEqual:url.path]) return nil;
    SecStaticCodeRef code = NULL;
    if (SecStaticCodeCreateWithPath((__bridge CFURLRef)url, kSecCSDefaultFlags, &code)) return nil;
    OSStatus status = SecStaticCodeCheckValidity(code, kSecCSStrictValidate | kSecCSCheckAllArchitectures, NULL);
    CFRelease(code);
    return status ? nil : hexData(signingInfo(url)[(__bridge NSString *)kSecCodeInfoUnique]);
}

static NSDictionary *engineIDs(NSURL *helpers) {
    NSDictionary *keys = @{@"Engine":@"hao", @"Runtime":@"libhao.dylib",
                           @"Identity":@"libhao_identity.dylib", @"Swift":@"libhao_swift_compat.dylib"};
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *key in keys) {
        NSString *hash = codeID(child(helpers, keys[key]));
        if (!hash) return nil;
        result[key] = hash;
    }
    return result;
}

// This is a preflight, never an authority for execution. The runtime opens
// the ARM slice again and checks the exact bytes handed to its loader.
static NSDictionary *admit(Target *t, BOOL fromDownload, NSError **failure) {
    BOOL assessed = NO;
    NSError *error = checkForRunPolicy(t, fromDownload, &assessed);
    if (error) { *failure = error; return nil; }
    if (t.native) { *failure = problem(@"此程式已有 Intel 版本，請直接用 Finder 開啟。"); return nil; }
    NSDictionary *code = signingInfo(t.url);
    NSString *cdhash = hexData(code[(__bridge NSString *)kSecCodeInfoUnique]);
    NSString *team = code[(__bridge NSString *)kSecCodeInfoTeamIdentifier] ?: @"";
    unsigned flags = [code[(__bridge NSString *)kSecCodeInfoFlags] unsignedIntValue];
    NSDictionary *ents = code[(__bridge NSString *)kSecCodeInfoEntitlementsDict];
    BOOL hosted = !!(flags & 0x10000) || ents != nil;
    if (!cdhash || !t.bundleID.length) {
        *failure = problem(@"未能識別應用程式的簽章或套件識別碼。");
        return nil;
    }
    if (t.ios && (hosted || team.length || !(flags & 2) || fromDownload)) {
        *failure = problem(@"只支援自行建置、未簽署或使用本機臨時簽章且沒有額外權限的 iOS 開發版本。");
        return nil;
    }
    if (hosted && (flags != 0x10000 || !team.length ||
                   [ents[@"com.apple.security.app-sandbox"] boolValue] ||
                   [ents[@"com.apple.security.cs.disable-library-validation"] boolValue])) {
        *failure = problem(@"本機無法保留這個程式的沙盒或簽署限制，已停止轉譯。");
        return nil;
    }
    if (!assessed && (hosted || hasQuarantine(t.url) || hasQuarantine(t.binary))) {
#if TARGET_OS_MACCATALYST
        *failure = problem(@"IPA 開發副本需要額外系統評估，無法啟動。");
        return nil;
#else
        error = process(@"/usr/sbin/spctl", @[@"--assess", @"--type", @"execute", t.url.path], YES);
        if (error) { *failure = problem(@"macOS 未核准此應用程式。請檢查開發者簽章及公證。"); return nil; }
#endif
    }
    NSMutableDictionary *record = [@{@"ID":t.bundleID, @"CDHash":cdhash, @"Team":team,
             @"Mode":hosted ? @"--hosted-app" : @"--arm-app", @"Downloaded":@(fromDownload)} mutableCopy];
    if (t.ios) record[@"Platform"] = @"iOS";
    return record;
}
