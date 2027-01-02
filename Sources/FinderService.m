// Finder's Services menu hands over one explicit selection. Do not change
// LaunchServices defaults, observe unrelated launches, or read the clipboard.
#import <AppKit/AppKit.h>
#import "Inspect.h"

@interface Provider : NSObject
@property(nonatomic) NSUInteger pending;
@end
@implementation Provider
- (void)finishIfIdle {
    if (!self.pending) [NSApp terminate:nil];
}

- (void)armBridgeOpen:(NSPasteboard *)board userData:(NSString *)userData error:(NSString **)error {
    (void)userData;
    NSArray *urls = [board readObjectsForClasses:@[NSURL.class]
                                       options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    NSURL *source = urls.firstObject;
    if (urls.count != 1 || ![@[@"app", @"dmg", @"zip", @"ipa"] containsObject:source.pathExtension.lowercaseString]) {
        if (error) *error = @"請在 Finder 選擇一個 macOS App、DMG、ZIP 或 IPA。";
        return;
    }
    NSURL *tool = [NSURL fileURLWithPath:[NSHomeDirectory()
        stringByAppendingPathComponent:@"Library/Application Support/ArmBridge/bin/armbridge"]];
    NSTask *task = [NSTask new];
    task.executableURL = tool;
    task.arguments = @[@"open", source.path];
    if ([source.pathExtension.lowercaseString isEqual:@"ipa"]) {
        NSString *opener = [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/ArmBridge.app"];
        if ([[NSBundle bundleWithPath:opener].bundleIdentifier isEqual:@"dev.local.ArmBridge.IPAOpener"]) {
            task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
            task.arguments = @[@"-a", opener, source.path];
        }
    }
    task.environment = guestEnvironment();
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    NSPipe *pipe = [NSPipe pipe];
    task.standardError = pipe;
    NSError *issue = nil;
    if (![task launchAndReturnError:&issue]) {
        if (error) *error = issue.localizedDescription;
        return;
    }
    self.pending++;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *log = [pipe.fileHandleForReading readDataToEndOfFile];
        [task waitUntilExit];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (task.terminationReason != NSTaskTerminationReasonExit || task.terminationStatus != 0) {
                NSAlert *alert = [NSAlert new];
                alert.messageText = @"ArmBridge 無法開啟這個項目";
                alert.informativeText = [[NSString alloc] initWithData:log encoding:NSUTF8StringEncoding]
                    ?: @"請在終端使用 armbridge inspect 檢查安裝包。";
                [alert runModal];
            }
            self.pending--;
            [self performSelector:@selector(finishIfIdle) withObject:nil afterDelay:5];
        });
    });
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *application = [NSApplication sharedApplication];
        [application setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) Provider *provider = [Provider new];
        application.servicesProvider = provider;
        [provider performSelector:@selector(finishIfIdle) withObject:nil afterDelay:45];
        [application run];
    }
    return 0;
}
