// A document handler for explicit IPA opens. No directory monitoring.
#import <AppKit/AppKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "IPAOpen.h"

static UTType *ipaType(void) {
    return [UTType typeWithIdentifier:@"com.apple.itunes.ipa"];
}

static void showFailure(NSURL *source, NSString *reason) {
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleCritical;
    alert.messageText = @"ArmBridge 無法開啟 IPA";
    alert.informativeText = [NSString stringWithFormat:@"%@\n\n%@", source.lastPathComponent, reason];
    [alert addButtonWithTitle:@"好"];
    [NSApp activate];
    [alert runModal];
}

static BOOL confirmDownload(NSURL *source, NSDictionary *info, NSString *digest) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"信任並開啟這個 IPA？";
    alert.informativeText = [NSString stringWithFormat:
        @"%@\n%@\n\nArmBridge 無法驗證發行者。這個程式會以你的 Mac 使用者權限執行，沒有 iOS 沙盒保護。請只開啟你信任的檔案。\n\n只會記住這份檔案，內容變更後會再次詢問。",
        source.lastPathComponent, info[@"bundleID"]];
    [alert addButtonWithTitle:@"取消"];
    [alert addButtonWithTitle:@"信任並開啟"];
    NSTextField *hash = [NSTextField wrappingLabelWithString:[@"SHA-256\n" stringByAppendingString:digest]];
    hash.font = [NSFont monospacedSystemFontOfSize:10 weight:NSFontWeightRegular];
    hash.selectable = YES;
    hash.frame = NSMakeRect(0, 0, 300, 45);
    alert.accessoryView = hash;
    [NSApp activate];
    return [alert runModal] == NSAlertSecondButtonReturn;
}

static NSDictionary *prepare(NSURL *source, NSURL *work, NSError **error) {
    NSURL *cli = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Application Support/ArmBridge/bin/armbridge"]];
    if (!codeID(cli) || !codeID(child(cli.URLByDeletingLastPathComponent, @"ArmBridgeIPA"))) {
        *error = problem(@"ArmBridge 的 IPA 安裝工具遺失或簽章無效，請重新安裝 ArmBridge。");
        return nil;
    }
    BOOL downloaded = hasQuarantine(source);
    NSURL *snapshot = child(work, @"Input.ipa");
    NSString *hash = snapshotIPA(source, snapshot, error);
    if (!hash) return nil;
    NSString *key = [@"ApprovedIPA." stringByAppendingString:hash];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *downloads = [NSHomeDirectory() stringByAppendingString:@"/Downloads/"];
    BOOL ask = (downloaded || hasQuarantine(source) || [standardURL(source).path hasPrefix:downloads]) &&
               ![defaults boolForKey:key];
    if (ask) {
        NSDictionary *info = ipaCommand(cli, @"inspect", snapshot, error);
        if (!info) return nil;
        if (![info[@"route"] isEqual:@"hao-ios"]) {
            *error = problem(@"此安裝包沒有相容的 iOS 主程式。");
            return nil;
        }
        __block BOOL proceed = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{
            proceed = confirmDownload(source, info, hash);
        });
        if (!proceed) return nil;
    }
    NSDictionary *result = ipaCommand(cli, @"install", snapshot, error);
    if (!result) return nil;
    if (![result[@"app"] isKindOfClass:NSString.class] || ![result[@"app"] isAbsolutePath]) {
        *error = problem(@"安裝工具沒有回傳有效的應用程式位置。");
        return nil;
    }
    NSURL *installed = [NSURL fileURLWithPath:result[@"app"]];
    NSURL *destination = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingString:@"/Applications/ArmBridge"]];
    if (![@[@"installed", @"updated", @"current"] containsObject:result[@"status"]] ||
        ![installed.pathExtension isEqual:@"app"] || ![installed.URLByDeletingLastPathComponent.path isEqual:destination.path] ||
        ![standardURL(installed).path isEqual:installed.path] || !codeID(installed)) {
        *error = problem(@"無法驗證已安裝的相容版。");
        return nil;
    }
    if (ask) [defaults setBool:YES forKey:key];
    return result;
}

static BOOL hasWindow(pid_t pid) {
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *window in windows) {
        if ([window[(__bridge id)kCGWindowOwnerPID] intValue] == pid &&
            [window[(__bridge id)kCGWindowLayer] intValue] == 0) return YES;
    }
    return NO;
}

@interface Opener : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) NSMutableArray<NSURL *> *pending;
- (void)next;
@end

