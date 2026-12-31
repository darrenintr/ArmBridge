#include <dlfcn.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

enum {
    FIRST_BOUNDARY = 262144,
    SECOND_BOUNDARY = 524288,
    TIMED_THUNKS = 450000,
};

static void *load_symbol(void *library, const char *name)
{
    void *symbol = dlsym(library, name);
    if (!symbol) {
        fprintf(stderr, "%s: %s\n", name, dlerror());
        exit(1);
    }
    return symbol;
}

static uint64_t guest_target(size_t index)
{
    /* Unique guest addresses for allocating and looking up thunks. */
    return UINT64_C(0x100000000) + index * UINT64_C(4);
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "usage: %s /path/to/libhao.dylib\n", argv[0]);
        return 2;
    }
    void *library = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        fprintf(stderr, "%s: %s\n", argv[1], dlerror());
        return 1;
    }
    bool (*thunk_range)(uint64_t *, uint64_t *) = load_symbol(library, "hao_thunk_range");
    uint64_t (*thunk_for)(uint64_t) = load_symbol(library, "hao_thunk_for");
    uint64_t (*thunk_target)(uint64_t) = load_symbol(library, "hao_thunk_target");
    uint64_t (*sig_thunk)(uint64_t, void *) = load_symbol(library, "hao_sig_thunk");
    uint64_t (*sig_thunk_target)(uint64_t) = load_symbol(library, "hao_sig_thunk_target");
    uint64_t (*sig_thunk_sig)(uint64_t) = load_symbol(library, "hao_sig_thunk_sig");

    uint64_t low, high;
    /* Infer the stride so the same test can compare the older runtime. */
    uint64_t a = thunk_for(guest_target(0)), b = thunk_for(guest_target(1));
    if (!thunk_range(&low, &high) || high <= low || a != low || b <= a ||
        (b - a != 16 && b - a != 32) || (high - low) % (b - a)) {
        fprintf(stderr, "could not determine the reserved plain thunk capacity\n");
        return 1;
    }
    size_t capacity = (high - low) / (b - a);
    size_t count = capacity > SECOND_BOUNDARY ? capacity + 1 : SECOND_BOUNDARY + 1;
    uint64_t *entries = calloc(count, sizeof *entries);
    if (!entries) {
        perror("calloc thunk entries");
        return 1;
    }

    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    for (size_t i = 0; i < TIMED_THUNKS; i++) entries[i] = thunk_for(guest_target(i));
    uint64_t duration_ns = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start;
    for (size_t i = TIMED_THUNKS; i < count; i++) entries[i] = thunk_for(guest_target(i));

    for (size_t i = 0; i < count; i++) {
        uint64_t entry = entries[i];
        uint64_t target = guest_target(i);
        bool reserved = entry >= low && entry < high;
        if (!entry || entry == target || reserved != (i < capacity) ||
            thunk_target(entry) != target || thunk_for(target) != entry || thunk_target(entry + 1) ||
            (reserved && (entry != low + i * (b - a) || thunk_target(entry + (b - a) - 1)))) {
            fprintf(stderr, "plain thunk verification failed at index %zu (capacity %zu)\n", i, capacity);
            free(entries);
            return 1;
        }
    }
    free(entries);

    char signatures[2] = {0};
    uint64_t target = guest_target(0);
    uint64_t first = sig_thunk(target, &signatures[0]);
    uint64_t second = sig_thunk(target, &signatures[1]);
    if (!first || !second || first == second || thunk_target(first) || thunk_target(second) ||
        sig_thunk_target(first) != target || sig_thunk_target(second) != target ||
        sig_thunk_sig(first) != (uintptr_t)&signatures[0] || sig_thunk_sig(second) != (uintptr_t)&signatures[1] ||
        sig_thunk(target, &signatures[0]) != first || sig_thunk(target, &signatures[1]) != second ||
        sig_thunk_target(first + 1) || sig_thunk_sig(first + 1)) {
        fprintf(stderr, "signature thunk verification failed\n");
        return 1;
    }

    printf("PASS: timed=%d duration_ns=%" PRIu64 " verified=%zu boundaries=%d,%d reserved=%zu fallback=%zu typed=2\n",
           TIMED_THUNKS, duration_ns, count, FIRST_BOUNDARY, SECOND_BOUNDARY, capacity, count - capacity);
    return 0;
}
