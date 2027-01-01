/* Compare the runtime's packed representation against the original rows,
 * including embedded zeros, both masks and the gaps between descriptors. */
#define HAO_SWIFT_VALUE_RUNTIME
#define HAO_MPENUM_ROWS 2
#include "hao/gen_stamp.h"
#include "swiftvalue/Tables.h"
#include <stdio.h>
#include <string.h>

static const struct {
    const char *uuid;
    uint64_t offset;
    uint32_t payload, empty, xi, flags, arm_xi, x86_extra_bits, arm_extra_bits, mask_offset, mask_bytes;
    const char *x86_mask, *arm_mask;
} original[] = {
#include "mpenum_gen.inc"
};

int main(void)
{
    size_t count = sizeof original / sizeof *original;
    for (size_t i = 0; i < count; ++i) {
        const typeof(*original) *r = original + i;
        uint8_t uuid[16];
        for (unsigned j = 0; j < 16; ++j)
            if (sscanf(r->uuid + 2*j, "%2hhx", uuid + j) != 1) return 1;
        mpenum_row row;
        if (!mpenum_lookup(uuid, r->offset, &row) ||
            row.payload != r->payload || row.empty != r->empty || row.xi != r->xi ||
            row.flags != r->flags || row.arm_xi != r->arm_xi ||
            row.x86_extra_bits != r->x86_extra_bits || row.arm_extra_bits != r->arm_extra_bits ||
            row.mask_offset != r->mask_offset || row.mask_bytes != r->mask_bytes ||
            memcmp(row.x86_mask, r->x86_mask, r->mask_bytes) ||
            memcmp(row.arm_mask, r->arm_mask, r->mask_bytes)) {
            fprintf(stderr, "mismatched Swift enum record %zu\n", i);
            return 1;
        }
        if ((i + 1 == count || strcmp(r->uuid, r[1].uuid) || r[1].offset != r->offset + 1) &&
            mpenum_lookup(uuid, r->offset + 1, NULL)) return 1;
    }
    printf("PASS: %zu packed Swift enum records, masks and adjacent misses\n", count);
}
