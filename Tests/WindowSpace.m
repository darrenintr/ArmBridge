// Exercise the production cache with a controlled clock, fake WindowServer
// and manually completed requests. This does not change the user's Space.
#import <AppKit/AppKit.h>
#import <assert.h>
#import <dispatch/dispatch.h>
#include <time.h>

static uint64_t tick, latency, reply;
static int calls;
static int aperture_calls;
static void *context;
static dispatch_function_t job;

static uint64_t mock_space(int connection, NSString *display) {
    assert(connection > 0 && display);
    ++calls;
    tick += latency;
    return reply;
}

static uint8_t mock_aperture(int connection, uint64_t space) {
    ++aperture_calls;
    return space & 1;
}

static void enqueue(dispatch_queue_t queue, void *arg, dispatch_function_t callback) {
    assert(queue && !job);
    job = callback;
    context = arg;
}

static void complete(void) {
    assert(job);
    job(context);
    job = NULL;
}

#define clock_gettime_nsec_np(clock) tick
#define dispatch_async_f enqueue
#define SLSManagedDisplayGetCurrentSpace mock_space
#define SLSGetSpaceNeedsSafeAperture mock_aperture
#include "../Runtime/src/window_space.m"

int main(void) {
    @autoreleasepool {
        appkit = 0x10000000;
        swiftui = 0x20000000;
        void *stack[12] = {0};
        assert(!sizing_path(stack, 12));
        stack[8] = (void *)(appkit + 0x815a9);
        stack[11] = (void *)(swiftui + 0x676cb8);
        assert(sizing_path(stack, 12) && !sizing_path(stack, 11));
        stack[11] = (void *)(swiftui + 0x676d1d);
        assert(sizing_path(stack, 12));
        stack[8] = NULL;
        stack[9] = (void *)(appkit + 0x28df80);
        stack[10] = (void *)(swiftui + 0x6771b5);
        assert(sizing_path(stack, 11) && !sizing_path(stack, 10));
        stack[8] = (void *)(appkit + 0x28ded3);
        stack[9] = stack[10];
        assert(sizing_path(stack, 10) && !sizing_path(stack, 9));
        ++swiftui;
        assert(!sizing_path(stack, 10));

        NSString *a = @"screen A", *b = @"screen B";
        reply = 1;
        assert(sizing_space(1, a) == 1 && calls == 1);
        assert(sizing_aperture(1, 1) && sizing_aperture(1, 1) && aperture_calls == 1);
        assert(!sizing_aperture(1, 2) && aperture_calls == 2);
        assert(window_aperture(1, 1) && aperture_calls == 3);
        assert(window_space(1, a) == 1 && calls == 2); // unrelated caller
        tick += refresh_ns - 1;
        reply = 2;
        assert(sizing_space(1, a) == 1 && !job);
        ++tick;
        assert(sizing_space(1, a) == 1 && job);
        assert(sizing_space(1, a) == 1 && refreshes == 1 && calls == 2);
        complete();
        assert(sizing_space(1, a) == 2 && calls == 3);
        assert(!sizing_aperture(1, 2) && aperture_calls == 4);
        reply = 3;
        assert(sizing_space(2, a) == 3 && calls == 4);
        assert(sizing_space(2, b) == 3 && calls == 5);
        tick += idle_ns;
        reply = 4;
        assert(sizing_space(2, b) == 4 && calls == 6);

        // Change while a request is running. Supersede it synchronously
        // and ensure the late completion cannot overwrite the new result.
        tick += refresh_ns;
        assert(sizing_space(2, b) == 4 && job);
        changed();
        reply = 5;
        assert(sizing_space(2, b) == 5);
        reply = 6;
        complete();
        assert(sizing_space(2, b) == 5);
        tick += refresh_ns;
        assert(sizing_space(2, b) == 5 && job);
        latency = expire_ns;
        complete();
        reply = 7;
        assert(sizing_space(2, b) == 7);
        latency = 0;
        reply = 0;
        assert(sizing_space(2, b) == 0); // slow synchronous reply not reused
        reply = 8;
        assert(sizing_space(2, b) == 8); // failed query not reused

        assert(observe_changes());
        [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidChangeScreenParametersNotification object:nil];
        reply = 9;
        assert(sizing_space(2, b) == 9);
        [NSWorkspace.sharedWorkspace.notificationCenter postNotificationName:NSWorkspaceActiveSpaceDidChangeNotification object:nil];
        reply = 10;
        assert(sizing_space(2, b) == 10);
        // Model a blocked worker during continuous use. One request,
        // no unbounded reuse even with notifications held up.
        reply = 11;
        for (unsigned i = 1; i < expire_ns / refresh_ns; ++i) {
            tick += refresh_ns;
            assert(sizing_space(2, b) == 10 && job);
        }
        tick += refresh_ns;
        assert(sizing_space(2, b) == 11);
        reply = 12;
        complete();
        assert(sizing_space(2, b) == 11);
        puts("PASS: window sizing callers, bounded refresh, stale results, Space and display changes");
    }
}
