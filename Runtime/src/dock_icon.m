/* A running tile can inherit the architecture badge of the nested ARM
 * bundle. Use artwork from the native wrapper. Keep AppKit optional, and
 * never create an application or change an agent's activation policy. */
#import <AppKit/AppKit.h>
#include "ui_symbols.h"
#import "app_role.h"
#import <objc/runtime.h>
#import <dlfcn.h>
#import <dispatch/dispatch.h>
#import <libproc.h>
#import <sys/stat.h>
#include <time.h>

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

typedef struct {
    __typeof__(&CFRunLoopObserverCreateWithHandler) create;
    __typeof__(&CFRunLoopAddObserver) add;
    __typeof__(&CFRunLoopGetMain) main_loop;
    __typeof__(&CFRelease) release;
    __typeof__(&CFRunLoopWakeUp) wake;
    CFRunLoopMode *mode;
} idle_api;

/* Activation and its follow-ups all run on the main thread. Reuse the
 * system entries across turns, but never retain a partial lookup or pin
 * pointers from an unknown provider in the global fallback. */
static bool idle_functions(idle_api *api) {
    static idle_api cached;
    if (cached.create) { *api = cached; return true; }
    void *cf = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
                      RTLD_NOLOAD | RTLD_LOCAL | RTLD_LAZY);
    void *scope = cf ? cf : RTLD_DEFAULT;
    *api = (idle_api){
        .create = dlsym(scope, "CFRunLoopObserverCreateWithHandler"),
        .add = dlsym(scope, "CFRunLoopAddObserver"),
        .main_loop = dlsym(scope, "CFRunLoopGetMain"),
        .release = dlsym(scope, "CFRelease"),
        .wake = dlsym(scope, "CFRunLoopWakeUp"),
        .mode = dlsym(scope, "kCFRunLoopDefaultMode")
    };
    if (cf) dlclose(cf);
    if (!api->create || !api->add || !api->main_loop || !api->release || !api->mode || !*api->mode)
        return false;
    if (cf && api->wake) cached = *api;
    return true;
}

static bool when_idle(bool follow_up, void (^work)(void)) {
    /* One shot in the default mode only. No work during event tracking,
     * and no observer on subsequent keystrokes or selection changes. */
    idle_api api;
    if (!idle_functions(&api)) return false;
    CFRunLoopObserverRef observer = api.create(NULL, kCFRunLoopBeforeWaiting, false, INT_MAX,
        ^(CFRunLoopObserverRef token, CFRunLoopActivity activity) { work(); });
    if (!observer) return false;
    CFRunLoopRef loop = api.main_loop();
    api.add(loop, observer, *api.mode);
    api.release(observer);
    /* An observer added from BeforeWaiting cannot run until the next
     * turn. On a quiet window the first key could be the event that
     * finally wakes it. Request one more turn for each follow-up only.
     * Pending events still run before the next idle check. */
    if (follow_up && api.wake) api.wake(loop);
    return true;
}

/* Only finish layout already pending on the nearest SwiftUI host of the
 * focused editor. Never dirty a view, query fittingSize, search siblings
 * or force a window-wide pass. Unknown host classes stay on demand. */
static NSView *editor_host(NSView *editor) {
    static const char prefix[] = "_TtGC7SwiftUI13NSHostingView";
    if (editor.hiddenOrHasHiddenAncestor) return nil;
    for (NSView *v = editor.superview; v; v = v.superview) {
        if (strncmp(class_getName(object_getClass(v)), prefix, sizeof prefix - 1)) continue;
        return v.window == editor.window && !v.inLiveResize ? v : nil;
    }
    return nil;
}

/* Prime line breaking only after the editor's host is clean. A short
 * fixed string exercises wrapping without reading, inserting or drawing
 * any text in the editor. Keep AppKit optional for command-line guests. */
static void prepare_line_breaking(void) {
    Class strings = objc_lookUpClass("NSString");
    NSString *sample = [strings stringWithUTF8String:"ab"];
    if (![sample respondsToSelector:@selector(boundingRectWithSize:options:attributes:context:)]) return;
    /* Use the UI font on the same pass. A nil attribute dictionary leaves
     * the first system-font line to be shaped during the first edit. */
    NSString **key = hao_appkit_symbol("NSFontAttributeName");
    NSFont *font = [objc_lookUpClass("NSFont") systemFontOfSize:0];
    NSDictionary *attrs = font && key && *key
        ? [objc_lookUpClass("NSDictionary") dictionaryWithObject:font forKey:*key] : nil;
    (void)[sample boundingRectWithSize:NSMakeSize(12, 64) options:NSStringDrawingUsesLineFragmentOrigin
                           attributes:attrs context:nil];
}

