#import <CoreServices/CoreServices.h>
#import <mach-o/dyld.h>
#import <sysexits.h>

#import "Dock.h"

static const NSTimeInterval copyQuietTime = 3;
static const NSTimeInterval reconcileInterval = 30;
static const NSUInteger maximumRetries = 4;

static NSTimeInterval uptime(void) {
    return NSProcessInfo.processInfo.systemUptime;
}

static BOOL pathIsWithin(NSString *path, NSString *directory) {
    NSString *prefix = [directory hasSuffix:@"/"] ? directory : [directory stringByAppendingString:@"/"];
    return [path isEqualToString:directory] || [path hasPrefix:prefix];
}

static BOOL diskImageName(NSString *name) {
    return [@[@"dmg", @"zip", @"ipa"] containsObject:name.pathExtension.lowercaseString];
}

static BOOL candidateName(NSString *name, BOOL inbox) {
    return ![name hasPrefix:@"."] &&
           ([name.pathExtension.lowercaseString isEqualToString:@"app"] || (inbox && diskImageName(name)));
}

static NSArray<NSNumber *> *identity(NSURL *url) {
    struct stat info;
    if (stat(url.fileSystemRepresentation, &info) || !S_ISDIR(info.st_mode)) return nil;
    return @[@(info.st_dev), @(info.st_ino)];
}

static NSArray<NSNumber *> *fileStamp(NSURL *url, BOOL directory) {
    struct stat info;
    if (!url || lstat(url.fileSystemRepresentation, &info)) return @[];
    if (directory ? !S_ISDIR(info.st_mode) : !S_ISREG(info.st_mode)) return @[];
    return @[@(info.st_dev), @(info.st_ino), @(info.st_mode), @(info.st_size),
             @(info.st_mtimespec.tv_sec), @(info.st_mtimespec.tv_nsec),
             @(info.st_ctimespec.tv_sec), @(info.st_ctimespec.tv_nsec)];
}

static NSArray *appStamp(NSURL *url, NSURL *binary) {
    NSArray *root = fileStamp(url, YES);
    if (!root.count) return nil;
    NSURL *info = [url URLByAppendingPathComponent:@"Contents/Info.plist" isDirectory:NO];
    return @[root, fileStamp(info, NO), fileStamp(binary, NO)];
}

static NSArray<NSNumber *> *diskImageStamp(NSURL *url) {
    struct stat info;
    if (lstat(url.fileSystemRepresentation, &info) || !S_ISREG(info.st_mode) || info.st_size <= 0) return nil;
    // Reads and metadata-only events can accompany assessment of an image.
    return @[@(info.st_dev), @(info.st_ino), @(info.st_size),
             @(info.st_mtimespec.tv_sec), @(info.st_mtimespec.tv_nsec)];
}

static NSURL *siblingInstaller(void) {
    uint32_t length = 0;
    _NSGetExecutablePath(NULL, &length);
    NSMutableData *buffer = [NSMutableData dataWithLength:length];
    if (!length || _NSGetExecutablePath(buffer.mutableBytes, &length) != 0) return nil;
    NSURL *executable = [NSURL fileURLWithFileSystemRepresentation:buffer.bytes isDirectory:NO relativeToURL:nil];
    return [standardURL(executable).URLByDeletingLastPathComponent URLByAppendingPathComponent:@"armbridge" isDirectory:NO];
}

@interface WatchedItem : NSObject
@property(nonatomic, strong) NSURL *url;
@property(nonatomic, strong) NSURL *binary;
@property(nonatomic, copy) NSArray *stamp;
@property(nonatomic) BOOL diskImage;
@property(nonatomic) NSTimeInterval due;
@property(nonatomic) NSUInteger retries;
@end

@implementation WatchedItem
@end

@interface InstallWatcher : NSObject
- (instancetype)initWithSources:(NSArray<NSURL *> *)sources inbox:(NSURL *)inbox destination:(NSURL *)destination
                      installer:(NSURL *)installer once:(BOOL)once;
- (void)start;
- (void)handlePaths:(NSArray<NSString *> *)paths flags:(const FSEventStreamEventFlags *)flags;
@end

