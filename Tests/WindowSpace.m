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

/* The worker captured its start before the last sizing query. Model
 * its delayed publication on the controlled clock after the next edit. */
static void delayed_refresh(NSString *display, uint64_t answer) {
    tick += refresh_ns;
    uint64_t old = current.space;
    assert(sizing_space(2, display) == old && job && !before_layout);
    uint64_t issued = tick;
    tick += 1000000;
    assert(sizing_space(2, display) == old);
    tick += 5000000;
    hao_window_space_prepare(123);
    assert(job && before_layout);
    uint64_t now = tick;
    reply = answer;
    tick = issued;
    complete();
    tick = now;
}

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

        // A long root update crosses the idle deadline. Only a completed
        // recent read for this display can avoid the blocking fallback.
        observing = true;
        assert(sizing_aperture(2, 11));
        tick += idle_ns / 2;
        on_demand = true;
        hao_window_space_prepare(123);
        assert(!job);
        on_demand = false;
        hao_window_space_prepare(123);
        assert(job && before_layout);
        reply = 12;
        complete();
        hao_window_space_prepare(123);
        assert(!job && early_reads == 1);
        tick += idle_ns / 2 + 1;
        int previous = calls, apertures = aperture_calls;
        assert(sizing_space(2, b) == 12 && calls == previous && early_hits == 1);
        assert(!sizing_aperture(2, 12) && aperture_calls == apertures);
        // The first use may already be older than refresh_ns. Do not
        // queue a second read for this burst of frame and limit queries.
        assert(!job && sizing_space(2, b) == 12 && !job);
        tick += refresh_ns - 1;
        assert(sizing_space(2, b) == 12 && !job);
        ++tick;
        assert(sizing_space(2, b) == 12 && job);
        // An ordinary refresh is ready. Allow only one additional request.
        complete();
        tick += idle_ns / 2;
        hao_window_space_prepare(123);
        assert(job && early_reads == 2);
        hao_window_space_prepare(123);
        tick += idle_ns;
        reply = 13;
        assert(sizing_space(2, b) == 13 && calls == previous + 2);
        // Late, invalidated, failed and mismatched results must not leak.
        reply = 14;
        complete();
        assert(sizing_space(2, b) == 13);
        for (int scenario = 0; scenario < 4; ++scenario) {
            tick += idle_ns / 2;
            hao_window_space_prepare(123);
            assert(job);
            reply = scenario == 0 ? 0 : 15;
            complete();
            if (scenario == 1) changed();
            tick += scenario == 2 ? idle_ns : idle_ns / 2;
            reply = 16 + scenario;
            previous = calls;
            assert(sizing_space(2, scenario == 3 ? a : b) == reply && calls == previous + 1);
            assert(early_hits == 1 && !job);
        }
        tick += expire_ns;
        hao_window_space_prepare(123);
        assert(!job);
        // A 5 ms lead and 28 ms layout cross the idle deadline. Keep
        // rapid edits off the queue for at least one refresh interval.
        reply = 21;
        assert(sizing_space(2, b) == 21);
        tick += refresh_ns - 1;
        hao_window_space_prepare(123);
        assert(!job);
        tick += 1000001;
        hao_window_space_prepare(123);
        assert(job && before_layout);
        reply = 22;
        complete();
        previous = calls;
        tick += 28000000;
        assert(sizing_space(2, b) == 22 && calls == previous && !job);
        // A normal read is still in flight when the next update begins.
        // Reuse the one worker only if it completes within the budget.
        tick += refresh_ns;
        assert(sizing_space(2, b) == 22 && job && !before_layout);
        tick += 2 * refresh_ns;
        hao_window_space_prepare(123);
        assert(before_layout && job);
        reply = 23;
        complete();
        tick += 25000000;
        assert(sizing_space(2, b) == 23 && calls == previous + 1 && !job);
        tick += refresh_ns;
        assert(sizing_space(2, b) == 23 && job);
        tick += 2 * refresh_ns;
        hao_window_space_prepare(123);
        assert(before_layout && job);
        complete();
        tick += idle_ns;
        reply = 24;
        measure = true;
        latency = 12000000;
        uint64_t start = tick;
        assert(sizing_space(2, b) == 24 && calls == previous + 3 && !job);
        assert(idle_misses == 1 && !expired_misses && !pending_misses);
        assert(longest_retry.start == start && longest_retry.elapsed == latency &&
               longest_retry.gap == idle_ns + 2 * refresh_ns && longest_retry.age == idle_ns &&
               longest_retry.prepared && !longest_retry.pending);
        // A stalled ordinary read at the hard deadline is a different
        // miss. A shorter retry must not overwrite the slow interval.
        latency = 0;
        assert(sizing_space(2, b) == 24 && job);
        tick += expire_ns;
        reply = 25;
        assert(sizing_space(2, b) == 25);
        assert(expired_misses == 1 && pending_misses == 1 && longest_retry.start == start);
        complete();
        changed();
        latency = 15000000;
        assert(sizing_space(2, b) == 25);
        assert(idle_misses == 1 && expired_misses == 1 && longest_retry.start == start);

        // Several root replacements but no intervening size change.
        // A read started after the last sizing query is never replaced.
        latency = 0;
        reply = 26;
        hao_window_space_prepare(123);
        assert(job && before_layout);
        complete();
        tick += 15000000;
        hao_window_space_prepare(123);
        assert(!job && !renewals && sizing_space(2, b) == 26);
        // Replay a 35 ms gap with a 36 ms old ordinary read. A fresh
        // request before the 21 ms layout avoids a synchronous retry.
        delayed_refresh(b, 26);
        tick += 9000000;
        hao_window_space_prepare(123);
        assert(job && before_layout && renewals == 1);
        reply = 27;
        complete();
        tick += 10000000;
        hao_window_space_prepare(123);
        assert(!job && renewals == 1);
        tick += 11000000;
        previous = calls;
        assert(sizing_space(2, b) == 27 && calls == previous && !job);

        // A late replacement may not extend the first result's lifetime,
        // undo invalidation, or conceal a failed read.
        for (int scenario = 0; scenario < 4; ++scenario) {
            delayed_refresh(b, 30);
            tick += 7000000;
            hao_window_space_prepare(123);
            assert(job && before_layout);
            if (scenario == 2) changed();
            if (scenario == 3) {
                reply = 0;
                complete();
            }
            tick += scenario == 1 ? 20000000 : 10000000;
            reply = 31;
            previous = calls;
            assert(sizing_space(2, b) == (scenario ? 31 : 30));
            assert(calls == previous + (scenario != 0));
            if (job) complete();
            assert(sizing_space(2, b) == 31 && !job);
        }
        // 37 ms since sizing, 32 ms since preparation. Reproduce a
        // busy server (pending) and a completed but too old refresh.
        // Both need a confirmed layout on each side of the earlier size.
        enum { blocked, completed, missing, switched, idle, invalidated, connection,
               display, failed, old, late, switchedBack, unpaired, scenarios };
        for (int scenario = 0; scenario < scenarios; ++scenario) {
            changed();
            reply = 40;
            assert(sizing_space(2, b) == 40 && !job);
            ++tick;
            hao_window_space_prepare(123);
            if (scenario != unpaired) hao_window_space_layout(123, 0);
            assert(sizing_space(2, b) == 40 && !job);
            tick += 5000000;
            hao_window_space_prepare(123);
            assert(job && before_layout);
            if (scenario == completed || scenario == failed) {
                reply = scenario == completed ? 41 : 0;
                complete();
            }
            tick += scenario == late ? idle_ns - 5000000 : 13000000;
            if (scenario != missing) hao_window_space_layout(123, 0);
            if (scenario == switched || scenario == switchedBack) {
                hao_window_space_prepare(456);
                if (scenario == switchedBack) hao_window_space_prepare(123);
            }
            tick += scenario == idle ? idle_ns : 19000000;
            if (scenario == invalidated) changed();
            if (scenario == old) current.start = tick - 2 * idle_ns;
            reply = 42;
            previous = calls;
            uint64_t answer = sizing_space(scenario == connection ? 1 : 2, scenario == display ? a : b);
            assert(answer == (scenario == blocked ? 40 : scenario == completed ? 41 : 42));
            assert(calls == previous + (scenario > completed));
            if (job) complete();
        }
        assert(layout_hits == 2);
        // Reproduce the 124.418 ms stall. The final sizing call came
        // 47.107 ms after its predecessor. 32.139 ms was layout CPU.
        // The same wall time spent asleep must still cause a real read.
        for (int scenario = 0; scenario < 8; ++scenario) {
            changed();
            reply = 50;
            assert(sizing_space(2, b) == 50 && !job);
            ++tick;
            assert(hao_window_space_prepare(123));
            hao_window_space_layout(123, 0);
            assert(sizing_space(2, b) == 50 && !job);
            tick += 13000000;
            assert(hao_window_space_prepare(123) && job);
            if (scenario != 1) {
                reply = 51;
                complete();
            }
            tick += 32626921;
            uint64_t cpu = scenario == 2 ? 1000000 : 32139000;
            if (scenario == 3) cpu = 47106898 - idle_ns; // exactly idle by the query
            if (scenario == 4) ++last_use; // nested sizing
            if (scenario == 5) cpu = 50000000; // invalid CPU clock
            hao_window_space_layout(123, tick - cpu);
            if (scenario == 6) changed();
            tick += scenario == 7 ? 2 * idle_ns - 45626921 : 1479977;
            previous = calls;
            reply = 52;
            assert(sizing_space(2, b) == (scenario == 0 ? 51 : scenario == 1 ? 50 : 52));
            assert(calls == previous + (scenario > 1));
            if (job) complete();
        }
        assert(layout_hits == 4 && busy_hits == 2);
        // 100.455 ms synchronous retry with a worker still in flight.
        // The previous answer was 84.441 ms old, but several independent
        // edits had actually completed layout during a 42.389 ms gap.
        for (int scenario = 0; scenario < 6; ++scenario) {
            changed();
            reply = 60;
            assert(sizing_space(2, b) == 60 && !job);
            ++tick;
            assert(hao_window_space_prepare(123));
            hao_window_space_layout(123, 0);
            assert(sizing_space(2, b) == 60 && !job);
            current.start = tick - (84441023 - 42389260);
            tick += 8000000;
            assert(hao_window_space_prepare(123) && job);
            if (scenario != 1) hao_window_space_layout(123, 0);
            tick += 16000000;
            assert(hao_window_space_prepare(123));
            hao_window_space_layout(123, 0);
            tick += scenario == 2 ? idle_ns : 18389260;
            if (scenario == 3) current.start = tick - expire_ns;
            if (scenario == 4) changed();
            if (scenario == 5) {
                complete();
                request.start = current.start; // late result, no longer blocked
            }
            previous = calls;
            reply = 61;
            assert(sizing_space(2, b) == (scenario ? 61 : 60));
            assert(calls == previous + (scenario != 0));
            if (job) complete();
        }
        assert(layout_hits == 5 && blocked_hits == 1);
        assert(traced == 2 && slow_reads[0].start == start && slow_reads[0].elapsed == 12000000 &&
               !slow_reads[0].aperture);
        trace_read(10, 999999, true);
        assert(traced == 2);
        for (unsigned i = 2; i <= trace_capacity; ++i) trace_read(i, 1000000, true);
        assert(traced == trace_capacity && dropped == 1 && slow_reads[2].aperture &&
               slow_reads[trace_capacity - 1].start == trace_capacity - 1);
        puts("PASS: bounded Space reuse across same-host layouts and slow RPC trace limits");
        puts("PASS: pre-layout Space reads respect display, generation, failure and idle limits");
        puts("PASS: window sizing callers, bounded refresh, stale results, Space and display changes");
    }
}
