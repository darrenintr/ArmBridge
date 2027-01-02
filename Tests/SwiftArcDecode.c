/* Exercise the recognizer without a live image. The Swift test checks the
 * actual compiler output, ARC ownership and reentry through the runtime. */
#include "../Runtime/src/swiftvalue/Arc.c"
#include <assert.h>

static _Alignas(4096) uint32_t page[1024];
static hao_image image;
static bool handler, unknown_function;
static unsigned text_end = 64;
static uint64_t at(unsigned i) { return (uintptr_t)(page + i); }

int hao_code_aliased;
const void *hao_code_ptr_slow(uint64_t a) { abort(); }
uint64_t hao_image_extent(const hao_image *im, uint64_t a) { return at(1024); }
hao_image *hao_image_for_code(uint64_t a) { return a >= at(0) && a < at(text_end) ? &image : NULL; }
bool hao_is_guest_function(uint64_t a) { return !unknown_function && (a == at(16) || a == at(1)); }
bool hao_unwind_plain_call(uint64_t a) { return !handler; }

uint64_t hao_image_section(hao_image *im, const char *seg, const char *name, uint64_t *size)
{
    assert(im == &image);
    if (!strcmp(seg, "__TEXT") && !strcmp(name, "__text")) { *size = text_end * 4; return at(0); }
    if (!strcmp(seg, "__TEXT") && !strcmp(name, "__stubs")) { *size = 12; return at(128); }
    if (!strcmp(seg, "__DATA_CONST") && !strcmp(name, "__got")) { *size = 8; return at(256); }
    return 0;
}

int main(void)
{
    /* Two branches to a shared copy initializer, then two calls through
     * the same import stub. All offsets below are in instruction words. */
    const uint32_t copy[] = {
        0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0003f3, 0x3dc00020, 0x3d800000,
        0xa9412020, 0xa9012260, 0xf9401034, 0xf9001274, 0x94000000 | (128 - 26),
        0xaa1403e0, 0x94000000 | (128 - 28), 0xaa1303e0, 0xa9417bfd, 0xa8c24ff4, 0xd65f03c0
    };
    const uint32_t stub[] = {0x90000010, 0xf9420210, 0xd61f0200};
    memcpy(page + 16, copy, sizeof copy);
    memcpy(page + 128, stub, sizeof stub);
    page[0] = 0x14000001;
    page[1] = 0x1400000f;
    arc_plan p = {.image = &image, .pc = at(0), .size = 40, .first = 16, .pair = true, .copy = true};
    assert(decode(&p) && p.slot == at(256));
    handler = true; assert(!decode(&p)); handler = false;
    unknown_function = true; assert(!decode(&p)); unknown_function = false;
    text_end = 32; assert(!decode(&p)); text_end = 64;
    p.pc++; assert(!decode(&p)); p.pc--;
    page[1] = 0x14000000; assert(!decode(&p)); page[1] = 0x1400000f;

    /* There is exactly one valid stub and GOT slot in this fixture. */
    for (unsigned i = 0; i < 20; i++) {
        unsigned index = i < 17 ? 16 + i : 128 + i - 17;
        for (uint32_t bit = 1; bit; bit <<= 1) {
            page[index] ^= bit;
            assert(!decode(&p));
            page[index] ^= bit;
        }
    }
    assert(decode(&p) && p.slot == at(256));
    puts("PASS: Swift ARC witness rejects 640 mutations, truncated code, unsafe calls and invalid branches");
}
