// Compile this as a real iPhoneOS program, not a simulator or Catalyst app.
#import <UIKit/UIKit.h>
#import <TargetConditionals.h>

#if !defined(__arm64__) || TARGET_OS_SIMULATOR || TARGET_OS_MACCATALYST || !TARGET_OS_IOS
#error "IPA fixture must target an ARM64 iOS device"
#endif

#ifdef IPA_LIBRARIES
#import <dlfcn.h>
extern int ipaFramework(void);
extern void ipaDeviceGraphics(void);
extern void ipaFixedGraphics(void);
extern void ipaDeviceABI(void);
extern UIViewController *ipaGraphicsController(void);
extern void ipaVerifyFrames(UIViewController *controller);
#endif

@interface IPADelegate : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation IPADelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) exit(10);
#ifdef IPA_LIBRARIES
    NSURL *frameworks = NSBundle.mainBundle.privateFrameworksURL;
    NSURL *file = [frameworks URLByAppendingPathComponent:@"ProbeKit.framework/Message.txt"];
    if (![NSFileManager.defaultManager fileExistsAtPath:file.path]) exit(15);
    void *kit = dlopen("ProbeKit.framework/ProbeKit", RTLD_LAZY | RTLD_LOCAL);
    if (!kit || !dlsym(kit, "ipaFramework")) exit(16);
    dlclose(kit);
    ipaDeviceGraphics();
    ipaFixedGraphics();
    ipaDeviceABI();
    int result = ipaFramework();
    if (result != 42) {
        fprintf(stderr, "IPA framework returned %d\n", result);
        exit(13);
    }
#endif
    NSURL *asset = [NSBundle.mainBundle URLForResource:@"Fixture" withExtension:@"txt"];
    CFBundleRef bundle = CFBundleGetMainBundle();
    if (!bundle || bundle != CFBundleGetMainBundle()) exit(19);
    NSURL *resource = CFBridgingRelease(CFBundleCopyResourceURL(bundle, CFSTR("Fixture"), CFSTR("txt"), NULL));
    if (![resource.URLByStandardizingPath isEqual:asset.URLByStandardizingPath]) exit(20);
    NSString *text = [NSString stringWithContentsOfURL:asset encoding:NSUTF8StringEncoding error:nil];
    if (![text isEqual:@"IPA resource"]) exit(11);
    self.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 768, 1024)];
#ifdef IPA_LIBRARIES
    self.window.rootViewController = ipaGraphicsController();
#else
    self.window.rootViewController = [UIViewController new];
#endif
    [self.window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!self.window.hidden && self.window.windowScene && self.window.bounds.size.width > 0) {
#ifdef IPA_LIBRARIES
            ipaVerifyFrames(self.window.rootViewController);
            fprintf(stderr, "PASS: iPhone-only IPA with ARM64 framework, resource and transitive dylib\n");
#else
            fprintf(stderr, "PASS: iPhoneOS ARM64 UIKit scene, iPad idiom, resources and callback\n");
#endif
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
