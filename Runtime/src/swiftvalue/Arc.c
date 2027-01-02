/*
 * Native Swift repeatedly invokes guest value witnesses to copy and release
 * aggregates. Recognize only complete straight-line compiler sequences in
 * static witness slots. No type name, field type or String representation
 * is assumed. The plan describes instructions, never a previous value.
 */
#include "hao/runtime.h"
#include "hao/bridge.h"
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    hao_image *image;
    const hao_plan *entry;
    uint64_t pc, slot;
    unsigned size, first;
    bool copy, pair, sealed;
} arc_plan;

static bool section(hao_image *im, const char *segment, const char *name, uint64_t a, unsigned bytes)
{
    uint64_t size, start = hao_image_section(im, segment, name, &size);
    return start && bytes <= size && a >= start && a - start <= size - bytes &&
           a + bytes >= a && a + bytes <= hao_image_extent(im, a);
}

/* No authenticated stubs, lazy binding, wrappers or same-named guest
 * routines. An elided BL must have no guest cleanup or landing pad. */
static uint64_t arc_slot(hao_image *im, uint64_t pc, uint32_t branch, bool tail)
{
    if (branch >> 26 != (tail ? 5u : 37u)) return 0;
    uint64_t stub = pc + (int64_t)((int32_t)(branch << 6) >> 6) * 4;
    if (!section(im, "__TEXT", "__stubs", stub, 12)) return 0;
    uint32_t op[3];
    memcpy(op, hao_code_ptr_im(im, stub), sizeof op);
    if ((op[0] & 0x9f00001f) != 0x90000010 || (op[1] & 0xffc003ff) != 0xf9400210 ||
        op[2] != 0xd61f0200) return 0;   /* adrp x16; ldr x16,[x16,#off]; br x16 */
    uint32_t pages = ((op[0] >> 5) & 0x7ffff) * 4 + ((op[0] >> 29) & 3);
    uint64_t slot = (stub & ~4095ull) + (int64_t)((int32_t)(pages << 11) >> 11) * 4096 +
                    8 * ((op[1] >> 10) & 4095);
    if (!section(im, "__DATA_CONST", "__got", slot, 8) || (!tail && !hao_unwind_plain_call(pc))) return 0;
    return slot;
}

static bool decode(arc_plan *p)
{
    /* stp x20,x19,[sp,#-32]!; stp fp,lr,[sp,#16]; add fp,sp,#16; mov x19,x0 */
    static const uint32_t begin[] = {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0003f3};
    /* mov x0,x19; ldp fp,lr,[sp,#16]; ldp x20,x19,[sp],#32; ret */
    static const uint32_t end[] = {0xaa1303e0, 0xa9417bfd, 0xa8c24ff4, 0xd65f03c0};
    const unsigned offset = p->first;
    /* Swift can fold identical witness implementations behind one or
     * two plain B instructions. Keep the original thunk target for guest
     * calls and require every destination to be a function in this image. */
    uint64_t pc = p->pc;
    for (int hops = 0; hops < 2; ++hops) {
        if ((pc & 3) || !section(p->image, "__TEXT", "__text", pc, 4)) return false;
        uint32_t b = hao_code_read32(pc);
        if (b >> 26 != 5) break;
        pc += (int64_t)((int32_t)(b << 6) >> 6) * 4;
        if (hao_image_for_code(pc) != p->image || !hao_is_guest_function(pc)) return false;
    }
    unsigned count = p->copy ? (p->pair ? 15 : 11) + (offset == 16 ? 2 : 0) : (p->pair ? 10 : 2);
    if (!section(p->image, "__TEXT", "__text", pc, count * 4) ||
        hao_image_for_code(pc + count * 4 - 4) != p->image) return false;
    uint32_t a[17];
    memcpy(a, hao_code_ptr_im(p->image, pc), count * 4);
    if (!p->copy && !p->pair) {
        if (a[0] != (0xf9400000u | offset << 7)) return false; /* ldr x0,[x0,#offset] */
        p->slot = arc_slot(p->image, pc + 4, a[1], true);
        return p->slot != 0;
    }
    if (memcmp(a, begin, sizeof begin)) return false;
    if (!p->copy) {
        /* The second field is loaded only after the first release. */
        if (a[4] != (0xf9400000u | offset << 7) || a[6] != (0xf9400260u | (offset + 16) << 7) ||
            a[7] != end[1] || a[8] != end[2]) return false;
        p->slot = arc_slot(p->image, pc + 20, a[5], false);
        return p->slot && p->slot == arc_slot(p->image, pc + 36, a[9], true);
    }
    unsigned i = 4;
    if (offset == 8) {
        /* ldp x8,x0,[x1]; stp x8,x0,[x19]; optionally x8,x20 at +16 */
        if (a[i++] != 0xa9400028 || a[i++] != 0xa9000268) return false;
        if (p->pair && (a[i++] != 0xa9415028 || a[i++] != 0xa9015268)) return false;
    } else {
        /* ldr/str q0 at +0; either one word or x0,x8 at +16 and x20 at +32 */
        if (a[i++] != 0x3dc00020 || a[i++] != 0x3d800000) return false;
        if (p->pair) {
            if (a[i++] != 0xa9412020 || a[i++] != 0xa9012260 ||
                a[i++] != 0xf9401034 || a[i++] != 0xf9001274) return false;
        } else if (a[i++] != 0xf9400820 || a[i++] != 0xf9000a60) return false;
    }
    p->slot = arc_slot(p->image, pc + i * 4, a[i], false);
    if (!p->slot) return false;
    i++;
    if (p->pair) {
        if (a[i++] != 0xaa1403e0 || arc_slot(p->image, pc + i * 4, a[i], false) != p->slot) return false;
        i++;
    }
    return i + 4 == count && !memcmp(a + i, end, sizeof end);
}

