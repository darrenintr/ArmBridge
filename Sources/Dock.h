#pragma once
#import "Policy.h"

static BOOL dockURLMatches(NSURL *url, NSURL *target) {
    return target && url.fileURL && !url.query && !url.fragment &&
           (!url.host.length || [url.host isEqual:@"localhost"]) && [url.path isEqual:target.path];
}

// A Dock bookmark can follow an inode after the URL's file has been replaced.
// Keep pins with conflicting live destinations unless both paths belong to this install.
static NSDictionary *repairedDockTile(NSDictionary *tile, NSURL *wrapper, NSURL *guest, NSDictionary *plist,
                                     NSURL *source, BOOL *usesSource, NSError **error) {
    *usesSource = NO;
    NSDictionary *data = tile[@"tile-data"];
    if (![tile[@"tile-type"] isEqual:@"file-tile"] || ![data isKindOfClass:NSDictionary.class] ||
        ![data[@"file-data"] isKindOfClass:NSDictionary.class]) return nil;
    NSString *path = data[@"file-data"][@"_CFURLString"];
    if (![path isKindOfClass:NSString.class]) return nil;
    NSURL *url = [NSURL URLWithString:path];
    BOOL urlIsWrapper = dockURLMatches(url, wrapper), urlIsSource = dockURLMatches(url, source);
    if (!urlIsWrapper && !urlIsSource && !dockURLMatches(url, guest)) return nil;

    NSData *oldBook = data[@"book"];
    BOOL stale = NO;
    NSURL *bookURL = [oldBook isKindOfClass:NSData.class] && oldBook.length ?
        [NSURL URLByResolvingBookmarkData:oldBook options:NSURLBookmarkResolutionWithoutUI |
            NSURLBookmarkResolutionWithoutMounting relativeToURL:nil bookmarkDataIsStale:&stale error:nil] : nil;
    NSURL *standardizedBookURL = bookURL.URLByStandardizingPath;
    BOOL bookIsWrapper = dockURLMatches(standardizedBookURL, wrapper);
    BOOL bookIsSource = dockURLMatches(standardizedBookURL, source);
    if (bookURL && !bookIsWrapper && !bookIsSource && !dockURLMatches(standardizedBookURL, guest)) {
        if (!bookURL.fileURL || (bookURL.host.length && ![bookURL.host isEqual:@"localhost"])) return nil;
        struct stat status;
        const char *resolvedPath = bookURL.fileSystemRepresentation;
        if (!resolvedPath || !lstat(resolvedPath, &status) || errno != ENOENT) return nil;
    }
    if (urlIsWrapper && bookIsWrapper && !stale && [data[@"bundle-identifier"] isEqual:plist[@"CFBundleIdentifier"]])
        return nil;

    NSURL *directory = [NSURL fileURLWithPath:wrapper.path isDirectory:YES];
    // A minimal bookmark with the original tile ID can keep showing the
    // ARM badge after quit, even when the URL resolves to the wrapper.
    // Replace the affected tile in its current position using a full bookmark.
    NSData *book = [directory bookmarkDataWithOptions:0
                       includingResourceValuesForKeys:nil relativeToURL:nil error:error];
    if (!book) return nil;
    NSMutableDictionary *updated = [data mutableCopy];
    updated[@"file-data"] = @{@"_CFURLString":directory.absoluteString, @"_CFURLStringType":@15};
    updated[@"book"] = book;
    updated[@"bundle-identifier"] = plist[@"CFBundleIdentifier"];
    [updated removeObjectsForKeys:@[@"file-mod-date", @"parent-mod-date"]];
    NSMutableDictionary *result = [tile mutableCopy];
    result[@"tile-data"] = updated;
    NSNumber *guid;
    do { guid = @(arc4random()); } while (!guid.unsignedIntValue || [guid isEqual:tile[@"GUID"]]);
    result[@"GUID"] = guid;
    *usesSource = urlIsSource || bookIsSource;
    return result;
}

static BOOL dockSourceMatches(NSURL *source, NSDictionary *guestRecord) {
    if (![standardURL(source).path isEqual:source.path]) return NO;
    Target *target = [[Target alloc] initWithURL:source];
    return target.valid && !target.native && [target.bundleID isEqual:guestRecord[@"ID"]] &&
           [codeID(source) isEqual:guestRecord[@"CDHash"]];
}

static BOOL dockWrapperMatches(NSURL *wrapper, NSURL *guest, NSDictionary *guestRecord) {
    return [standardURL(guest).path isEqual:guest.path] && [[[Target alloc] initWithURL:wrapper] native] &&
           [codeID(guest) isEqual:guestRecord[@"CDHash"]] && codeID(wrapper);
}

