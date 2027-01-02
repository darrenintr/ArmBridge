// Exercise the runtime's actual notification callbacks with a stand-in
// application. Stub the kernel calls so the test never changes task policy.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <mach/mach.h>
#import <sys/resource.h>
#include <dlfcn.h>
#include <assert.h>
#include <stdio.h>

static task_role_t role;
static int writes, background, niceness;

static kern_return_t read_role(task_t task, task_policy_flavor_t flavor, task_policy_t info,
                               mach_msg_type_number_t *count, boolean_t *defaults) {
    assert(task == mach_task_self() && flavor == TASK_CATEGORY_POLICY && !*defaults);
    assert(*count == TASK_CATEGORY_POLICY_COUNT);
    ((task_category_policy_t)info)->role = role;
    return KERN_SUCCESS;
}

static kern_return_t write_role(task_t task, task_policy_flavor_t flavor, task_policy_t info,
                                mach_msg_type_number_t count) {
    assert(task == mach_task_self() && flavor == TASK_CATEGORY_POLICY && count == TASK_CATEGORY_POLICY_COUNT);
    role = ((task_category_policy_t)info)->role;
    writes++;
    return KERN_SUCCESS;
}

static int priority(int which, int who) {
    assert(who == 0);
    return which == PRIO_DARWIN_PROCESS ? background : niceness;
}

static Class input_class(const char *name) {
    if (!strcmp(name, "NSString")) return objc_lookUpClass("LineProbe");
    if (!strcmp(name, "NSTextInputContext") || !strcmp(name, "NSTextView") || !strcmp(name, "NSSpellChecker"))
        return objc_lookUpClass("WindowProbe");
    return objc_lookUpClass(name);
}

static const char *probe_name(Class cls) {
    return cls == objc_lookUpClass("LayoutProbe") ? "_TtGC7SwiftUI13NSHostingViewV4Test4Root_" : class_getName(cls);
}

static dispatch_function_t deviceJob;
static void capture_job(dispatch_queue_t queue, void *context, dispatch_function_t callback) {
    if (queue == dispatch_get_main_queue()) return;
    assert(!context && !deviceJob);
    deviceJob = callback;
}

static bool missingFontKey, missingMode;
static unsigned modeLookups;
static void *input_symbol(void *handle, const char *name) {
    if (!strcmp(name, "$s7SwiftUI13NSHostingViewCMn")) return &deviceJob;
    if (missingFontKey && !strcmp(name, "NSFontAttributeName")) return NULL;
    if (!strcmp(name, "kCFRunLoopDefaultMode")) {
        modeLookups++;
        if (missingMode) return NULL;
    }
    return dlsym(handle, name);
}

#define dispatch_async_f capture_job
#define dlsym input_symbol
#define class_getName probe_name
#define objc_lookUpClass input_class
#define task_policy_get read_role
#define task_policy_set write_role
#define getpriority priority
#import "dock_icon.m"
#undef dlsym
#undef dispatch_async_f

static uintptr_t lastHost;
static unsigned completions;
static bool track_layout(uintptr_t host) { return host == 123 || host == 456; }
static void record_layout(uintptr_t host, uint64_t started) {
    assert(started);
    ++completions;
    lastHost = host;
}
static int linePreparations;
@interface LineProbe : NSObject
@end
@implementation LineProbe
+ (id)stringWithUTF8String:(const char *)string {
    assert(!strcmp(string, "ab"));
    return [[[self alloc] init] autorelease];
}
- (NSRect)boundingRectWithSize:(NSSize)size options:(NSStringDrawingOptions)options
                     attributes:(NSDictionary *)attributes context:(NSStringDrawingContext *)drawing {
    assert(NSEqualSizes(size, NSMakeSize(12, 64)) && options == NSStringDrawingUsesLineFragmentOrigin);
    assert(!drawing);
    if (missingFontKey) assert(!attributes);
    else assert(attributes.count == 1 && [attributes[NSFontAttributeName] isEqual:[NSFont systemFontOfSize:0]]);
    linePreparations++;
    return NSZeroRect;
}
@end

@interface WindowProbe : NSObject
@property NSApplicationActivationPolicy activationPolicy;
@property(getter=isActive) BOOL active;
@property(getter=isHidden) BOOL hidden;
@property(getter=isVisible) BOOL visible;
@property(getter=isEditable) BOOL editable;
@property(getter=isFieldEditor) BOOL fieldEditor;
@property BOOL hasMarkedText, inLiveResize;
@property(getter=isHiddenOrHasHiddenAncestor) BOOL hiddenOrHasHiddenAncestor;
@property(assign) id superview;
@property NSRange selectedRange;
@end

