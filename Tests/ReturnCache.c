#include "hao/runtime.h"

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum { THREADS = 4, REPEATS = 1000 };

typedef uint64_t (*target_fn)(uint64_t);
uint64_t guest_primary_low(uint64_t);
uint64_t guest_primary_high(uint64_t);
uint64_t guest_evict_first(uint64_t);
uint64_t guest_evict_second(uint64_t);

static target_fn volatile colliding, first, second;
static _Thread_local unsigned callback_depth, callbacks;

static unsigned slot(uintptr_t pc)
{
    return (pc >> 2) & (HAO_JIT_JC_SLOTS - 1);
}

static unsigned victim(uintptr_t pc)
{
    return ((pc >> 2) ^ (pc >> 13)) & (HAO_JIT_JC_VICTIMS - 1);
}

static void check(int ok, const char *stage)
{
    if (ok) return;
    fprintf(stderr, "FAIL: return cache %s\n", stage);
    exit(1);
}

static int compare(const void *lhs, const void *rhs)
{
    int result = *(const int *)lhs - *(const int *)rhs;
    callbacks++;
    if (callback_depth++ == 0) {
        int inner[] = {12, 6};
        qsort(inner, 2, sizeof(inner[0]), compare);
        check(inner[0] == 6 && inner[1] == 12, "nested qsort");
    }
    callback_depth--;
    return result;
}

static void sort_pair(void)
{
    int pair[] = {3, 1};
    qsort(pair, 2, sizeof(pair[0]), compare);
    check(pair[0] == 1 && pair[1] == 3, "outer qsort");
}

static void *run(void *unused)
{
    (void)unused;
    sort_pair();
    /* Fill the primary slot, evicting the cached callback return target. */
    for (unsigned i = 0; i < 4; i++)
        check(colliding(i) == i + 1, "primary collision");
    sort_pair();
    /* Evict a translation from another slot into the return's victim index. */
    for (unsigned i = 0; i < REPEATS; i++) {
        check(first(i) == i + 2, "victim collision");
        check(second(i) == i + 3, "victim replacement");
        sort_pair();
    }
    check(callbacks == (2 + REPEATS) * 2, "callback count");
    return NULL;
}

int main(void)
{
    uintptr_t low = (uintptr_t)guest_primary_low;
    uintptr_t high = (uintptr_t)guest_primary_high;
    uintptr_t primary = slot(low) == slot(HAO_RETURN_MAGIC) ? low : high;
    uintptr_t base = (uintptr_t)guest_evict_first;
    uintptr_t next = (uintptr_t)guest_evict_second;
    /* The image may slide by 4 KiB. One of the two primary targets matches
     * after loading. Select an eviction target by the loaded victim hash. */
    unsigned offset = 4 * (victim(base) ^ victim(HAO_RETURN_MAGIC));
    check(slot(primary) == slot(HAO_RETURN_MAGIC), "primary layout");
    check(slot(base + offset) == slot(next + offset) &&
          slot(base + offset) != slot(primary) &&
          victim(base + offset) == victim(HAO_RETURN_MAGIC), "victim layout");
    colliding = (target_fn)primary;
    first = (target_fn)(base + offset);
    second = (target_fn)(next + offset);

    pthread_t threads[THREADS];
    for (unsigned i = 0; i < THREADS; i++)
        check(pthread_create(&threads[i], NULL, run, NULL) == 0, "pthread_create");
    for (unsigned i = 0; i < THREADS; i++)
        check(pthread_join(threads[i], NULL) == 0, "pthread_join");
    printf("PASS: %u nested native-to-guest callbacks across %u threads with primary and victim collisions\n",
           THREADS * (2 + REPEATS) * 2, THREADS);
    return 0;
}
