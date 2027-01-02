/* SwiftUI updates both content limits and the frame on each draft height
 * change. On Intel 25G429 those three calls ask WindowServer for the same
 * display's Space four times, synchronously. Only share the answer between
 * these particular sizing paths. Never intercept a guest's own query, menu
 * placement, or a query from a different build of the native frameworks. */
#import <AppKit/AppKit.h>
#include "ui_symbols.h"
#import <objc/runtime.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <mach-o/loader.h>
#include <pthread.h>
#include <stdatomic.h>
#include <time.h>
#include <uuid/uuid.h>

#ifndef SLSManagedDisplayGetCurrentSpace
extern uint64_t SLSManagedDisplayGetCurrentSpace(int, NSString *) __attribute__((weak_import));
extern uint8_t SLSGetSpaceNeedsSafeAperture(int, uint64_t) __attribute__((weak_import));
#endif

/* Main thread owns the snapshot, stats and request. A worker only reads
 * its retained immutable input and publishes its result with a release.
 * No timer, background polling, locking or main queue completion. */
/* Ask for a fresh pair on demand after 4 ms. Expire after 32 ms idle.
 * During continuous layout a slow server can hold the one outstanding
 * refresh. Don't pile a synchronous request on top of it every frame.
 * Limit even this case to 128 ms from the START of the read. A delivered
 * display or Space change always wins, regardless of elapsed time. */
enum { refresh_ns = 4000000, idle_ns = 32000000, expire_ns = 128000000 };
typedef struct {
    int connection;
    NSString *display;
    uint64_t generation, start, space;
    bool has_aperture;
    uint8_t aperture;
} snapshot;
static snapshot current, request;
static bool pending, inside, observing, expect_aperture, measure, on_demand;
static bool before_layout;
static _Atomic bool ready;
static _Atomic uint64_t generation;
static uintptr_t appkit, swiftui;
static uint64_t last_use, last_prepared_use;
static uint64_t hits, misses, refreshes, aperture_hits, aperture_reads, sync_ns, longest_ns, longest_start_ns;
static uint64_t main_ns, slow_queries, early_reads, early_hits, renewals;
/* Correlate the longest repeat RPC with traced input samples on the same
 * monotonic clock. No display identifiers, allocation or I/O during layout. */
static uint64_t idle_misses, expired_misses, pending_misses;
static uint64_t layout_hits, busy_hits, blocked_hits;
/* A layout that actually returned on the updated host can separate two
 * sizing queries even if the intervening edits did not resize the window.
 * Keep a single midpoint, not a rolling timeout. Never retain the view. */
static uintptr_t sized_host, layout_host;
static uint64_t layout_time, layout_generation, prepare_after;
static bool busy_layout, repeated_layout;
/* With --stats only. Keep slow individual reads on the same clock as
 * the guest's STALL rows, including the second, safe-area RPC. */
enum { trace_capacity = 128 };
static struct slow_read {
    uint64_t start, elapsed;
    bool aperture;
} slow_reads[trace_capacity];
static unsigned traced, dropped;
static struct {
    uint64_t start, elapsed, gap, age;
    bool pending, prepared;
} longest_retry;

static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW); }

static void trace_read(uint64_t start, uint64_t elapsed, bool aperture) {
    if (elapsed < 1000000) return;
    if (traced == trace_capacity) { ++dropped; return; }
    slow_reads[traced++] = (struct slow_read){start, elapsed, aperture};
}

static void changed(void) {
    atomic_fetch_add_explicit(&generation, 1, memory_order_release);
}

