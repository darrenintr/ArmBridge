// Exercise the runtime's actual notification callbacks with a stand-in
// application. Stub the kernel calls so the test never changes task policy.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <mach/mach.h>
#import <sys/resource.h>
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
    if (!strcmp(name, "NSTextInputContext") || !strcmp(name, "NSTextView") || !strcmp(name, "NSSpellChecker"))
        return objc_lookUpClass("WindowProbe");
    return objc_lookUpClass(name);
}

#define objc_lookUpClass input_class
#define task_policy_get read_role
#define task_policy_set write_role
#define getpriority priority
#import "dock_icon.m"

@interface WindowProbe : NSObject
@property NSApplicationActivationPolicy activationPolicy;
@property(getter=isActive) BOOL active;
@property(getter=isHidden) BOOL hidden;
@property(getter=isVisible) BOOL visible;
@property(getter=isEditable) BOOL editable;
@property(getter=isFieldEditor) BOOL fieldEditor;
@property BOOL hasMarkedText, inLiveResize;
@property NSRange selectedRange;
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

int main(void) {
    @autoreleasepool {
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
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
        assert(updates == 2 && !input_prefetch && !input_scheduled && services == 1);
        [center postNotificationName:NSWindowDidBecomeKeyNotification object:app];
        assert(!input_scheduled && !NSApp);
        puts("PASS: idle input preparation rechecks the active editor after coordinate invalidation");
    }
    return 0;
}
