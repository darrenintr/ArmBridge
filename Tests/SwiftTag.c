#include <assert.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>

#define SWIFT __attribute__((swiftcall))

/* swift/Runtime/Enum.h: the getter takes its callback in x3 and the setter in x4. */
typedef unsigned SWIFT ReadTag(const void *, unsigned, const void *);
typedef void SWIFT WriteTag(void *, unsigned, unsigned, const void *);
extern unsigned SWIFT swift_getEnumTagSinglePayloadGeneric(const void *, unsigned, const void *, ReadTag *);
extern void SWIFT swift_storeEnumTagSinglePayloadGeneric(void *, unsigned, unsigned, const void *, WriteTag *);

static const void *bool_metadata;
static unsigned reads, writes;

/* Use Bool's spare payload bytes 2, 3 and 4 for the three empty cases. */
static unsigned SWIFT read_tag(const void *value, unsigned extra, const void *metadata)
{
    assert(extra >= 3 && metadata == bool_metadata);
    reads++;
    uint8_t byte = *(const uint8_t *)value;
    return byte < 2 ? 0 : byte - 1;
}

static void SWIFT write_tag(void *value, unsigned tag, unsigned extra, const void *metadata)
{
    assert(tag >= 1 && tag <= 3 && extra >= 3 && metadata == bool_metadata);
    writes++;
    *(uint8_t *)value = (uint8_t)(tag + 1);
}

int main(void)
{
    bool_metadata = dlsym(RTLD_DEFAULT, "$sSbN");
    assert(bool_metadata);
    uint8_t value = 1;
    const unsigned cases = 3;
    assert(swift_getEnumTagSinglePayloadGeneric(&value, cases, bool_metadata, read_tag) == 0);
    for (unsigned tag = 1; tag <= cases; tag++) {
        swift_storeEnumTagSinglePayloadGeneric(&value, tag, cases, bool_metadata, write_tag);
        assert(value == tag + 1);
        assert(swift_getEnumTagSinglePayloadGeneric(&value, cases, bool_metadata, read_tag) == tag);
    }
    assert(reads == 4 && writes == 3);
    puts("PASS: Swift enum-tag helpers called guest x3 and x4 callbacks (4 reads, 3 writes)");
}
