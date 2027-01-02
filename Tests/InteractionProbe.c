/* The observer has its own process and clock samples. It never reads
 * another process's data and runs only during a concurrent comparison. */
#include <unistd.h>
#include <inttypes.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <signal.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static _Atomic sig_atomic_t done;
static void stop(int sig) { (void)sig; done = 1; }

static int observe(pid_t parent)
{
    mach_timebase_info_data_t tb;
    struct rusage_info_v4 prev, cur;
    pid_t pid = getpid();
    if (mach_timebase_info(&tb) != KERN_SUCCESS ||
        proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&prev)) return 1;
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    while (!done && getppid() == parent) {
        usleep(2000);
        uint64_t end = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&cur)) return 1;
        if (end - start >= 5000000) {
            uint64_t cpu = (cur.ri_user_time - prev.ri_user_time) + (cur.ri_system_time - prev.ri_system_time);
            uint64_t runnable = cur.ri_runnable_time - prev.ri_runnable_time;
            printf("%" PRIu64 " %" PRIu64 " %" PRIu64 " %" PRIu64 "\n",
                   start, end, cpu * tb.numer / tb.denom, runnable * tb.numer / tb.denom);
        }
        start = end;
        prev = cur;
    }
    return fflush(stdout) != 0;
}

/* Opt-in contention control. Keep these threads out of the observer's
 * own CPU accounting as well as both measured processes. Each touches a
 * private 8 MiB working set. The shell waits for all of them before exec. */
static atomic_uint ready;
static void *worker(void *arg)
{
    enum { words = 1 << 20 };
    uint64_t *data = malloc(words * sizeof *data);
    if (!data) abort();
    uint64_t x = (uintptr_t)arg + 1;
    for (unsigned i = 0; i < words; ++i) data[i] = i ^ 0x7654321u;
    atomic_fetch_add(&ready, 1);
    while (!atomic_load_explicit(&done, memory_order_relaxed)) {
        for (unsigned i = 0; i < 4096; ++i) {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            data[x & (words - 1)] += x;
        }
    }
    uint64_t sum = 0;
    for (unsigned i = 0; i < words; ++i) sum += data[i];
    free(data);
    return (void *)(uintptr_t)sum;
}

static int load(pid_t parent, unsigned count)
{
    pthread_t threads[4];
    if (!count || count > 4) return 1;
    for (unsigned i = 0; i < count; ++i)
        if (pthread_create(&threads[i], NULL, worker, (void *)(uintptr_t)i)) return 1;
    while (atomic_load(&ready) != count && !done && getppid() == parent) usleep(1000);
    if (!done && getppid() == parent) {
        printf("Load workers=%u private_MiB=8\n", count);
        fflush(stdout);
    }
    while (!done && getppid() == parent) usleep(10000);
    atomic_store(&done, 1);
    for (unsigned i = 0; i < count; ++i) pthread_join(threads[i], NULL);
    return 0;
}

int main(int argc, char **argv)
{
    if (argc != 2 && argc != 3) return 1;
    signal(SIGTERM, stop);
    pid_t parent = (pid_t)atoi(argv[1]);
    if (argc == 3) return load(parent, (unsigned)atoi(argv[2]));
    return observe(parent);
}
