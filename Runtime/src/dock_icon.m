/* A running tile can inherit the architecture badge of the nested ARM
 * bundle. Use artwork from the native wrapper. Keep AppKit optional, and
 * never create an application or change an agent's activation policy. */
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <dispatch/dispatch.h>
#import <libproc.h>
#import <sys/stat.h>

static NSImage *wrapper_image(const char *root) {
    Class strings = objc_lookUpClass("NSString");
    char path[PATH_MAX];
    int n = snprintf(path, sizeof path, "%s/Contents/Resources/Icon.icns", root);
    struct stat st;
    if (n > 0 && n < (int)sizeof path && !lstat(path, &st) && S_ISREG(st.st_mode) &&
        st.st_size > 0 && st.st_size <= 16*1024*1024) {
        Class images = objc_lookUpClass("NSImage");
        NSImage *image = [[images alloc] initWithContentsOfFile:[strings stringWithUTF8String:path]];
        if (image.valid) return [image autorelease];
        [image release];
    }
    /* No separate icns (e.g. an asset catalog). Ask for the *Intel* app
     * icon, not NSBundle.mainBundle, which describes the guest. */
    NSString *outer = [strings stringWithUTF8String:root];
    Class workspaces = objc_lookUpClass("NSWorkspace");
    return outer ? [[workspaces sharedWorkspace] iconForFile:outer] : nil;
}

static void apply_icon(NSApplication *app, NSImage *image) {
    if (app && app.activationPolicy == NSApplicationActivationPolicyRegular &&
        image.valid)
        app.applicationIconImage = image;
}

/* Both the timing of NSApp creation and the transition from accessory to
 * regular vary across toolkits. Listen for launch/activation on the main
 * queue and keep a bounded retry for late loads of AppKit. */
static void install_icon(void *context) {
    char *root = context;
    static unsigned retries;
    @autoreleasepool {
        NSApplication **application = dlsym(RTLD_DEFAULT, "NSApp");
        if (!application || !*application) {
            if (retries++ < 8) {
                dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 250*NSEC_PER_MSEC),
                                 dispatch_get_main_queue(), root, install_icon);
                return;
            }
        } else {
            NSApplication *app = *application;
            NSImage *icon = wrapper_image(root);
            if (icon.valid) {
                apply_icon(app, icon);
                /* The Dock can finish registering the guest after NSApp
                 * accepts the first image. Reassert it once on a later
                 * turn, including when AppKit kept the same image object. */
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500*NSEC_PER_MSEC),
                               dispatch_get_main_queue(), ^{ apply_icon(app, icon); });
                Class centers = objc_lookUpClass("NSNotificationCenter");
                Class queues = objc_lookUpClass("NSOperationQueue");
                NSNotificationCenter *center = [centers defaultCenter];
                const char *events[] = {"NSApplicationDidFinishLaunchingNotification",
                                        "NSApplicationDidBecomeActiveNotification"};
                for (unsigned i = 0; i < sizeof events / sizeof *events; ++i) {
                    NSString **name = dlsym(RTLD_DEFAULT, events[i]);
                    if (name && *name)
                        [center addObserverForName:*name object:app queue:[queues mainQueue]
                            usingBlock:^(NSNotification *note) { apply_icon(note.object, icon); }];
                }
            }
        }
    }
    free(root);
}

void hao_app_dock_icon(const char *guest) {
    const char *marker = strstr(guest, ".app/Contents/Resources/ArmBridgeOriginal/");
    if (!marker) return;
    size_t n = (size_t)(marker - guest) + 4;
    char executable[PROC_PIDPATHINFO_MAXSIZE];
    if (n >= sizeof executable || proc_pidpath(getpid(), executable, sizeof executable) <= 0 ||
        strncmp(executable, guest, n) || strcmp(executable + n, "/Contents/Helpers/hao")) return;
    executable[n] = 0;
    char *copy = strdup(executable);
    if (copy) dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 500*NSEC_PER_MSEC),
                               dispatch_get_main_queue(), copy, install_icon);
}
