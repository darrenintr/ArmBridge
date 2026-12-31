#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#ifndef __arm64__
#error Guest must be arm64
#endif

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        WKWebView *view = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 340, 200) configuration:config];
        // No window, cookies, external resources or navigation.
        __block int result = 0;
        [view evaluateJavaScript:@"document.createElement('div').nodeType + 41"
               completionHandler:^(id value, NSError *error) {
                   result = (!error && [value isEqual:@42]) ? 1 : -1;
               }];
        NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:25];
        while (!result && limit.timeIntervalSinceNow > 0)
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        if (result != 1) {
            fprintf(stderr, "FAIL: WebKit result %d\n", result);
            return 1;
        }
        puts("PASS: ephemeral WebKit DOM and completion callback");
    }
    return 0;
}
