#pragma once
#include <mach/mach.h>
#include <mach/task_policy.h>
#include <stdbool.h>
#include <sys/resource.h>

/* Main thread only. The offscreen comparison uses this same transition.
 * Leave foreground, background, reniced and otherwise assigned roles alone.
 * Setting a task back to TASK_NONUI_APPLICATION is not supported. */
static inline int hao_app_role(void)
{
    task_category_policy_data_t category = {0};
    mach_msg_type_number_t count = TASK_CATEGORY_POLICY_COUNT;
    boolean_t defaults = FALSE;
    if (task_policy_get(mach_task_self(), TASK_CATEGORY_POLICY, (task_policy_t)&category,
                        &count, &defaults) != KERN_SUCCESS || defaults || count != TASK_CATEGORY_POLICY_COUNT)
        return -1;
    return category.role;
}

/* Only after a regular application actually presents an active window.
 * This is a one-time classification, not a foreground priority override. */
static inline bool hao_adopt_app_role(void)
{
    if (hao_app_role() != TASK_NONUI_APPLICATION || getpriority(PRIO_PROCESS, 0) != 0 ||
        getpriority(PRIO_DARWIN_PROCESS, 0) != 0) return false;
    task_category_policy_data_t category = { .role = TASK_DEFAULT_APPLICATION };
    return task_policy_set(mach_task_self(), TASK_CATEGORY_POLICY, (task_policy_t)&category,
                           TASK_CATEGORY_POLICY_COUNT) == KERN_SUCCESS;
}