static NSError *repairDockPins(NSURL *wrapper, NSURL *source, BOOL apply, BOOL verifyAlways, NSUInteger *count) {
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
    NSDictionary *guestRecord = receipt[@"Guest"];
    if (verifyAlways && !dockWrapperMatches(wrapper, guest, guestRecord))
        return problem(@"相容版或原件簽章不符。");
    CFStringRef domain = CFSTR("com.apple.dock"), key = CFSTR("persistent-apps");
    CFPreferencesAppSynchronize(domain);
    NSArray *before = CFBridgingRelease(CFPreferencesCopyAppValue(key, domain));
    if (!before && !verifyAlways) return nil;
    if (![before isKindOfClass:NSArray.class]) return problem(@"讀不到 Dock 的釘選項目。");
    NSMutableArray *after = [before mutableCopy], *backups = [NSMutableArray array];
    NSError *error = nil;
    NSMutableSet *reserved = [NSMutableSet set];
    for (id tile in before)
        if ([tile isKindOfClass:NSDictionary.class] && tile[@"GUID"]) [reserved addObject:tile[@"GUID"]];
    BOOL sourceVerified = NO;
    for (NSUInteger i = 0; i < before.count; i++) {
        if (![before[i] isKindOfClass:NSDictionary.class]) continue;
        BOOL usesSource;
        NSDictionary *replacement = repairedDockTile(before[i], wrapper, guest, plist, source, &usesSource, &error);
        if (error) return error;
        if (usesSource && !sourceVerified) {
            sourceVerified = dockSourceMatches(source, guestRecord);
            if (!sourceVerified) {
                source = nil;
                replacement = repairedDockTile(before[i], wrapper, guest, plist, nil, &usesSource, &error);
            }
        }
        if (error) return error;
        if (!replacement) continue;
        if ([reserved containsObject:replacement[@"GUID"]])
            return problem(@"Dock 項目識別碼衝突，已保留原有釘選。");
        [reserved addObject:replacement[@"GUID"]];
        [backups addObject:@{@"index":@(i), @"original":before[i], @"updated":replacement}];
        after[i] = replacement;
    }
    *count = backups.count;
    if (!apply || !backups.count) return nil;
    if (!verifyAlways && !dockWrapperMatches(wrapper, guest, guestRecord))
        return problem(@"相容版或原件簽章不符。");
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

static NSError *repairDock(NSURL *wrapper, BOOL apply, NSUInteger *count) {
    return repairDockPins(wrapper, nil, apply, YES, count);
}

static NSError *repairInstalledDock(NSURL *wrapper, NSURL *sourceOrNil) {
    NSUInteger count;
    return repairDockPins(wrapper, sourceOrNil, YES, NO, &count);
}

// A new "Keep in Dock" choice may happen long after launch. Check only
// direct children of the managed directory, never an app name alone.
static NSURL *managedWrapperForDockTile(NSDictionary *tile, NSURL *directory) {
    if (![tile isKindOfClass:NSDictionary.class] || ![tile[@"tile-type"] isEqual:@"file-tile"]) return nil;
    NSDictionary *data = tile[@"tile-data"];
    if (![data isKindOfClass:NSDictionary.class] || ![data[@"file-data"] isKindOfClass:NSDictionary.class]) return nil;
    NSString *raw = data[@"file-data"][@"_CFURLString"];
    if (![raw isKindOfClass:NSString.class]) return nil;
    NSURL *url = [NSURL URLWithString:raw];
    if (!url.fileURL || ![url.pathExtension.lowercaseString isEqual:@"app"] ||
        [url.lastPathComponent hasPrefix:@"."]) return nil;
    NSURL *outer = child(directory, url.lastPathComponent);
    NSURL *inner = child(child(outer, @"Contents/Resources/ArmBridgeOriginal"), outer.lastPathComponent);
    if (!dockURLMatches(url, inner) || ![standardURL(outer).path isEqual:outer.path]) return nil;
    return outer;
}

static void repairNewManagedPins(NSURL *directory) {
    CFStringRef domain = CFSTR("com.apple.dock");
    CFPreferencesAppSynchronize(domain);
    NSArray *tiles = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("persistent-apps"), domain));
    if (![tiles isKindOfClass:NSArray.class]) return;
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *tile in tiles) {
        NSURL *wrapper = managedWrapperForDockTile(tile, directory);
        if (!wrapper || [seen containsObject:wrapper.path]) continue;
        [seen addObject:wrapper.path];
        (void)repairInstalledDock(wrapper, nil);   // re-read preferences and verify signatures before writing
    }
}