static bool observe_changes(void) {
    Class centers = objc_lookUpClass("NSNotificationCenter");
    Class workspaces = objc_lookUpClass("NSWorkspace");
    NSNotificationCenter *local = [centers defaultCenter];
    NSNotificationCenter *workspace = [[workspaces sharedWorkspace] notificationCenter];
    if (!local || !workspace) return false;
    const char *events[] = {
        "NSWorkspaceActiveSpaceDidChangeNotification", "NSApplicationDidChangeScreenParametersNotification",
        "NSWindowDidChangeScreenNotification", "NSApplicationDidResignActiveNotification",
        "NSApplicationDidBecomeActiveNotification", "NSWindowWillEnterFullScreenNotification",
        "NSWindowWillExitFullScreenNotification", "NSWindowDidEnterFullScreenNotification",
        "NSWindowDidExitFullScreenNotification", "NSWindowWillStartLiveResizeNotification",
        "NSWindowDidEndLiveResizeNotification"
    };
    for (unsigned i = 0; i < sizeof events / sizeof *events; ++i) {
        NSString **name = hao_appkit_symbol(events[i]);
        if (!name || !*name) return false;
        NSNotificationCenter *center = i ? local : workspace;
        if (![center addObserverForName:*name object:nil queue:nil usingBlock:^(NSNotification *note) {
            changed();
        }]) return false;
    }
    return true;
}

static void refresh(void *unused) {
    @autoreleasepool {
        request.start = now_ns();
        request.space = SLSManagedDisplayGetCurrentSpace(request.connection, request.display);
        if (request.space && request.has_aperture)
            request.aperture = SLSGetSpaceNeedsSafeAperture(request.connection, request.space);
        [request.display release];
    }
    atomic_store_explicit(&ready, true, memory_order_release);
}

/* Include frame matching, observer setup, hits and enqueue costs in the
 * main-thread time. The synchronous part is a subset, not an extra cost. */
static void record_query(uint64_t start, uint64_t reads_before) {
    uint64_t elapsed = now_ns() - start;
    main_ns += elapsed;
    slow_queries += elapsed >= 100000;
    if (reads_before != misses + aperture_reads) {
        sync_ns += elapsed;
        if (elapsed > longest_ns) {
            longest_ns = elapsed;
            longest_start_ns = start;
        }
    }
}

static void queue_refresh(bool early) {
    ++refreshes;
    pending = true;
    before_layout = early;
    request = current;
    [request.display retain];
    atomic_store_explicit(&ready, false, memory_order_relaxed);
    dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), NULL, refresh);
}

/* Main thread only. A notification or a synchronous read may have
 * superseded this request, even after switching back to the old display.
 * A failed result must invalidate the snapshot just like a direct read. */
static bool consume_refresh(void) {
    if (!pending || !atomic_load_explicit(&ready, memory_order_acquire)) return false;
    bool early = before_layout;
    pending = before_layout = false;
    if (request.generation != current.generation) return false;
    current.start = request.start;
    current.space = request.space;
    current.has_aperture = request.has_aperture;
    current.aperture = request.aperture;
    return early;
}

void hao_window_space_layout(uintptr_t host, uint64_t thread_start) {
    if (!host || !pthread_main_np() || !observing || inside || on_demand || !current.space) return;
    if (host != layout_host) return;
    uint64_t at = now_ns();
    uint64_t gap = at - last_use;
    bool busy = gap >= idle_ns;
    if (busy) {
        /* A single history update can itself consume >32 ms of CPU.
         * Only subtract time on this thread inside the matched layout
         * IMP. Waiting, descheduling and work before entry still count
         * towards idle. A nested sizing call disqualifies this interval.
         * Never accumulate CPU time across multiple calls. */
        if (!thread_start || host != sized_host || prepare_after != last_use || gap >= 2 * idle_ns) return;
        uint64_t cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - thread_start;
        if (cpu > gap || gap - cpu >= idle_ns || last_use + cpu <= layout_time) return;
        at = last_use + cpu;
    }
    repeated_layout = !busy && !busy_layout && layout_time > last_use &&
                      layout_generation == current.generation;
    busy_layout = busy;
    layout_time = at;
    layout_generation = current.generation;
}

/* A large root replacement can run past the idle deadline before AppKit
 * asks about the Space. Keep one read in flight, only for a display
 * already seen on a verified sizing path. A hint alone never extends
 * the lifetime of the cached answer. */