@interface LayoutProbe : NSObject
@property(assign) id window;
@property BOOL needsLayout, inLiveResize;
@property int layouts;
@end
@implementation LayoutProbe
- (void)layoutSubtreeIfNeeded { self.layouts++; self.needsLayout = NO; }
@end
static WindowProbe *context;
static int updates, services;
static BOOL change_focus;
@implementation WindowProbe
- (id)keyWindow { return self; }
- (id)window { return self; }
- (id)firstResponder { return self; }
+ (id)currentInputContext { return context; }
- (id)client { return self; }
- (void)invalidateCharacterCoordinates { ++updates; if (change_focus) context = nil; }
+ (BOOL)sharedSpellCheckerExists { return services > 0; }
+ (id)sharedSpellChecker { ++services; return self; }
@end

/* Pause after this group of idle observers, even when a follow-up has
 * requested another turn. Interpose a change of focus or editor state. */
static void one_idle_turn(void) {
    CFRunLoopObserverRef stop = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopBeforeWaiting,
        false, INT_MAX, ^(CFRunLoopObserverRef token, CFRunLoopActivity activity) {
            CFRunLoopStop(CFRunLoopGetMain());
        });
    CFRunLoopAddObserver(CFRunLoopGetMain(), stop, kCFRunLoopDefaultMode);
    CFRelease(stop);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
}

