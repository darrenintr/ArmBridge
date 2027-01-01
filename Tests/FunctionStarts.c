/* The shared-cache lookup may start anywhere, including inside a function.
 * Compare to the known boundaries, including when other threads fill the index. */
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include "../Runtime/src/function_starts.inc"

enum { COUNT = 4096 };
static uint8_t data[COUNT * 4 + 1];
static uint32_t bytes;
static uint64_t starts[COUNT];
static start_index index_data;

static void *check(void *arg)
{
    uintptr_t seed = (uintptr_t)arg;
    for (unsigned k = 0; k < COUNT; ++k) {
        unsigned i = (seed + k * 3571) % COUNT;
        uint64_t wanted = i + 1 == COUNT ? 0 : starts[i + 1];
        assert(function_successor(data, bytes, starts[i], starts[COUNT - 1], &index_data) == wanted);
        assert(!function_successor(data, bytes, starts[i] + 1, starts[COUNT - 1], &index_data));
        if (!seed) assert(function_successor(data, bytes, starts[i], starts[COUNT - 1], NULL) == wanted);
    }
    return NULL;
}

int main(void)
{
    uint64_t offset = 0;
    for (unsigned i = 0; i < COUNT; ++i) {
        unsigned d = i % 3 == 0 ? 16 : i % 3 == 1 ? 203 : 19681;
        starts[i] = offset += d;
        do {
            data[bytes++] = (d & 127) | (d >= 128 ? 128 : 0);
            d >>= 7;
        } while (d);
    }
    ++bytes;    /* zero terminator */
    pthread_t threads[4];
    for (uintptr_t i = 0; i < 4; ++i) assert(!pthread_create(&threads[i], NULL, check, (void *)i));
    for (unsigned i = 0; i < 4; ++i) assert(!pthread_join(threads[i], NULL));
    assert(index_data.anchor[0] && !function_successor(data, bytes, 0, offset, &index_data));
    const uint8_t bad[] = {16, 128, 128, 128, 128, 128, 128, 128, 128, 128, 1};
    for (unsigned n = 0; n <= sizeof bad; ++n) assert(!function_successor(bad, n, 16, UINT64_MAX, NULL));
    assert(!function_successor(data, bytes, starts[0], starts[1] - 1, NULL));
    assert(!function_successor(data, bytes - 1, offset, offset, NULL));
    puts("PASS: indexed and linear function starts, concurrent lookups and malformed tables");
}