static void receiveEvents(ConstFSEventStreamRef stream, void *context, size_t count, void *paths,
                          const FSEventStreamEventFlags *flags, const FSEventStreamEventId *ids) {
    (void)stream;
    (void)count;
    (void)ids;
    @autoreleasepool {
        InstallWatcher *watcher = (__bridge InstallWatcher *)context;
        [watcher handlePaths:(__bridge NSArray<NSString *> *)paths flags:flags];
    }
}

@implementation InstallWatcher {
    NSArray<NSURL *> *_sources;
    NSURL *_inbox;
    NSURL *_destination;
    NSURL *_installer;
    BOOL _once;
    int _exitStatus;
    NSMutableDictionary<NSString *, WatchedItem *> *_items;
    NSDictionary<NSString *, NSArray<NSNumber *> *> *_activeRoots;
    FSEventStreamRef _stream;
    dispatch_source_t _evaluationTimer;
    dispatch_source_t _reconcileTimer;
}

- (instancetype)initWithSources:(NSArray<NSURL *> *)sources inbox:(NSURL *)inbox destination:(NSURL *)destination
                      installer:(NSURL *)installer once:(BOOL)once {
    if ((self = [super init])) {
        NSMutableOrderedSet<NSURL *> *roots = [NSMutableOrderedSet orderedSetWithArray:sources];
        if (inbox) [roots addObject:inbox];
        _sources = roots.array;
        _inbox = inbox;
        _destination = destination;
        _installer = installer;
        _once = once;
        _items = [NSMutableDictionary dictionary];
        _activeRoots = @{};
    }
    return self;
}

- (void)observeItem:(NSURL *)url baseline:(BOOL)baseline force:(BOOL)force {
    NSString *path = url.path;
    BOOL inInbox = [path.stringByDeletingLastPathComponent isEqualToString:_inbox.path];
    BOOL direct = [path.stringByDeletingLastPathComponent isEqual:_destination.path];
    if (!inInbox && !direct && pathIsWithin(path, _destination.path)) return;
    BOOL diskImage = diskImageName(url.lastPathComponent);
    WatchedItem *item = _items[path];
    NSArray *stamp = diskImage ? diskImageStamp(url) : appStamp(url, item.binary);
    if (!stamp) {
        [_items removeObjectForKey:path];
        return;
    }
    if (item && (diskImage || !force) && [item.stamp isEqualToArray:stamp]) return;
    if (!item) {
        item = [WatchedItem new];
        item.url = url;
        item.diskImage = diskImage;
        if (!diskImage) {
            Target *target = [[Target alloc] initWithURL:url];
            item.binary = target.binary;
            stamp = appStamp(url, item.binary);
            if (!stamp) return;
        }
        _items[path] = item;
    }
    item.stamp = stamp;
    item.retries = 0;
    item.due = baseline ? 0 : uptime() + copyQuietTime;
}

- (void)refreshStream {
    NSMutableDictionary *roots = [NSMutableDictionary dictionary];
    for (NSURL *source in _sources) {
        NSArray *stamp = identity(source);
        if (stamp) roots[source.path] = stamp;
    }
    if (_stream && [_activeRoots isEqualToDictionary:roots]) return;
    if (_stream) {
        FSEventStreamStop(_stream);
        FSEventStreamInvalidate(_stream);
        FSEventStreamRelease(_stream);
        _stream = NULL;
    }
    _activeRoots = [roots copy];
    if (!roots.count) return;
    FSEventStreamContext context = {0, (__bridge void *)self, NULL, NULL, NULL};
    _stream = FSEventStreamCreate(kCFAllocatorDefault, receiveEvents, &context,
                                  (__bridge CFArrayRef)roots.allKeys, kFSEventStreamEventIdSinceNow, 0.5,
                                  kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot |
                                  kFSEventStreamCreateFlagUseCFTypes);
    if (!_stream) return;
    FSEventStreamSetDispatchQueue(_stream, dispatch_get_main_queue());
    if (!FSEventStreamStart(_stream)) {
        FSEventStreamInvalidate(_stream);
        FSEventStreamRelease(_stream);
        _stream = NULL;
    }
}