@implementation Opener
- (instancetype)init {
    if ((self = [super init])) _pending = [NSMutableArray array];
    return self;
}

- (void)quitIfIdle {
    if (!self.pending.count && !NSApp.modalWindow) [NSApp terminate:nil];
}

- (void)finish:(NSString *)issue {
    if (issue) showFailure(self.pending.firstObject, issue);
    [self.pending removeObjectAtIndex:0];
    [self next];
}

- (void)watch:(NSRunningApplication *)app remaining:(int)remaining {
    if (app.terminated) {
        [self finish:@"程式在顯示視窗前已結束。可能缺少必要的 iOS 功能或程式庫，請檢查「主控台」的崩潰報告。"];
    } else if (hasWindow(app.processIdentifier)) {
        [self finish:nil];
    } else if (!remaining) {
        [self finish:@"程式已啟動，但 30 秒內未顯示視窗。ArmBridge 已保留執行中的程式。"];
    } else {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC/5), dispatch_get_main_queue(), ^{
            [self watch:app remaining:remaining - 1];
        });
    }
}

- (void)launch:(NSDictionary *)result {
    NSURL *target = [NSURL fileURLWithPath:result[@"app"]];
    NSWorkspaceOpenConfiguration *config = NSWorkspaceOpenConfiguration.configuration;
    config.allowsRunningApplicationSubstitution = NO;
    config.createsNewApplicationInstance = [result[@"status"] isEqual:@"updated"];
    config.promptsUserIfNeeded = YES;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:target configuration:config
                                  completionHandler:^(NSRunningApplication *app, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error || !app) [self finish:error.localizedDescription ?: @"macOS 無法啟動已安裝的程式。"];
            else [self watch:app remaining:150];
        });
    }];
}

- (void)next {
    NSURL *source = self.pending.firstObject;
    if (!source) {
        [self performSelector:@selector(quitIfIdle) withObject:nil afterDelay:2];
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSURL *work = child(NSFileManager.defaultManager.temporaryDirectory, NSUUID.UUID.UUIDString);
            NSError *error = nil;
            NSDictionary *result = nil;
            if ([NSFileManager.defaultManager createDirectoryAtURL:work withIntermediateDirectories:NO
                    attributes:@{NSFilePosixPermissions:@0700} error:&error]) {
                @try { result = prepare(source, work, &error); }
                @finally { [NSFileManager.defaultManager removeItemAtURL:work error:nil]; }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (result) [self launch:result];
                else [self finish:error.localizedDescription]; // nil means the user cancelled.
            });
        }
    });
}

- (void)application:(NSApplication *)sender openURLs:(NSArray<NSURL *> *)urls {
    (void)sender;
    BOOL start = !self.pending.count;
    for (NSURL *url in urls) if (![self.pending containsObject:url]) [self.pending addObject:url];
    if (start) [self next];
}

- (BOOL)applicationOpenUntitledFile:(NSApplication *)sender {
    if (self.pending.count || sender.modalWindow) return YES;
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.allowedContentTypes = @[ipaType()];
    panel.allowsMultipleSelection = YES;
    [sender activate];
    if ([panel runModal] == NSModalResponseOK) [self application:sender openURLs:panel.URLs];
    else [self quitIfIdle];
    return YES;
}
@end

// Only the explicit setup command changes the current user's association.
static int configure(NSString *option) {
    NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    UTType *type = ipaType();
    if (!type) return EX_UNAVAILABLE;
    NSURL *target = NSBundle.mainBundle.bundleURL;
    NSURL *current = [ws URLForApplicationToOpenContentType:type];
    if ([option isEqual:@"--status"]) {
        if (current) puts(current.path.fileSystemRepresentation);
        return [current.path isEqual:target.path] ? 0 : 1;
    }
    if ([option isEqual:@"--restore-default"]) {
        if (![current.path isEqual:target.path]) return EX_NOPERM;
        target = [NSURL fileURLWithPath:@"/System/Library/CoreServices/Applications/iOS App Installer.app"];
    } else if (![option isEqual:@"--make-default"]) return EX_USAGE;
    if ([current.path isEqual:target.path]) return 0;
    [ws setDefaultApplicationAtURL:target toOpenContentType:type completionHandler:^(NSError *error) {
        if (error) fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
        exit(error ? EX_UNAVAILABLE : 0);
    }];
    [NSRunLoop.mainRunLoop run];
    return EX_UNAVAILABLE;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2 && !strncmp(argv[1], "--", 2)) return configure(@(argv[1]));
        NSApplication *app = NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) Opener *delegate = [Opener new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