static void prepare_read(void) {
    /* A normal refresh adopted while in flight can predate the last
     * sizing query. It cannot cover any future gap >= idle_ns. Once it
     * completes, allow a fresh read at the next root replacement. The
     * new worker necessarily starts after last_use, so later edits
     * cannot cause a chain of speculative reads. */
    if (before_layout && (!atomic_load_explicit(&ready, memory_order_acquire) ||
        request.start > last_use || request.generation != current.generation || !request.space)) return;
    uint64_t gap = now_ns() - last_use;
    /* A long layout can take 28 ms under load. Use the same minimum
     * interval as ordinary refreshes, before the layout consumes the
     * rest of the idle budget. Never refresh per edit in a short burst. */
    if (gap < refresh_ns || gap >= expire_ns ||
        current.generation != atomic_load_explicit(&generation, memory_order_acquire)) return;
    inside = true;
    if (consume_refresh()) ++renewals;
    if (pending) {
        /* The outstanding ordinary request may already be in flight.
         * Count it as preparation only for this generation. The sizing
         * path still checks freshness and activity at consumption. */
        if (request.generation == current.generation) before_layout = true;
    } else if (current.space) {
        ++early_reads;
        queue_refresh(true);
    }
    inside = false;
}

bool hao_window_space_prepare(uintptr_t host) {
    if (!pthread_main_np() || !observing || inside || on_demand) return false;
    if (host != layout_host) {
        layout_host = host;
        sized_host = 0;
        layout_time = 0;
    }
    if (!current.space || !current.display) return false;
    prepare_after = last_use;
    prepare_read();
    return current.space != 0;
}

static uint64_t sizing_space(int connection, NSString *display) {
    bool prepared = consume_refresh();
    uint64_t epoch = atomic_load_explicit(&generation, memory_order_acquire);
    uint64_t start = now_ns();
    uint64_t age = start - current.start;
    uint64_t gap = start - last_use;
    bool recent = gap < idle_ns || (prepared && age < idle_ns);
    /* Keep the original continuous-use cap for a blocked worker only
     * after two distinct same-host completions in the first idle period.
     * A single layout, CPU credit or a late reply cannot do this. */
    bool blocked = pending && before_layout && request.generation == epoch;
    bool active = !recent && layout_time > last_use && start - layout_time < idle_ns &&
                  layout_generation == epoch && sized_host && layout_host == sized_host &&
                  gap < 2 * idle_ns && (prepared || blocked) &&
                  (age < 2 * idle_ns || (blocked && repeated_layout));
    if (layout_time > last_use) sized_host = layout_generation == epoch ? layout_host : 0;
    last_use = start;
    if (current.space && current.generation == epoch && age < expire_ns && (recent || active) &&
        current.connection == connection && current.display == display) {
        ++hits;
        if (active) {
            ++layout_hits;
            if (busy_layout) ++busy_hits;
            if (age >= 2 * idle_ns) ++blocked_hits;
        } else if (gap >= idle_ns) ++early_hits;
        /* The layout itself can take longer than the refresh interval.
         * Let the same burst of frame and content-limit queries share its
         * prepared read. This limits enqueueing only: expiry and invalidation
         * still use the original snapshot, including the worker start time. */
        if (prepared && !active) last_prepared_use = start;
        if (!pending && age >= refresh_ns && start - last_prepared_use >= refresh_ns)
            queue_refresh(false);
        return current.space;
    }
    /* No speculation on a cold, invalidated, failed or expired read.
     * Age starts before the RPC so a delayed reply is never freshened. */
    ++misses;
    sized_host = 0;
    uint64_t ticket = atomic_fetch_add_explicit(&generation, 1, memory_order_acq_rel) + 1;
    uint64_t answer = SLSManagedDisplayGetCurrentSpace(connection, display);
    uint64_t elapsed = now_ns() - start;
    if (measure) trace_read(start, elapsed, false);
    if (measure && current.space && current.generation == epoch &&
        current.connection == connection && current.display == display) {
        if (age >= expire_ns) ++expired_misses;
        else ++idle_misses;
        if (pending) ++pending_misses;
        if (elapsed > longest_retry.elapsed)
            longest_retry = (__typeof__(longest_retry)){start, elapsed, gap, age, pending, prepared};
    }
    NSString *key = answer && elapsed < expire_ns ? [display copy] : nil;
    [current.display release];
    current = (snapshot){.connection = connection, .display = key, .generation = ticket,
                         .start = start, .space = answer};
    return answer;
}

