#pragma once
#include "../Runtime/src/app_role.h"
#include <libproc.h>
#include <unistd.h>

/* Diagnostic build only. Cumulative work of this process, including its
 * other threads. Keep the scheduler's CPU ticks separate from main-thread
 * time. A missing or unsupported counter must not look like zero work. */
typedef struct { uint64_t instructions, cycles, cpu_ticks; } interaction_counts;

static inline interaction_counts read_interaction_counts(void)
{
    struct rusage_info_v4 r;
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r)) return (interaction_counts){0};
    return (interaction_counts){r.ri_instructions, r.ri_cycles, r.ri_user_time + r.ri_system_time};
}
