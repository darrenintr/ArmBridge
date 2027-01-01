// Compile this as a real iPhoneOS program, not a simulator or Catalyst app.
#import <UIKit/UIKit.h>
#import <TargetConditionals.h>

#if !defined(__arm64__) || TARGET_OS_SIMULATOR || TARGET_OS_MACCATALYST || !TARGET_OS_IOS
#error "IPA fixture must target an ARM64 iOS device"
#endif

@interface IPADelegate : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation IPADelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) exit(10);
    NSURL *asset = [NSBundle.mainBundle URLForResource:@"Fixture" withExtension:@"txt"];
    NSString *text = [NSString stringWithContentsOfURL:asset encoding:NSUTF8StringEncoding error:nil];
    if (![text isEqual:@"IPA resource"]) exit(11);
    self.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 768, 1024)];
    self.window.rootViewController = [UIViewController new];
    [self.window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 3), dispatch_get_main_queue(), ^{
        if (!self.window.hidden && self.window.windowScene && self.window.bounds.size.width > 0) {
            fprintf(stderr, "PASS: iPhoneOS ARM64 UIKit scene, iPad idiom, resources and callback\n");
            exit(0);
        }
        exit(12);
    });
    return YES;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        alarm(15);
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(IPADelegate.class));
    }
}
