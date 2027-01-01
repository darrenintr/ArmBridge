/* Compile the unchanged generated Swift enum records on the build host.
 * Separate the binary-search keys from the layout data. Store only the
 * significant bytes of both masks, with offsets instead of dyld fixups. */
#include "hao/gen_stamp.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define HAO_MPENUM_ROWS 2
static const struct {
    char uuid[33];
    uint64_t offset;
    uint32_t payload, empty, xi, flags, arm_xi, x86_extra_bits, arm_extra_bits, mask_offset, mask_bytes;
    unsigned char x86_mask[512], arm_mask[512];
} rows[] = {
#include "mpenum_gen.inc"
};

int main(void)
{
    const size_t count = sizeof rows / sizeof *rows;
    puts("static const struct { char uuid[33]; uint64_t offset; } mpenum_keys[] = {");
    for (size_t i = 0; i < count; ++i) {
        const typeof(*rows) *r = rows + i;
        int order = i ? strcmp(rows[i-1].uuid, r->uuid) : -1;
        if (order > 0 || (!order && rows[i-1].offset >= r->offset) ||
            strspn(r->uuid, "0123456789abcdef") != 32 || r->mask_bytes > sizeof r->x86_mask) {
            fprintf(stderr, "invalid or unsorted mpenum record %zu\n", i);
            return 1;
        }
        printf("{\"%s\",%lluULL},\n", r->uuid, (unsigned long long)r->offset);
    }
    puts("};\nstatic const packed_layout layouts[] = {");
    uint64_t pos = 0;
    for (size_t i = 0; i < count; ++i) {
        const typeof(*rows) *r = rows + i;
        printf("{%u,%u,%u,%u,%u,%u,%u,%u,%u,%llu},\n", r->payload, r->empty, r->xi, r->flags,
               r->arm_xi, r->x86_extra_bits, r->arm_extra_bits, r->mask_offset, r->mask_bytes,
               (unsigned long long)pos);
        pos += 2 * r->mask_bytes;
    }
    if (pos > UINT32_MAX) return 1;
    puts("};\nstatic const unsigned char masks[] = {");
    for (size_t i = 0; i < count; ++i) {
        const typeof(*rows) *r = rows + i;
        for (unsigned j = 0; j < r->mask_bytes; ++j) printf("%u,", r->x86_mask[j]);
        for (unsigned j = 0; j < r->mask_bytes; ++j) printf("%u,", r->arm_mask[j]);
        if (r->mask_bytes) putchar('\n');
    }
    puts("0};");
    return ferror(stdout) || fflush(stdout) != 0;
}
