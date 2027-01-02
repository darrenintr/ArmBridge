/* Included by JITCore.c. Keep all generated dispatch and cache operations
 * intact. Replace the OS call with a counter and controlled return address. */
#include "hao/bridge.h"
#include "native_cache.inc"

uint64_t hao_ncache_gen = 1, hao_binding_gen = 1;
static hao_thread thread __attribute__((aligned(4096)));
static hao_plan plan;
static const uint64_t native_pc = 0x700000011000ull;
static uint8_t *trap_base;
uint8_t *const *hao_trap_base_slot(void) { return &trap_base; }

static inline __attribute__((always_inline)) int mock_call(hao_cpu *c, uint64_t address)
{
    uint64_t target, x1;
    const hao_plan *p;
    if (!ncache_get(c->thread, address, &target, &x1, &p)) return 2;
    assert(p == &plan && target == address && !x1);
    c->x[0]++;
    c->pc = c->x[2] ? c->x[2] : c->x[30];
    return c->x[3] != 0;
}

int hao_native_from_code(hao_cpu *c) { return mock_call(c, c->pc) != 0; }
#ifdef BENCH_BASE
int hao_native_fused(hao_cpu *c)
{
    uint64_t address = c->pc;
#else
int hao_native_fused(hao_cpu *c, uint64_t address)
{
#endif
    uint64_t ret = c->x[30];
    int r = mock_call(c, address);
    return r || c->pc == ret ? r : 3;
}

static unsigned primary(uint64_t a) { return (a >> 2) & (HAO_JIT_JC_SLOTS - 1); }
static unsigned victim(uint64_t a)
{
    return 3*HAO_JIT_JC_SLOTS + (((a >> 2) ^ (a >> 13)) & (HAO_JIT_JC_VICTIMS - 1));
}

static hao_cpu *dispatch_cpu(void)
{
    memset(&thread, 0, sizeof thread);
    trap_base = (void *)0x500000000000ull;
    uint64_t *jc = thread.jit_jc;
    for (int i = 0; i < HAO_JIT_JC_SLOTS; i++) jc[i] = (uintptr_t)&jc_none;
    for (int i = 0; i < HAO_JIT_JC_VICTIMS; i++) jc[3*HAO_JIT_JC_SLOTS+i] = (uintptr_t)&jc_none;
    jc[primary(HAO_RETURN_MAGIC)] = (uintptr_t)&jc_return;
    thread.cpu = (hao_cpu){.thread=&thread, .rt_exit=(uintptr_t)exit_stub, .rt_probe=(uintptr_t)probe_stub,
                           .rt_jc=(uintptr_t)jc, .rt_fused=(uintptr_t)fused_stub};
    ncache_put(&thread, hao_ncache_gen, native_pc, native_pc, 0, &plan);
    return &thread.cpu;
}

#ifndef BENCH_BASE
static bool cached(uint64_t a)
{
    uint64_t target, x1;
    const hao_plan *p;
    if (!ncache_get(&thread, a, &target, &x1, &p)) return false;
    assert(target == a+8 && x1 == a+16 && p == &plan);
    return true;
}

static void check_cache(void)
{
    memset(&thread, 0, sizeof thread);
    uint64_t gen = hao_ncache_gen, keys[6];
    int found = 0;
    for (uint64_t a = 1; found < COUNT(keys); a++) if (!(ncache_hash(a) >> 51)) keys[found++] = a;
    uint64_t a = keys[0];
    plan.flags = HAO_PLAN_PROBE;
    ncache_put(&thread, gen, a, a+8, a+16, &plan);
    assert(!cached(a));
    plan.flags = 0;
    for (int i = 0; i < 5; i++) {
        uint64_t k = keys[i];
        ncache_put(&thread, gen, k, k+8, k+16, &plan);
    }
    for (int i = 0; i < 5; i++) assert(cached(keys[i]));
    ncache_put(&thread, gen, keys[5], keys[5]+8, keys[5]+16, &plan);
    assert(thread.ncache[0].pc == keys[4] && !cached(a) && cached(keys[5]));
    thread.ncache_owner = 3;
    hao_ncache_abandon(&thread, 4);
    assert(!cached(keys[4]));
    ncache_put(&thread, gen, a, a+8, a+16, &plan);
    hao_ncache_abandon(&thread, 3);
    assert(cached(keys[4]) && !cached(a));
    hao_binding_added();
    assert(cached(keys[4]) && cached(keys[5]));
    hao_ncache_invalidate();
    ncache_put(&thread, gen, a, a+8, a+16, &plan);
    for (int i = 0; i < 6; i++) assert(!cached(keys[i]));

    /* Repeated hits promote the full tuple. Exercise both a swap in a
     * single set and a move between sets, including a stale probe. */
    uint64_t other = 1;
    while ((ncache_hash(other) >> 56) || !ncache_set(ncache_hash(other))) ++other;
    for (int cross = 0; cross < 2; ++cross) {
        memset(&thread, 0, sizeof thread);
        uint64_t b = cross ? other : keys[1];
        ncache_put(&thread, hao_ncache_gen, a, a+8, a+16, &plan);
        assert(cached(a));
        ncache_put(&thread, hao_ncache_gen, b, b+8, b+16, &plan);
        for (int i = 0; i < 8; ++i) assert(cached(b) && cached(a));
        assert(thread.ncache[0].pc == a && cached(b));
        unsigned set = ncache_set(ncache_hash(b));
        ncache_promote(&thread, 0, &thread.ncache_victim[set][0], thread.ncache_wseq - 1);
        assert(thread.ncache[0].pc == a && !thread.ncache_owner);
        assert(cached(b) && thread.ncache[0].pc == b);
        uint32_t seq = thread.ncache_wseq;
        for (int i = 0; i < 32; ++i) assert(cached(b));
        assert(seq == thread.ncache_wseq && cached(a) && cached(a) && thread.ncache[0].pc == a);
        assert(cached(b));
        hao_ncache_invalidate();
        assert(!cached(a) && !cached(b));
    }
    /* The primary's secondary set is full. Don't throw away a third
     * mapping or keep attempting to move it during a long victim run. */
    memset(&thread, 0, sizeof thread);
    for (int i = 0; i < 5; ++i)
        ncache_put(&thread, hao_ncache_gen, keys[i], keys[i]+8, keys[i]+16, &plan);
    assert(cached(keys[4]));
    ncache_put(&thread, hao_ncache_gen, other, other+8, other+16, &plan);
    uint32_t seq = thread.ncache_wseq;
    for (int i = 0; i < 16; ++i) assert(cached(other));
    assert(thread.ncache_used[0] == UINT8_MAX && seq == thread.ncache_wseq);
    for (int i = 0; i < 5; ++i) assert(cached(keys[i]));
}

static void check_dispatch(void)
{
    const uint32_t calls[] = {0xd63f03c0,0xd73f092a,0xd73f0d2a,0xd63f093f};
    for (int i = 0; i < COUNT(calls); i++) {
        prepare(&calls[i], 1);
        size_t len = generate(1, false, false, true);
        hao_cpu *c = dispatch_cpu();
        c->x[9] = c->x[30] = native_pc;
        assert(jit_enter(c, block) == HAO_EXIT_BRANCH);
        assert(c->pc == pc+4 && c->x[30] == pc+4 && c->x[0] == 1);
        assert(c->host_scratch[0] == (uintptr_t)block + len-4);
    }
    const uint32_t blr = 0xd63f0120;
    tentry guest = {pc+128, jc_return.code};
    for (int mode = 0; mode < 3; mode++) {
        hao_opt.no_chain = mode == 2;
        prepare(&blr, 1);
        generate(1, mode == 1, false, true);
        uint64_t targets[] = {guest.pc,guest.pc,native_pc,native_pc,pc+512,(uintptr_t)trap_base+32,HAO_RETURN_MAGIC};
        for (int i = 0; i < COUNT(targets); i++) {
            hao_cpu *c = dispatch_cpu();
            thread.jit_jc[i == 1 ? victim(guest.pc) : primary(guest.pc)] = (uintptr_t)&guest;
            c->x[9] = targets[i];
            if (i == 2 || i == 3) c->x[2] = guest.pc;
            c->x[3] = i == 3;
            assert(jit_enter(c, block) == HAO_EXIT_BRANCH);
            assert(c->pc == (i < 4 ? guest.pc : targets[i]) && c->x[30] == pc+4);
            assert(c->x[0] == (i == 2 || i == 3) && !c->host_scratch[0]);
        }
    }
    hao_opt.no_chain = false;

    /* A mutable import: native on the first call, guest on the next. */
    const uint32_t imports[] = {0x94000001,0x90000010,0xf9400210,0xd61f0200};
    uint64_t site = (uintptr_t)&import_slot;
    for (int pic = 0; pic < 2; pic++) {
        prepare(imports, 4);
        image.code_lo[0] = site;
        image.code_hi[0] = site+16;
        image.code_delta = (uintptr_t)imports - site;
        memcpy(arena+1024, &site, 8);
        tctx t = {.pic=pic, .base=site, .base_slot=arena+1024};
        xb_init(&t.b, block, MAX_BLOCK_BYTES);
        emit_block(&t, site, imports, 1);
        assert(!t.b.bad && !t.b.overflow);
        executable();
        for (int k = 0; k < 2; k++) {
            hao_cpu *c = dispatch_cpu();
            thread.jit_jc[primary(guest.pc)] = (uintptr_t)&guest;
            import_slot = k ? guest.pc : native_pc;
            assert(jit_enter(c, block) == HAO_EXIT_BRANCH);
            assert(c->x[16] == import_slot && c->x[30] == site+4 && c->pc == (k ? guest.pc : site+4));
            assert(c->x[0] == !k);
        }
    }
    image.code_lo[0] = pc;
    prepare(imports, 4);
    memcpy(arena+1024, &image.base, 8);
}
#endif

static void bench_trace(unsigned count, bool binding)
{
    /* ldr x9,[x10],#8; blr x9; subs x8,x8,#1; b.ne start */
    const uint32_t code[] = {0xf8408549,0xd63f0120,0xf1000508,0x54ffffa1};
    prepare(code, 4);
    struct aot_link links[8];
    tctx t = {.base=image.base, .base_slot=arena+1024, .links=links, .caplinks=COUNT(links),
#ifdef BENCH_BASE
              .wknown=true,
#endif
    };
    xb_init(&t.b, block, MAX_BLOCK_BYTES);
    emit_block(&t, pc, code, 2);
    while (xb_len(&t.b) & 15) x_int3(&t.b);
    tentry resume = {pc+8, t.b.p};
    emit_block(&t, pc+8, code+2, 2);
    for (int i = 0; i < t.nlinks; i++)
        if (links[i].target == pc || links[i].target == resume.pc)
            x_patch32(&t.b, links[i].site, links[i].target == pc ? 0 : (uint8_t *)resume.code-block);
    assert(!t.b.bad && !t.b.overflow);
    executable();
    enum { CALLS = 1000000 };
    uint64_t keys[256], *trace = malloc(CALLS * sizeof *trace);
    uint32_t seed = 17;
    for (unsigned i = 0; i < count; i++) {
        seed = seed*1664525u + 1013904223u;
        keys[i] = native_pc + (seed & 0x0ffffff0);
    }
    for (int i = 0; i < CALLS; i++) {
        seed = seed*1664525u + 1013904223u;
        trace[i] = keys[(seed >> 16) % (seed >> 30 ? 8 : count)];
    }
    hao_cpu *c = dispatch_cpu();
    thread.jit_jc[primary(resume.pc)] = (uintptr_t)&resume;
    c->x[10] = (uintptr_t)trace;
    unsigned misses = 0;
    double start = now();
    for (int i = 0; i < CALLS; i += 2048) {
        if (binding && i) {
#ifdef BENCH_BASE
            hao_ncache_invalidate();
#else
            hao_binding_added();
#endif
        }
        c->x[8] = CALLS-i < 2048 ? CALLS-i : 2048;
        void *entry = block;
        for (;;) {
            assert(jit_enter(c, entry) == HAO_EXIT_BRANCH);
            if (c->pc == pc+16) break;
            assert(c->pc == c->x[9] && c->x[30] == resume.pc && !c->host_scratch[0]);
            ncache_put(&thread, hao_ncache_gen, c->pc, c->pc, 0, &plan);
            misses++;
            c->x[0]++;
            c->pc = resume.pc;
            entry = resume.code;
        }
    }
    double elapsed = now() - start;
    assert(c->x[0] == CALLS && !c->x[8] && c->x[10] == (uintptr_t)(trace+CALLS));
    printf("trace%u_%s,%.5f,%u\n", count, binding ? "bind" : "fixed", elapsed/CALLS, misses);
    free(trace);
}

/* One stable callee. Rotate alignment so that a single fortunate code
 * placement does not determine the result. */
static void bench_single(int mode)
{
    const uint32_t code[] = {0xd63f0120,0xf1000508,0x54ffffc1,0x91000400,0xd65f03c0};
    const char *names[] = {"native", "native_victim", "guest"};
    enum { TRIPS = 1000000 };
    double elapsed = 0;
    for (int off = 0; off < 64; off += 16) {
        prepare(code, 5);
        struct aot_link links[8];
        tctx t = {.base=image.base, .base_slot=arena+1024, .links=links, .caplinks=COUNT(links),
#ifdef BENCH_BASE
                  .wknown=true,
#endif
        };
        uint8_t *entry = block+off;
        xb_init(&t.b, entry, MAX_BLOCK_BYTES-off);
        emit_block(&t, pc, code, 1);
        while (xb_len(&t.b) & 15) x_int3(&t.b);
        tentry resume = {pc+4, t.b.p};
        emit_block(&t, pc+4, code+1, 2);
        while (xb_len(&t.b) & 15) x_int3(&t.b);
        tentry guest = {pc+12, t.b.p};
        emit_block(&t, pc+12, code+3, 2);
        for (int i = 0; i < t.nlinks; i++)
            if (links[i].target == pc || links[i].target == resume.pc)
                x_patch32(&t.b, links[i].site, links[i].target == pc ? 0 : (uint8_t *)resume.code-entry);
        assert(!t.b.bad && !t.b.overflow);
        executable();
        hao_cpu *c = dispatch_cpu();
        thread.jit_jc[mode == 1 ? victim(resume.pc) : primary(resume.pc)] = (uintptr_t)&resume;
        thread.jit_jc[primary(guest.pc)] = (uintptr_t)&guest;
        c->x[8] = TRIPS;
        c->x[9] = mode == 2 ? guest.pc : native_pc;
        double start = now();
        assert(jit_enter(c, entry) == HAO_EXIT_BRANCH);
        elapsed += now() - start;
        assert(c->x[0] == TRIPS && !c->x[8] && c->pc == pc+12);
    }
    printf("single_%s,%.5f,%d\n", names[mode], elapsed/(4*TRIPS), 4*TRIPS);
}