static void schedule_input(NSApplication *app) {
    if (!input_prefetch || input_scheduled || !app.active || app.hidden || !app.keyWindow.visible ||
        app.activationPolicy != NSApplicationActivationPolicyRegular) return;
    input_scheduled = when_idle(false, ^{
        Class contexts = objc_lookUpClass("NSTextInputContext");
        NSTextInputContext *context = [contexts currentInputContext];
        Class text = objc_lookUpClass("NSTextView");
        if (editor_ready(app, context, text)) {
            input_prefetch = false;
            [context invalidateCharacterCoordinates];
            /* Even without automatic correction, AppKit's first
             * didChangeTextInRange: can load the spelling services menu.
             * Leave the next turn available for input and drawing. Only
             * initialize the singleton if this editor is still idle. No
             * timer, check request, or transfer of the editor's text. */
            if (context == [contexts currentInputContext]) when_idle(true, ^{
                if (context != [contexts currentInputContext] || !editor_ready(app, context, text)) return;
                Class checker = objc_lookUpClass("NSSpellChecker");
                if (checker && ![checker sharedSpellCheckerExists]) (void)[checker sharedSpellChecker];
                if (context != [contexts currentInputContext] || !editor_ready(app, context, text)) return;
                NSView *host = editor_host((NSView *)context.client);
                if (host) when_idle(true, ^{
                    if (context != [contexts currentInputContext] || !editor_ready(app, context, text)) return;
                    if (host != editor_host((NSView *)context.client)) return;
                    /* Spend this turn on at most one operation. If AppKit
                     * already finished layout, no fourth observer or wake
                     * is needed. A layout can change focus or dirty the
                     * host again, so keep the full recheck after it. */
                    if (!host.needsLayout) {
                        prepare_line_breaking();
                        return;
                    }
                    [host layoutSubtreeIfNeeded];
                    when_idle(true, ^{
                        if (context != [contexts currentInputContext] || !editor_ready(app, context, text)) return;
                        if (host == editor_host((NSView *)context.client) && !host.needsLayout)
                            prepare_line_breaking();
                    });
                });
            });
        }
        input_scheduled = false;
    });
}

static void observe_role(NSApplication *app) {
    Class centers = objc_lookUpClass("NSNotificationCenter");
    Class queues = objc_lookUpClass("NSOperationQueue");
    NSNotificationCenter *center = [centers defaultCenter];
    NSOperationQueue *main = [queues mainQueue];
    if (!center || !main) return;
    const char *events[] = {"NSApplicationDidBecomeActiveNotification", "NSWindowDidBecomeKeyNotification"};
    for (unsigned i = 0; i < sizeof events / sizeof *events; ++i) {
        NSString **name = hao_appkit_symbol(events[i]);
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
        NSApplication **application = hao_appkit_symbol("NSApp");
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
                    NSString **name = hao_appkit_symbol(events[i]);
                    if (name && *name)
                        [center addObserverForName:*name object:app queue:[queues mainQueue]
                            usingBlock:^(NSNotification *note) { apply_icon(note.object, icon); }];
                }
            }
        }
    }
    free(root);
}

/* The first AppKit input-coordinate update may discover Metal devices
 * synchronously while creating the cursor window. Overlap discovery with
 * the editor's startup. No AppKit objects, driver paths or device choice
 * cross the queue, and a missing framework stays unloaded. */
static void prepare_editor_devices(void *unused) {
    const char *metal = "/System/Library/Frameworks/Metal.framework/Versions/A/Metal";
    void *handle = dlopen(metal, RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD);
    if (!handle) return;
    @autoreleasepool {
        NSArray *(*copy_devices)(void) = dlsym(handle, "MTLCopyAllDevices");
        if (copy_devices) [copy_devices() release];
    }
    dlclose(handle);
}

static bool (*prepare_space)(uintptr_t);
static void (*completed_layout)(uintptr_t, uint64_t);
static uintptr_t pending_host;

void hao_app_will_layout(uintptr_t host) {
    /* Main thread only. This is an identity token, never dereferenced. */
    pending_host = prepare_space && prepare_space(host) ? host : 0;
}

uint64_t hao_app_layout_start(uintptr_t host) {
    if (!completed_layout || !host || host != pending_host) return 0;
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
}

void hao_app_did_layout(uintptr_t host, uint64_t started) {
    if (!completed_layout || !started || !host || host != pending_host) return;
    pending_host = 0;
    completed_layout(host, started);
}

void hao_app_setup(const char *guest, const char *app_root, bool prefetch, bool stats, bool editor) {
    size_t len = strlen(app_root);
    const char *macos = "/Contents/MacOS/";
    if (strncmp(guest, app_root, len) || strncmp(guest + len, macos, strlen(macos)) ||
        strchr(guest + len + strlen(macos), '/')) return;
    if ((prefetch || stats) && !strstr(app_root, ".app/Contents/Helpers/") && !strstr(app_root, ".app/Contents/XPCServices/") &&
        hao_hosting_view_descriptor()) {
        input_prefetch = prefetch;
        if (prefetch && editor)
            dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), NULL, prepare_editor_devices);
        void (*start)(bool, bool) = dlsym(RTLD_DEFAULT, "hao_window_space_start");
        if (start) {
            start(prefetch, stats);
            if (prefetch) {
                prepare_space = dlsym(RTLD_DEFAULT, "hao_window_space_prepare");
                completed_layout = dlsym(RTLD_DEFAULT, "hao_window_space_layout");
            }
        }
    }
    const char *marker = strstr(guest, ".app/Contents/Resources/ArmBridgeOriginal/");
    if (!marker) {
        if (!strstr(app_root, ".app/Contents/Helpers/") && hao_appkit_symbol("NSApp"))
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
