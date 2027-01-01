/* The observer has its own process and clock samples. It never reads
 * another process's data and runs only during a concurrent comparison. */
#include <unistd.h>
#include <inttypes.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static volatile sig_atomic_t done;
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

int main(int argc, char **argv)
{
    if (argc != 2) return 1;
    signal(SIGTERM, stop);
    return observe((pid_t)atoi(argv[1]));
}