uint64_t hao_arc_witness_thunk(hao_image *im, uint64_t pc, unsigned slot, uint64_t size)
{
    if (im->dsc || !hao_use_jit || hao_opt.no_closures || hao_opt.no_leaf || hao_bridge_counting ||
        hao_opt.metadata_count || hao_verbose > 1 || hao_opt.bridge_check || slot > 2 ||
        size < 16 || size > 40 || (size & 7) || (!slot && size > 24)) return 0;
    arc_plan plan = {.image = im, .pc = pc, .copy = slot != 1, .size = (unsigned)size,
                     .pair = size >= 32, .first = (size & 8) ? 16 : 8};
    if (!decode(&plan)) return 0;
    uint64_t fn = __atomic_load_n((uint64_t *)(uintptr_t)plan.slot, __ATOMIC_ACQUIRE);
    const hao_plan *entry = hao_bridge_lookup(fn);
    Dl_info info;
    if (!entry || entry->raw != HAO_RAW_UNARY || entry->cls != HAO_BR_EXACT || entry->redirect ||
        entry->argmask || entry->swiftfn || !hao_bridge_plan_settled(entry) || entry->native != fn ||
        !dladdr((void *)(uintptr_t)fn, &info) || (uintptr_t)info.dli_saddr != fn ||
        !info.dli_fname || strcmp(info.dli_fname, "/usr/lib/swift/libswiftCore.dylib") ||
        !info.dli_sname || strcmp(info.dli_sname, plan.copy ? "swift_bridgeObjectRetain" : "swift_bridgeObjectRelease")) return 0;
    plan.entry = entry;
    /* Published signature thunks and their contexts live together. */
    arc_plan *saved = malloc(sizeof *saved);
    if (!saved) return 0;
    *saved = plan;
    uint64_t thunk = hao_sig_thunk(pc, (void *)((uintptr_t)saved | HAO_CB_ARC_TAG));
    if (!thunk) free(saved);
    return thunk;
}

static void *word(const unsigned char *p)
{
    void *x;
    memcpy(&x, p, sizeof x);
    return x;
}

bool hao_arc_witness_call(hao_cb_frame *f, uint64_t tag)
{
    arc_plan *p = (arc_plan *)(uintptr_t)(tag & ~7ull);
    if (!p || p->pc != f->target || !hao_use_jit || hao_no_guest_code || hao_opt.no_leaf ||
        hao_bridge_counting || hao_opt.metadata_count || hao_verbose > 1 || hao_opt.bridge_check ||
        __atomic_load_n(&hao_tsan_sync_end, __ATOMIC_RELAXED) || hao_swift_objects_observed() ||
        hao_guest_sig(f->target) || __atomic_load_n(&p->image->released, __ATOMIC_ACQUIRE)) return false;
    /* Sealing follows metadata registration. Cache only this monotonic
     * property; still check the live import and current bridge plan. */
    if (!__atomic_load_n(&p->sealed, __ATOMIC_ACQUIRE)) {
        if (hao_image_sealed_at(p->slot, 8) != p->image) return false;
        __atomic_store_n(&p->sealed, true, __ATOMIC_RELEASE);
    }
    uint64_t fn = __atomic_load_n((uint64_t *)(uintptr_t)p->slot, __ATOMIC_ACQUIRE);
    if (fn != p->entry->native || hao_bridge_lookup(fn) != p->entry) return false;
    hao_thread *t = hao_current();
    if (t->swift_values || t->sig_nest || t->in_fault_handler) return false;
    unsigned char *dst = (void *)(uintptr_t)f->gpr[0];
    const unsigned char *src = (const void *)(uintptr_t)f->gpr[1];
    if (!dst || (p->copy && (!src || ((uintptr_t)dst - (uintptr_t)src < p->size) ||
                             (uintptr_t)src - (uintptr_t)dst < p->size))) return false;

    /* A native witness body: no active guest frame, no modification of the
     * suspended CPU. ARC calls use the actual framework entry and native
     * unwind frames. Reentrant deinit callbacks enter the normal bridge. */
    t->callbacks++;
    t->native_calls += p->pair ? 2 : 1;
    if (p->copy) {
        void *(*retain)(void *) = (void *(*)(void *))(uintptr_t)fn;
        void *first = word(src + p->first);
        void *second = p->pair ? word(src + p->first + 16) : NULL;
        memcpy(dst, src, p->size);
        retain(first);
        if (p->pair) retain(second);
        if (hao_opt.stats) ++t->swift_arc_copy;
        /* x0 already contains the destination. */
    } else {
        void (*release)(void *) = (void (*)(void *))(uintptr_t)fn;
        release(word(dst + p->first));
        if (p->pair) release(word(dst + p->first + 16));
        if (hao_opt.stats) ++t->swift_arc_destroy;
    }
    return true;
}