- (void)scanSourcesWithBaseline:(BOOL)baseline {
    NSFileManager *files = NSFileManager.defaultManager;
    for (NSURL *source in _sources) {
        NSArray<NSURL *> *entries = [files contentsOfDirectoryAtURL:source includingPropertiesForKeys:nil
                                                            options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL];
        if (!entries) continue;
        BOOL inbox = [source.path isEqualToString:_inbox.path];
        NSMutableSet<NSString *> *existing = [NSMutableSet set];
        for (NSURL *url in entries) {
            if (!candidateName(url.lastPathComponent, inbox)) continue;
            [existing addObject:url.path];
            [self observeItem:url baseline:baseline force:NO];
        }
        for (NSString *path in _items.allKeys) {
            if ([path.stringByDeletingLastPathComponent isEqualToString:source.path] && ![existing containsObject:path]) {
                [_items removeObjectForKey:path];
            }
        }
    }
}

- (void)scheduleEvaluation {
    NSTimeInterval earliest = INFINITY;
    for (WatchedItem *item in _items.allValues) {
        if (item.due && item.due < earliest) earliest = item.due;
    }
    dispatch_time_t wake = DISPATCH_TIME_FOREVER;
    if (isfinite(earliest)) {
        wake = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0, earliest - uptime()) * NSEC_PER_SEC));
    } else if (_once) {
        exit(_exitStatus);
    }
    dispatch_source_set_timer(_evaluationTimer, wake, DISPATCH_TIME_FOREVER, 100 * NSEC_PER_MSEC);
}

- (int)installItem:(WatchedItem *)item {
    NSTask *task = [NSTask new];
    task.executableURL = _installer;
    if ([item.url.URLByDeletingLastPathComponent.path isEqual:_destination.path])
        task.arguments = @[@"integrate", item.url.path, @"--automatic"];
    else task.arguments = @[@"install", item.url.path, @"--destination", _destination.path, @"--automatic"];
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) {
        fprintf(stderr, "armbridge-watch: %s\n", error.localizedDescription.UTF8String);
        return EX_OSERR;
    }
    [task waitUntilExit];
    return task.terminationReason == NSTaskTerminationReasonExit ? task.terminationStatus : EX_OSERR;
}

- (void)evaluateItems {
    NSArray<NSString *> *paths = [_items.allKeys sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *path in paths) {
        WatchedItem *item = _items[path];
        if (!item.due || item.due > uptime()) continue;
        Target *target = nil;
        if (!item.diskImage) {
            target = [[Target alloc] initWithURL:item.url];
            item.binary = target.binary;
        }
        NSArray *stamp = item.diskImage ? diskImageStamp(item.url) : appStamp(item.url, item.binary);
        if (!stamp) {
            [_items removeObjectForKey:path];
            continue;
        }
        if (![stamp isEqualToArray:item.stamp]) {
            item.stamp = stamp;
            item.retries = 0;
            item.due = uptime() + copyQuietTime;
            continue;
        }
        item.due = 0;
        if (!item.diskImage && (!target.valid || target.native)) continue;
        int result = [self installItem:item];
        if (result == EX_TEMPFAIL && item.retries < maximumRetries) {
            item.due = uptime() + copyQuietTime * (1UL << item.retries++);
            continue;
        }
        if (result != EX_OK && _exitStatus == EX_OK) _exitStatus = result;
    }
    [self scheduleEvaluation];
}

- (void)handlePaths:(NSArray<NSString *> *)paths flags:(const FSEventStreamEventFlags *)flags {
    BOOL reconcile = NO;
    NSMutableSet<NSString *> *changed = [NSMutableSet set];
    for (NSUInteger i = 0; i < paths.count; i++) {
        NSString *path = paths[i];
        if (flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged |
                        kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)) reconcile = YES;
        if (flags[i] & kFSEventStreamEventFlagHistoryDone) continue;
        for (NSString *root in _activeRoots) {
            if ([path isEqualToString:root]) {
                reconcile = YES;
                continue;
            }
            if (!pathIsWithin(path, root)) continue;
            NSUInteger start = [root hasSuffix:@"/"] ? root.length : root.length + 1;
            NSString *relative = [path substringFromIndex:start];
            NSString *name = relative.pathComponents.firstObject;
            if (!candidateName(name, [root isEqualToString:_inbox.path])) continue;
            if (diskImageName(name) && ![relative isEqualToString:name]) continue;
            [changed addObject:[root stringByAppendingPathComponent:name]];
        }
    }
    for (NSString *path in changed) {
        NSURL *url = [NSURL fileURLWithPath:path isDirectory:!diskImageName(path.lastPathComponent)];
        [self observeItem:url baseline:NO force:YES];
    }
    if (reconcile) {
        // The stream may be invalidated during reconciliation. Return from its callback first.
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refreshStream];
            [self scanSourcesWithBaseline:NO];
            [self scheduleEvaluation];
        });
    }
    if (changed.count && !reconcile) [self scheduleEvaluation];
}

