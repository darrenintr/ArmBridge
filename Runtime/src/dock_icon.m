/* A running tile can inherit the architecture badge of the nested ARM
 * bundle. Use artwork from the native wrapper. Keep AppKit optional, and
 * never create an application or change an agent's activation policy. */
#import <AppKit/AppKit.h>
#import "app_role.h"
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

/* A translated AppKit process can connect to the window server as a
 * non-UI task before it has a key window. Recheck on activation, never
 * on the event path. Do not create NSApp or request foreground status. */
static void check_app_role(NSApplication *app) {
    static bool checked;
    if (checked || app.activationPolicy != NSApplicationActivationPolicyRegular ||
        !app.active || app.hidden || !app.keyWindow.visible) return;
    checked = true;
    hao_adopt_app_role();
}

/* The first coordinate update can initialize AppKit's input cursor window.
 * After focus and layout settle, refresh only the existing input context of
 * a plain, active editor. Never create/activate one, send an edit, touch a
 * field editor or interrupt marked text. */
static bool input_prefetch, input_scheduled;
static bool editor_ready(NSApplication *app, NSTextInputContext *context, Class textClass) {
    NSWindow *window = app.keyWindow;
    if (!textClass || !context || !app.active || app.hidden || !window.visible ||
        app.activationPolicy != NSApplicationActivationPolicyRegular) return false;
    NSTextView *view = (NSTextView *)window.firstResponder;
    return object_getClass(view) == textClass && view.window == window &&
        context.client == (id)view && !view.fieldEditor && view.editable &&
        !view.inLiveResize && !view.hasMarkedText && NSEqualRanges(view.selectedRange, NSMakeRange(0, 0));
}

static void schedule_input(NSApplication *app) {
    if (!input_prefetch || input_scheduled || !app.active || app.hidden || !app.keyWindow.visible ||
        app.activationPolicy != NSApplicationActivationPolicyRegular) return;
    /* One shot in the default mode only. No work during event tracking,
     * and no observer on subsequent keystrokes or selection changes. */
    __typeof__(&CFRunLoopObserverCreateWithHandler) create = dlsym(RTLD_DEFAULT, "CFRunLoopObserverCreateWithHandler");
    __typeof__(&CFRunLoopAddObserver) add = dlsym(RTLD_DEFAULT, "CFRunLoopAddObserver");
    __typeof__(&CFRunLoopGetMain) main_loop = dlsym(RTLD_DEFAULT, "CFRunLoopGetMain");
    __typeof__(&CFRelease) release = dlsym(RTLD_DEFAULT, "CFRelease");
    CFRunLoopMode *mode = dlsym(RTLD_DEFAULT, "kCFRunLoopDefaultMode");
    if (!create || !add || !main_loop || !release || !mode || !*mode) return;
    CFRunLoopObserverRef observer = create(NULL, kCFRunLoopBeforeWaiting, false, INT_MAX,
        ^(CFRunLoopObserverRef token, CFRunLoopActivity activity) {
            Class contexts = objc_lookUpClass("NSTextInputContext");
            NSTextInputContext *context = [contexts currentInputContext];
            Class text = objc_lookUpClass("NSTextView");
            if (editor_ready(app, context, text)) {
                input_prefetch = false;
                [context invalidateCharacterCoordinates];
                /* Even without automatic correction, AppKit's first
                 * didChangeTextInRange: can synchronously load the
                 * spelling services menu. Only initialize the singleton
                 * at idle. Never request a check or pass it any text.
                 * Cursor setup above may have reentered the run loop. */
                Class checker = objc_lookUpClass("NSSpellChecker");
                if (checker && ![checker sharedSpellCheckerExists] &&
                    context == [contexts currentInputContext] && editor_ready(app, context, text))
                    (void)[checker sharedSpellChecker];
            }
            input_scheduled = false;
        });
    if (!observer) return;
    input_scheduled = true;
    add(main_loop(), observer, *mode);
    release(observer);
}

static void observe_role(NSApplication *app) {
    Class centers = objc_lookUpClass("NSNotificationCenter");
    Class queues = objc_lookUpClass("NSOperationQueue");
    NSNotificationCenter *center = [centers defaultCenter];
    NSOperationQueue *main = [queues mainQueue];
    if (!center || !main) return;
    const char *events[] = {"NSApplicationDidBecomeActiveNotification", "NSWindowDidBecomeKeyNotification"};
    for (unsigned i = 0; i < sizeof events / sizeof *events; ++i) {
        NSString **name = dlsym(RTLD_DEFAULT, events[i]);
        if (name && *name)
            [center addObserverForName:*name object:i ? nil : app queue:main
                usingBlock:^(NSNotification *note) {
                    check_app_role(app);
                    schedule_input(app);
                }];
    }
    check_app_role(app);
    schedule_input(app);
}

/* Both the timing of NSApp creation and the transition from accessory to
 * regular vary across toolkits. Listen for launch/activation on the main
 * queue and keep a bounded retry for late loads of AppKit. */
static void install_ui(void *context) {
    char *root = context;
    static unsigned retries;
    @autoreleasepool {
        NSApplication **application = dlsym(RTLD_DEFAULT, "NSApp");
        if (!application || !*application) {
            if (retries++ < 8) {
                dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 250*NSEC_PER_MSEC),
                                 dispatch_get_main_queue(), root, install_ui);
                return;
            }
        } else {
            NSApplication *app = *application;
            if (!root || !strstr(root, ".app/Contents/Helpers/")) observe_role(app);
            NSImage *icon = root ? wrapper_image(root) : nil;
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

void hao_app_setup(const char *guest, const char *app_root, bool prefetch, bool stats) {
    size_t len = strlen(app_root);
    const char *macos = "/Contents/MacOS/";
    if (strncmp(guest, app_root, len) || strncmp(guest + len, macos, strlen(macos)) ||
        strchr(guest + len + strlen(macos), '/')) return;
    if ((prefetch || stats) && !strstr(app_root, ".app/Contents/Helpers/") && !strstr(app_root, ".app/Contents/XPCServices/") &&
        dlsym(RTLD_DEFAULT, "$s7SwiftUI13NSHostingViewCMn")) {
        input_prefetch = prefetch;
        void (*start)(bool, bool) = dlsym(RTLD_DEFAULT, "hao_window_space_start");
        if (start) start(prefetch, stats);
    }
    const char *marker = strstr(guest, ".app/Contents/Resources/ArmBridgeOriginal/");
    if (!marker) {
        if (!strstr(app_root, ".app/Contents/Helpers/") && dlsym(RTLD_DEFAULT, "NSApp"))
            dispatch_async_f(dispatch_get_main_queue(), NULL, install_ui);
        return;
    }
    size_t n = (size_t)(marker - guest) + 4;
    char executable[PROC_PIDPATHINFO_MAXSIZE];
    if (n >= sizeof executable || proc_pidpath(getpid(), executable, sizeof executable) <= 0 ||
        strncmp(executable, guest, n) || strcmp(executable + n, "/Contents/Helpers/hao")) return;
    executable[n] = 0;
    char *copy = strdup(executable);
    if (copy) dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 500*NSEC_PER_MSEC),
                               dispatch_get_main_queue(), copy, install_ui);
}
