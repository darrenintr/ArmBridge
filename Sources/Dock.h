#pragma once
#import "Policy.h"

// A pin created while a guest was running may name the nested ARM-only
// bundle. Replace just that tile, including its bookmark, after verifying
// the outer wrapper. The bookmark otherwise follows the ARM file by inode.
static NSDictionary *repairedDockTile(NSDictionary *tile, NSURL *wrapper, NSURL *guest, NSDictionary *plist,
                                     NSError **error) {
    NSDictionary *data = tile[@"tile-data"];
    if (![tile[@"tile-type"] isEqual:@"file-tile"] || ![data isKindOfClass:NSDictionary.class] ||
        ![data[@"file-data"] isKindOfClass:NSDictionary.class]) return nil;
    NSString *path = data[@"file-data"][@"_CFURLString"];
    if (![path isKindOfClass:NSString.class]) return nil;
    NSURL *url = [NSURL URLWithString:path];
    if (!url.fileURL || ![url.path isEqual:guest.path]) return nil;
    NSURL *directory = [NSURL fileURLWithPath:wrapper.path isDirectory:YES];
    NSData *book = [directory bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark
                       includingResourceValuesForKeys:nil relativeToURL:nil error:error];
    if (!book) return nil;
    NSMutableDictionary *updated = [data mutableCopy];
    updated[@"file-data"] = @{@"_CFURLString":directory.absoluteString, @"_CFURLStringType":@15};
    updated[@"book"] = book;
    updated[@"bundle-identifier"] = plist[@"CFBundleIdentifier"];
    [updated removeObjectsForKeys:@[@"file-mod-date", @"parent-mod-date"]];
    NSMutableDictionary *result = [tile mutableCopy];
    result[@"tile-data"] = updated;
    return result;
}

static NSError *repairDock(NSURL *wrapper, BOOL apply, NSUInteger *count) {
    *count = 0;
    wrapper = standardURL(wrapper);
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfURL:child(wrapper, @"Contents/Info.plist") error:nil];
    NSDictionary *receipt = plist[@"ArmBridge"];
    if (![plist[@"CFBundleExecutable"] isEqual:@"ArmBridgeHost"] ||
        ![receipt isKindOfClass:NSDictionary.class] || ![receipt[@"Guest"] isKindOfClass:NSDictionary.class] ||
        ![receipt[@"Version"] isEqual:@1] || !safeExecutableName(receipt[@"Payload"]) ||
        ![plist[@"CFBundleIdentifier"] isKindOfClass:NSString.class] ||
        ![plist[@"CFBundleIdentifier"] hasPrefix:@"dev.local.ArmBridge.app."] ||
        ![receipt[@"Payload"] isEqual:wrapper.lastPathComponent])
        return problem(@"請選擇已安裝的 ArmBridge 相容版。");
    NSURL *guest = child(child(wrapper, @"Contents/Resources/ArmBridgeOriginal"), receipt[@"Payload"]);
    if (![standardURL(guest).path isEqual:guest.path] || ![[[Target alloc] initWithURL:wrapper] native] ||
        ![codeID(guest) isEqual:receipt[@"Guest"][@"CDHash"]] || !codeID(wrapper))
        return problem(@"相容版或原件簽章不符。");
    CFStringRef domain = CFSTR("com.apple.dock"), key = CFSTR("persistent-apps");
    CFPreferencesAppSynchronize(domain);
    NSArray *before = CFBridgingRelease(CFPreferencesCopyAppValue(key, domain));
    if (![before isKindOfClass:NSArray.class]) return problem(@"讀不到 Dock 的釘選項目。");
    NSMutableArray *after = [before mutableCopy], *backups = [NSMutableArray array];
    NSError *error = nil;
    for (NSUInteger i = 0; i < before.count; i++) {
        if (![before[i] isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *replacement = repairedDockTile(before[i], wrapper, guest, plist, &error);
        if (error) return error;
        if (!replacement) continue;
        [backups addObject:@{@"index":@(i), @"original":before[i], @"updated":replacement}];
        after[i] = replacement;
    }
    *count = backups.count;
    if (!apply || !backups.count) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *dir = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Application Support/ArmBridge/Dock Backups"] isDirectory:YES];
    if (![standardURL(dir).path isEqual:dir.path] ||
        ![fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:&error])
        return error ?: problem(@"無法建立 Dock 項目備份。");
    NSURL *snapshot = child(dir, [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"plist"]);
    if (![backups writeToURL:snapshot error:&error]) return error;
    CFPreferencesAppSynchronize(domain);
    if (![before isEqual:CFBridgingRelease(CFPreferencesCopyAppValue(key, domain))])
        return problem(@"Dock 項目剛剛改變，請稍後重試。");
    CFPreferencesSetAppValue(key, (__bridge CFArrayRef)after, domain);
    if (!CFPreferencesAppSynchronize(domain) ||
        ![after isEqual:CFBridgingRelease(CFPreferencesCopyAppValue(key, domain))])
        return problem(@"未能確認 Dock 更新，已保留項目備份。");
    return nil;
}