- (void)start {
    _evaluationTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_evaluationTimer, ^{
        @autoreleasepool { [self evaluateItems]; }
    });
    dispatch_activate(_evaluationTimer);
    [self refreshStream];
    [self scanSourcesWithBaseline:!_once];
    [self scheduleEvaluation];
    if (_once) return;

    _reconcileTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    uint64_t interval = (uint64_t)(reconcileInterval * NSEC_PER_SEC);
    dispatch_source_set_timer(_reconcileTimer, dispatch_time(DISPATCH_TIME_NOW, interval), interval, NSEC_PER_SEC);
    dispatch_source_set_event_handler(_reconcileTimer, ^{
        @autoreleasepool {
            [self refreshStream];
            [self scanSourcesWithBaseline:NO];
            [self scheduleEvaluation];
            repairNewManagedPins(self->_destination);
        }
    });
    dispatch_activate(_reconcileTimer);
    fprintf(stderr, "armbridge-watch: watching for application installs\n");
}

@end

static void usage(FILE *stream) {
    fprintf(stream, "Usage: armbridge-watch (--watch | --once) [--source DIR ...] [--inbox DIR] [--destination DIR]\n");
}

static NSURL *directoryURL(NSString *path) {
    return standardURL([NSURL fileURLWithPath:path.stringByExpandingTildeInPath isDirectory:YES]);
}

int main(void) {
    @autoreleasepool {
        NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
        if (arguments.count == 2 && [arguments[1] isEqualToString:@"--help"]) {
            usage(stdout);
            return EX_OK;
        }
        if (arguments.count < 2 || (![arguments[1] isEqualToString:@"--watch"] &&
                                    ![arguments[1] isEqualToString:@"--once"])) {
            usage(stderr);
            return EX_USAGE;
        }
        BOOL once = [arguments[1] isEqualToString:@"--once"];
        NSMutableOrderedSet<NSURL *> *sources = [NSMutableOrderedSet orderedSet];
        NSURL *inbox = nil;
        NSURL *destination = directoryURL(@"~/Applications/ArmBridge");
        for (NSUInteger i = 2; i < arguments.count; i += 2) {
            NSString *option = arguments[i];
            if (i + 1 >= arguments.count || !arguments[i + 1].length || [arguments[i + 1] hasPrefix:@"--"]) {
                usage(stderr);
                return EX_USAGE;
            }
            if ([option isEqualToString:@"--source"]) [sources addObject:directoryURL(arguments[i + 1])];
            else if ([option isEqualToString:@"--inbox"]) inbox = directoryURL(arguments[i + 1]);
            else if ([option isEqualToString:@"--destination"]) destination = directoryURL(arguments[i + 1]);
            else {
                usage(stderr);
                return EX_USAGE;
            }
        }
        if (!sources.count) {
            [sources addObjectsFromArray:@[directoryURL(@"/Applications"), directoryURL(@"~/Applications")]];
            if (!inbox) inbox = directoryURL(@"~/Applications/ArmBridge/Install");
        }
        // Only the dedicated, user-managed output folder permits a same-path
        // exchange. Other watched locations always keep their original paths.
        if (inbox && [inbox.URLByDeletingLastPathComponent.path isEqual:destination.path])
            [sources addObject:destination];
        if (inbox && [inbox.path caseInsensitiveCompare:directoryURL(@"~/Downloads").path] == NSOrderedSame) {
            fprintf(stderr, "armbridge-watch: choose a dedicated install inbox outside the Downloads folder itself\n");
            return EX_USAGE;
        }
        NSURL *installer = siblingInstaller();
        if (!installer || ![NSFileManager.defaultManager isExecutableFileAtPath:installer.path]) {
            fprintf(stderr, "armbridge-watch: armbridge must be installed alongside armbridge-watch\n");
            return EX_UNAVAILABLE;
        }
        InstallWatcher *watcher = [[InstallWatcher alloc] initWithSources:sources.array inbox:inbox
                                                            destination:destination installer:installer once:once];
        [watcher start];
    }
    dispatch_main();
}
