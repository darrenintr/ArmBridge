#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <time.h>
#include <stdint.h>
static int bench(unsigned rounds) {
    char a[192], b[192];
    uint64_t sum = 0;
    for (unsigned i = 0; i < rounds; i++) {
        int c = 'a' + (i % 26);
        memset(a, c, 191);
        a[191] = 0;
        memcpy(b, a, 192);
        if (memcmp(a, b, 192) || strcmp(a, b)) return 1;
        b[170] = (char)(c + 1);
        if (strncmp(a, b, 171) >= 0 || memcmp(b, a, 191) <= 0) return 2;
        memmove(b + 1, b, 190);
        sum += strlen(b) + ((char *)memchr(b, c + 1, 191) - b);
        if (strchr(b, c) != b || strrchr(b, c) != b + 190) return 3;
    }
    if (sum != (uint64_t)rounds * 362) return 4;
    return 0;
}
int main(void) {
    if (bench(100)) return 1;
    uint64_t begin = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    if (bench(100000)) return 1;
    printf("PASS: 100000 memory and string iterations us=%llu\n",
           (unsigned long long)((clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - begin) / 1000));
}