int main(void) {
    @autoreleasepool {
        prepare_space = track_layout;
        completed_layout = record_layout;
        hao_app_will_layout(789);
        assert(!hao_app_layout_start(789));
        hao_app_will_layout(123);
        assert(!hao_app_layout_start(456));
        uint64_t start = hao_app_layout_start(123);
        assert(start);
        hao_app_did_layout(456, start);
        assert(!completions);
        hao_app_did_layout(123, start);
        hao_app_did_layout(123, start);
        assert(completions == 1 && lastHost == 123);
        hao_app_will_layout(123);
        hao_app_will_layout(456);
        hao_app_did_layout(123, start);
        hao_app_did_layout(456, hao_app_layout_start(456));
        assert(completions == 2 && lastHost == 456);
        completed_layout = NULL;
        prepare_space = NULL;
        // The worker is only scheduled for a top-level editor with UI
        // prefetch enabled. Do not load a GPU in this notification test.
        missingMode = true;
        assert(!when_idle(false, ^{ abort(); }) && modeLookups == 1);
        missingMode = false;
        const char *guest = "/Main.app/Contents/MacOS/Main";
        hao_app_setup(guest, "/Main.app", false, true, true);
        hao_app_setup(guest, "/Main.app", true, false, false);
        hao_app_setup("/Main.app/Contents/Helpers/Child.app/Contents/MacOS/Child",
                      "/Main.app/Contents/Helpers/Child.app", true, false, true);
        hao_app_setup("/Main.app/Contents/XPCServices/Child.xpc/Contents/MacOS/Child",
                      "/Main.app/Contents/XPCServices/Child.xpc", true, false, true);
        assert(!deviceJob);
        hao_app_setup(guest, "/Main.app", true, false, true);
        assert(deviceJob == prepare_editor_devices);
        input_prefetch = false;
        puts("PASS: editor device discovery respects UI opt-out, helpers and XPC services");
        for (role = TASK_UNSPECIFIED; role <= TASK_USER_INIT_APPLICATION; role++) {
            if (role != TASK_NONUI_APPLICATION) assert(!hao_adopt_app_role());
        }
        role = TASK_NONUI_APPLICATION;
        background = 1;
        assert(!hao_adopt_app_role());
        background = 0;
        niceness = 5;
        assert(!hao_adopt_app_role());
        niceness = 0;
        WindowProbe *app = [WindowProbe new];
        observe_role((NSApplication *)app);
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        app.active = YES;
        app.visible = YES;
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        [center postNotificationName:NSApplicationDidBecomeActiveNotification object:app];
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        app.hidden = YES;
        [center postNotificationName:NSApplicationDidBecomeActiveNotification object:app];
        app.hidden = NO;
        app.visible = NO;
        [center postNotificationName:NSApplicationDidBecomeActiveNotification object:app];
        assert(writes == 0);
        app.visible = YES;
        [center postNotificationName:NSWindowDidBecomeKeyNotification object:app];
        assert(writes == 1 && role == TASK_DEFAULT_APPLICATION);
        role = TASK_NONUI_APPLICATION;
        [center postNotificationName:NSApplicationDidBecomeActiveNotification object:app];
        assert(writes == 1 && !NSApp);
        puts("PASS: one UI role request on active visible regular window, other task roles preserved");

        context = app;
        input_prefetch = true;
        app.editable = YES;
        [center postNotificationName:NSWindowDidBecomeKeyNotification object:app];
        assert(!updates && input_scheduled);
        app.hidden = YES;  // lost focus between notification and idle
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
        assert(!updates && !services && !input_scheduled);
        app.hidden = NO;
        app.hasMarkedText = YES;
        assert(!editor_ready((id)app, (id)context, WindowProbe.class));
        app.hasMarkedText = NO;
        app.fieldEditor = YES;
        assert(!editor_ready((id)app, (id)context, WindowProbe.class));
        app.fieldEditor = NO;
        app.inLiveResize = YES;
        assert(!editor_ready((id)app, (id)context, WindowProbe.class));
        app.inLiveResize = NO;
        app.selectedRange = NSMakeRange(1, 0);
        assert(!editor_ready((id)app, (id)context, WindowProbe.class));
        app.selectedRange = NSMakeRange(0, 0);
        assert(!editor_ready((id)app, nil, WindowProbe.class));
        assert(!editor_ready((id)app, (id)context, NSTextView.class));
        [center postNotificationName:NSWindowDidBecomeKeyNotification object:app];
        [center postNotificationName:NSApplicationDidBecomeActiveNotification object:app];
        assert(!updates && !services);
        change_focus = YES;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
        assert(updates == 1 && !input_prefetch && !input_scheduled && !services);
        context = app;
        input_prefetch = true;
        change_focus = NO;
        [center postNotificationName:NSWindowDidBecomeKeyNotification object:app];
        one_idle_turn();
        assert(updates == 2 && !input_prefetch && !input_scheduled && !services);
        app.hasMarkedText = YES;  // composition started between idle phases
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
        assert(!services);
        app.hasMarkedText = NO;
        input_prefetch = true;
        [center postNotificationName:NSWindowDidBecomeKeyNotification object:app];
        one_idle_turn();
        assert(updates == 3 && !input_prefetch && !input_scheduled && !services);
        LayoutProbe *host = [LayoutProbe new];
        host.window = app;
        app.superview = host;
        assert(editor_host((id)app) == (id)host);
        host.needsLayout = YES;
        host.inLiveResize = YES;
        assert(!editor_host((id)app));
        host.inLiveResize = NO;
        app.hiddenOrHasHiddenAncestor = YES;
        assert(!editor_host((id)app));
        app.hiddenOrHasHiddenAncestor = NO;
        assert(editor_host((id)app) == (id)host);
        one_idle_turn();
        assert(services == 1 && !host.layouts);
        app.hasMarkedText = YES;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
        assert(!host.layouts);
        app.hasMarkedText = NO;
        for (int scenario = 0; scenario < 5; scenario++) {
            input_prefetch = YES;
            host.needsLayout = scenario != 3;
            bool didLayout = scenario == 2 || scenario == 4;
            int layouts = host.layouts, prepared = linePreparations;
            [center postNotificationName:NSWindowDidBecomeKeyNotification object:app];
            one_idle_turn();
            one_idle_turn();
            assert(host.layouts == layouts);
            if (scenario == 0) host.needsLayout = NO; // AppKit finished first
            if (scenario == 1) app.superview = nil;
            missingFontKey = scenario == 3;
            assert(linePreparations == prepared);
            one_idle_turn();
            assert(host.layouts == layouts + didLayout);
            assert(linePreparations == prepared + (scenario == 0 || scenario == 3));
            if (scenario == 2) app.hasMarkedText = YES;
            if (scenario == 4) host.needsLayout = YES; // new work after the idle check
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
            missingFontKey = false;
            assert(linePreparations == prepared + (scenario == 0 || scenario == 3));
            assert(host.layouts == layouts + didLayout);
            host.needsLayout = NO;
            app.hasMarkedText = NO;
            app.superview = host;
        }
        assert(!host.needsLayout && services == 1);
        // A quiet key window. No manually driven follow-up turns.
        services = 0;
        input_prefetch = host.needsLayout = YES;
        [center postNotificationName:NSWindowDidBecomeKeyNotification object:app];
        assert(input_scheduled && !services && host.layouts == 2);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
        assert(!input_scheduled && !input_prefetch && services == 1 && host.layouts == 3);
        assert(linePreparations == 3);
        assert(modeLookups == 2); // Retry once, reuse the complete system API on subsequent turns.

        puts("PASS: quiet window prepares spelling, pending editor layout and line breaking before the first event");
        [center postNotificationName:NSWindowDidBecomeKeyNotification object:app];
        assert(!input_scheduled && !NSApp);
        puts("PASS: idle input preparation rechecks the active editor after coordinate invalidation");
    }
    return 0;
}