/* AppKit immediately uses the Space ID in a second RPC for the safe area.
 * Never key this just by display: a change of Space invalidates both. */
static uint8_t sizing_aperture(int connection, uint64_t space) {
    uint64_t start = now_ns();
    bool valid = space && space == current.space && connection == current.connection &&
                 current.generation == atomic_load_explicit(&generation, memory_order_acquire) &&
                 start - current.start < expire_ns;
    if (valid && current.has_aperture) {
        ++aperture_hits;
        return current.aperture;
    }
    ++aperture_reads;
    uint8_t answer = SLSGetSpaceNeedsSafeAperture(connection, space);
    if (measure) trace_read(start, now_ns() - start, true);
    if (valid) {
        current.aperture = answer;
        current.has_aperture = true;
    }
    return answer;
}

/* Return PCs, relative to the checked images below. Require BOTH sides
 * of the AppKit/SwiftUI boundary. Missing frames simply use the original. */
static bool sizing_path(void **frames, int n) {
    if (n >= 12 && (uintptr_t)frames[8] == appkit + 0x815a9) {  /* edge tracking */
        uintptr_t caller = (uintptr_t)frames[11] - swiftui;
        return caller == 0x676cb8 || caller == 0x676d1d;
    }
    if (n >= 11 && (uintptr_t)frames[10] == swiftui + 0x6771b5 &&
        (uintptr_t)frames[9] == appkit + 0x28df80) return true;  /* presentation mode */
    return n >= 10 && (uintptr_t)frames[9] == swiftui + 0x6771b5 &&
           (uintptr_t)frames[8] == appkit + 0x28ded3;           /* screen layout rect */
}

static uint64_t window_space(int connection, NSString *display) {
    if (!pthread_main_np() || !appkit || inside)
        return SLSManagedDisplayGetCurrentSpace(connection, display);
    expect_aperture = false;
    if (!display || connection <= 0 || (uintptr_t)__builtin_return_address(0) != appkit + 0x4c01de)
        return SLSManagedDisplayGetCurrentSpace(connection, display);
    uint64_t start = measure ? now_ns() : 0, reads = misses + aperture_reads;
    void *frames[12];
    if (!sizing_path(frames, backtrace(frames, 12)))
        return SLSManagedDisplayGetCurrentSpace(connection, display);
    inside = true;
    if (!on_demand && !observing && !(observing = observe_changes())) appkit = 0;
    uint64_t answer;
    if (observing) answer = sizing_space(connection, display);
    else {
        ++misses;
        uint64_t read_start = measure ? now_ns() : 0;
        answer = SLSManagedDisplayGetCurrentSpace(connection, display);
        if (measure) trace_read(read_start, now_ns() - read_start, false);
    }
    expect_aperture = appkit && answer;
    if (measure) record_query(start, reads);
    inside = false;
    return answer;
}

static uint8_t window_aperture(int connection, uint64_t space) {
    if (!pthread_main_np() || !expect_aperture || inside)
        return SLSGetSpaceNeedsSafeAperture(connection, space);
    expect_aperture = false;
    if ((uintptr_t)__builtin_return_address(0) != appkit + 0x4be0a1)
        return SLSGetSpaceNeedsSafeAperture(connection, space);
    inside = true;
    uint64_t start = measure ? now_ns() : 0, reads = misses + aperture_reads;
    uint8_t answer = sizing_aperture(connection, space);
    if (measure) record_query(start, reads);
    inside = false;
    return answer;
}

