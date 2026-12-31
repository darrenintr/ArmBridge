#import "Policy.h"

// Run the watcher's complete read/backup/write path without using the
// signed-in user's preference domain or backup directory.
static NSArray *testPins;
static NSString *testHome;
static unsigned writes;
static CFPropertyListRef readPins(void) { return CFBridgingRetain(testPins); }
static void writePins(CFArrayRef pins) { testPins = [(__bridge NSArray *)pins copy]; ++writes; }
#define CFPreferencesAppSynchronize(domain) ((void)(domain), true)
#define CFPreferencesCopyAppValue(key, domain) ((void)(key), (void)(domain), readPins())
#define CFPreferencesSetAppValue(key, value, domain) writePins(value)
#define NSHomeDirectory() testHome
#import "Dock.h"
#undef CFPreferencesAppSynchronize
#undef CFPreferencesCopyAppValue
#undef CFPreferencesSetAppValue
#undef NSHomeDirectory

static NSData *bookmark(NSURL *url) {
    return [url bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark
           includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
}

static NSDictionary *tile(NSString *url, NSData *book, NSString *identifier) {
    return @{@"GUID":@1234, @"tile-type":@"file-tile",
        @"tile-data":@{@"file-data":@{@"_CFURLString":url, @"_CFURLStringType":@15},
            @"file-label":@"Demo", @"bundle-identifier":identifier, @"book":book}};
}

static BOOL checkTile(NSString *name, NSDictionary *before, NSURL *outer, NSURL *inner, NSDictionary *info,
                      NSURL *source, BOOL changes, BOOL usesSource) {
    NSError *error = nil;
    BOOL matchedSource;
    NSDictionary *after = repairedDockTile(before, outer, inner, info, source, &matchedSource, &error);
    BOOL valid = !error && !!after == changes && matchedSource == usesSource;
    if (valid && changes) {
        NSDictionary *data = after[@"tile-data"];
        NSURL *book = [NSURL URLByResolvingBookmarkData:data[@"book"] options:
            NSURLBookmarkResolutionWithoutUI | NSURLBookmarkResolutionWithoutMounting
            relativeToURL:nil bookmarkDataIsStale:NULL error:&error];
        valid = !error && [book.path isEqual:outer.path] &&
            [[NSURL URLWithString:data[@"file-data"][@"_CFURLString"]].path isEqual:outer.path] &&
            [after[@"GUID"] unsignedIntValue] && ![after[@"GUID"] isEqual:before[@"GUID"]] && [data[@"file-label"] isEqual:@"Demo"] &&
            [data[@"bundle-identifier"] isEqual:info[@"CFBundleIdentifier"]] &&
            !repairedDockTile(after, outer, inner, info, source, &matchedSource, &error) && !error;
    }
    if (!valid) fprintf(stderr, "Dock pin test failed for %s\n", name.UTF8String);
    return valid;
}

static BOOL checkPins(NSURL *outer, NSURL *scratch) {
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:child(outer, @"Contents/Info.plist") error:nil];
    NSString *payload = info[@"ArmBridge"][@"Payload"];
    if (!payload.length) return NO;
    NSURL *inner = child(child(outer, @"Contents/Resources/ArmBridgeOriginal"), payload);
    NSURL *source = child(scratch, payload), *otherDir = child(scratch, @"Other");
    NSURL *other = child(otherDir, payload), *removed = child(scratch, @"Removed.app");
    NSFileManager *fm = NSFileManager.defaultManager;
    if (!info[@"CFBundleIdentifier"] || ![fm copyItemAtURL:inner toURL:source error:nil] ||
        ![fm createDirectoryAtURL:otherDir withIntermediateDirectories:NO attributes:nil error:nil] ||
        ![fm copyItemAtURL:inner toURL:other error:nil] ||
        ![fm createDirectoryAtURL:removed withIntermediateDirectories:NO attributes:nil error:nil]) return NO;

    NSData *outerBook = bookmark(outer), *innerBook = bookmark(inner), *sourceBook = bookmark(source);
    NSData *otherBook = bookmark(other), *removedBook = bookmark(removed);
    if (!outerBook || !innerBook || !sourceBook || !otherBook || !removedBook ||
        ![fm removeItemAtURL:removed error:nil]) return NO;
    NSString *identifier = info[@"CFBundleIdentifier"];
    NSDictionary *guestRecord = info[@"ArmBridge"][@"Guest"];
    NSURL *directory = outer.URLByDeletingLastPathComponent;
    testHome = scratch.path;
    NSDictionary *unrelated = tile(other.absoluteString, otherBook, @"old");
    testPins = @[unrelated, tile(inner.absoluteString, innerBook, @"old")];
    repairNewManagedPins(directory);
    repairNewManagedPins(directory);
    NSString *backupDir = [testHome stringByAppendingPathComponent:@"Library/Application Support/ArmBridge/Dock Backups"];
    NSArray *backups = [fm contentsOfDirectoryAtPath:backupDir error:nil];
    if (writes != 1 || backups.count != 1 || testPins.count != 2 ||
        ![testPins[0] isEqual:unrelated] || [testPins[1][@"GUID"] isEqual:@1234] ||
        ![testPins[1][@"tile-data"][@"bundle-identifier"] isEqual:identifier] ||
        !dockURLMatches([NSURL URLWithString:testPins[1][@"tile-data"][@"file-data"][@"_CFURLString"]], outer))
        return NO;
    return [managedWrapperForDockTile(tile(inner.absoluteString, innerBook, @"old"), directory).path isEqual:outer.path] &&
        !managedWrapperForDockTile(tile(inner.absoluteString, innerBook, @"old"), otherDir) &&
        !managedWrapperForDockTile(tile(outer.absoluteString, outerBook, identifier), directory) &&
        !managedWrapperForDockTile(tile(other.absoluteString, otherBook, identifier), directory) &&
        dockSourceMatches(source, guestRecord) && !dockSourceMatches(outer, guestRecord) &&
        checkTile(@"nested ARM pin", tile(inner.absoluteString, innerBook, @"old"), outer, inner, info, nil, YES, NO) &&
        checkTile(@"correct pin", tile(outer.absoluteString, outerBook, identifier), outer, inner, info, nil, NO, NO) &&
        checkTile(@"old identifier", tile(outer.absoluteString, outerBook, @"old"), outer, inner, info, nil, YES, NO) &&
        checkTile(@"inner bookmark", tile(outer.absoluteString, innerBook, identifier), outer, inner, info, nil, YES, NO) &&
        checkTile(@"removed bookmark", tile(outer.absoluteString, removedBook, identifier), outer, inner, info, nil, YES, NO) &&
        checkTile(@"malformed bookmark", tile(outer.absoluteString, [NSData data], identifier), outer, inner, info, nil, YES, NO) &&
        checkTile(@"exact source", tile(source.absoluteString, sourceBook, @"old"), outer, inner, info, source, YES, YES) &&
        checkTile(@"original inode after exchange", tile(outer.absoluteString, sourceBook, @"old"), outer, inner, info, source, YES, YES) &&
        checkTile(@"source with no explicit path", tile(source.absoluteString, sourceBook, @"old"), outer, inner, info, nil, NO, NO) &&
        checkTile(@"unrelated matching name and signature", tile(other.absoluteString, otherBook, @"old"), outer, inner, info, source, NO, NO) &&
        checkTile(@"valid conflicting bookmark", tile(outer.absoluteString, otherBook, @"old"), outer, inner, info, source, NO, NO) &&
        checkTile(@"malformed URL", tile(@"not a file URL", sourceBook, @"old"), outer, inner, info, source, NO, NO);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 64;
        NSURL *outer = standardURL([NSURL fileURLWithPath:@(argv[1]) isDirectory:YES]);
        NSURL *scratch = standardURL([NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]);
        scratch = child(scratch, [@"ArmBridge-Dock-" stringByAppendingString:NSUUID.UUID.UUIDString]);
        NSFileManager *fm = NSFileManager.defaultManager;
        if (![fm createDirectoryAtURL:scratch withIntermediateDirectories:NO attributes:nil error:nil]) return 1;
        BOOL passed = checkPins(outer, scratch);
        [fm removeItemAtURL:scratch error:nil];
        if (!passed) return 1;
        puts("PASS: Dock pin identity, bookmark refresh, exact source migration and conflicting-pin preservation");
    }
}