#ifndef SLSManagedDisplayGetCurrentSpace
__attribute__((used, section("__DATA,__interpose")))
static const struct { const void *replacement, *original; } space_hooks[] = {
    {window_space, SLSManagedDisplayGetCurrentSpace},
    {window_aperture, SLSGetSpaceNeedsSafeAperture}
};
#endif

static uintptr_t image(const void *symbol, const char *path, const char *id_string) {
    Dl_info info;
    uuid_t uuid;
    if (!symbol || !dladdr(symbol, &info) || !info.dli_fname || strcmp(info.dli_fname, path) ||
        uuid_parse(id_string, uuid)) return 0;
    const struct mach_header_64 *h = info.dli_fbase;
    if (!h || h->magic != MH_MAGIC_64 || h->cputype != CPU_TYPE_X86_64) return 0;
    const struct load_command *cmd = (const void *)(h + 1);
    for (unsigned i = 0; i < h->ncmds; i++) {
        if (cmd->cmd == LC_UUID && cmd->cmdsize == sizeof(struct uuid_command) &&
            !uuid_compare(((const struct uuid_command *)cmd)->uuid, uuid)) return (uintptr_t)h;
        cmd = (const void *)((const char *)cmd + cmd->cmdsize);
    }
    return 0;
}

static void report(void) {
    if (!pthread_main_np()) return;
    fprintf(stderr, "hao-window-space: hits=%llu sync=%llu refresh=%llu aperture_hits=%llu aperture_sync=%llu "
            "sync_us=%.3f max_sync_us=%.3f main_us=%.3f ge_100us=%llu early=%llu early_hits=%llu "
            "max_sync_start_ns=%llu idle_misses=%llu expired_misses=%llu pending_misses=%llu retry_start_ns=%llu "
            "retry_sync_us=%.3f retry_gap_us=%.3f retry_age_us=%.3f retry_pending=%d retry_prepared=%d renewals=%llu "
            "layout_hits=%llu busy_hits=%llu blocked_hits=%llu traced=%u dropped=%u\n",
            hits, misses, refreshes, aperture_hits, aperture_reads, sync_ns / 1000.,
            longest_ns / 1000., main_ns / 1000., slow_queries, early_reads, early_hits,
            longest_start_ns, idle_misses, expired_misses, pending_misses, longest_retry.start, longest_retry.elapsed / 1000.,
            longest_retry.gap / 1000., longest_retry.age / 1000., longest_retry.pending, longest_retry.prepared,
            renewals, layout_hits, busy_hits, blocked_hits, traced, dropped);
    for (unsigned i = 0; i < traced; ++i)
        fprintf(stderr, "hao-window-sync: start_ns=%llu elapsed_ns=%llu kind=%s\n",
                slow_reads[i].start, slow_reads[i].elapsed, slow_reads[i].aperture ? "aperture" : "space");
}

void hao_window_space_start(bool prefetch, bool stats) {
    if (!pthread_main_np()) return;
    uintptr_t skylight = image(SLSManagedDisplayGetCurrentSpace,
            "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight",
            "965F63FC-F704-315B-86B9-D432C002E8FB");
    if (!skylight || (uintptr_t)SLSGetSpaceNeedsSafeAperture != skylight + 0x2ffb88) return;
    swiftui = image(hao_hosting_view_descriptor(),
                    "/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI",
                    "7FF1440F-749F-3B59-B584-0A6C5C491DD3");
    if (!swiftui) return;
    appkit = image(hao_appkit_symbol("NSApp"),
                   "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit",
                   "003D2EF4-059A-32A0-A3FB-BBC5DC4BACCC");
    on_demand = !prefetch;
    measure = stats;
    if (appkit && measure) atexit(report);
}
