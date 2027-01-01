/* Test the actual emitter, stubs and register recovery on an x86-64 host.
 * Only image discovery, Mach services and the final native call are mocked. */
#define HAO_JIT_EMIT_TEST
#include "../Runtime/src/jit.c"
#include <assert.h>
#include <fenv.h>
#include <time.h>
#include <sys/mman.h>
#include <unistd.h>

static hao_image image;
hao_opts_t hao_opt;
hao_image *hao_image_for_code(uint64_t a) { return im_has_code(&image, a) ? &image : NULL; }
bool hao_image_closest_symbol(const hao_image *im, uint64_t a, const char **name, uint64_t *base) { return false; }
static uint64_t import_slot __attribute__((aligned(4096)));
static const uint64_t pc = 0x100001000ull;
uint64_t hao_image_extent(const hao_image *im, uint64_t a) { return a == (uintptr_t)&import_slot ? a + 8 : 0; }
static uint64_t closure_peek(uint64_t guest) { return 0; }
int hao_code_aliased;
const void *hao_code_ptr_slow(uint64_t a) { abort(); }
const void *hao_code_view_slow(uint64_t a, size_t n) { abort(); }
void hao_oom(const char *what) { abort(); }
uint64_t hao_sysreg_read(hao_cpu *c, unsigned enc, bool *ok) { abort(); }
bool hao_sysreg_write(hao_cpu *c, unsigned enc, uint64_t v) { abort(); }

#define COUNT(a) (int)(sizeof(a) / sizeof *(a))
#define SPACE (4096 + MAX_BLOCK_BYTES)
static uint8_t *arena, *block;
static _Alignas(16) uint64_t data[256];
static unsigned checked;

static void init(bool stats)
{
    arena = mmap(NULL, SPACE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(arena != MAP_FAILED);
    block = arena + 4096;
    image.base = pc - 4096;
    image.ncode = 1;
    image.code_lo[0] = pc;
    memcpy(arena + 1024, &image.base, 8);
    for (int i = 0; i < COUNT(data); i++) data[i] = i * 0x123456789abcdefull;
    table = calloc(1, sizeof *table + 16 * sizeof(tentry));
    table->mask = 15;
    jit_count_dispatch = stats;
    cache_ptr = arena;
    build_stubs();
    assert(cache_ptr <= arena + 1024);
}

static void prepare(const uint32_t *words, int n)
{
    assert(!mprotect(arena, SPACE, PROT_READ | PROT_WRITE));
    image.code_delta = (int64_t)((uintptr_t)words - pc);
    image.code_hi[0] = pc + 4u * n;
}

static void executable(void)
{
    assert(!mprotect(arena, SPACE, PROT_READ | PROT_EXEC));
}

static size_t generate(int n, bool pic, bool link, bool verify)
{
    uint32_t words[MAX_BLOCK_INSNS], off[MAX_BLOCK_INSNS + 1];
    bool fl[MAX_BLOCK_INSNS + 1];
    struct aot_link links[128];
    uint8_t *out = !pic && verify ? block + 512 : block;
    unsigned start = pic ? 16 : 0;
    assert(fetch_block(pc, &image, words) == n);
    tctx t = {.base=image.base, .base_slot=arena+1024, .pic=pic, .links=links, .caplinks=COUNT(links),
              .wdelta=block-out,
#ifdef BENCH_BASE
              .wknown=true,
#endif
    };
    if (verify) { t.rec_off = off; t.rec_fl = fl; }
    xb_init(&t.b, out - start, MAX_BLOCK_BYTES - (out - block));
    t.b.p = out;
    emit_block(&t, pc, words, n);
    assert(!t.b.bad && !t.b.overflow);
    size_t len = xb_len(&t.b) - start;
    if (!verify && !link) return len;
    for (int i = 0; i < t.nlinks; i++) {
        unsigned site = links[i].site;
        assert(!(site & 3) && site > start && site + 4 <= len + start && t.b.start[site-1] == 0xe9);
        if (link && links[i].target == pc) x_patch32(&t.b, site, start);
    }
    if (out != block) memmove(block, out, len);
    executable();
#ifndef BENCH_BASE
    if (verify) {
        uint32_t offsets[MAX_BLOCK_INSNS + 1];
        bool flags[MAX_BLOCK_INSNS + 1];
        int8_t map[32];
        image.aot = arena + 1024;
        image.aot_size = pic ? SPACE - 1024 : 512;
        tctx dry = {.dry=true, .im=&image, .rec_off=offsets, .rec_fl=flags,
                    .loc_map=map, .loc_rel=off[n-1]-start};
        emission_profile(&dry, &image, (uintptr_t)block);
        assert(dry.pic == pic);
        xb_init_count(&dry.b, block, MAX_BLOCK_BYTES);
        emit_block(&dry, pc, words, n);
        assert(!dry.b.bad && !dry.b.overflow && xb_len(&dry.b) == len && dry.nrec == t.nrec);
        for (int i = 0; i < t.nrec; i++)
            assert(offsets[i] == off[i] - start && flags[i] == fl[i]);
        if (loop_ready(&t))
            for (int r = 0; r < 31; r++)
                if (t.loop_regs & (1u << r)) assert(map[r] == rc_host[t.rc_slot[r]]);
    }
#endif
    return len;
}

static const uint32_t sum[] = {0x8b000021,0xf1000400,0x54ffffc1};
static const uint32_t cbnz[] = {0x8b000021,0xd1000400,0xb5ffffc0};
static const uint32_t madd[] = {0x9b020401,0xf1000400,0x54ffffc1};
static const uint32_t indexed[] = {0x92401c05,0xf8657886,0x8b060021,0xf1000400,0x54ffff81};
static const uint32_t mixed[] = {0x8b010042,0xca000041,0x8b030023,0xca030042,0xf1000400,0x54ffff61};

static void check(const uint32_t *words, int n, uint64_t x0, unsigned nzcv)
{
    prepare(words, n);
    generate(n, checked & 1, true, true);
    hao_cpu c = {.pc=pc, .rt_exit=(uintptr_t)exit_stub, .rt_helper=(uintptr_t)a64_exec_helper,
                 .x={x0,0x8f00000000000003ull,3,7,(uintptr_t)data}};
    hao_set_nzcv(&c, nzcv);
    hao_cpu ref = c;
    while (ref.pc >= pc && ref.pc < image.code_hi[0]) {
        int result = a64_exec(&ref, words[(ref.pc-pc)/4], ref.pc);
        assert(result == HAO_EXIT_BRANCH || result == HAO_EXIT_NONE);
    }
    do { assert(jit_enter(&c, block) == HAO_EXIT_BRANCH); } while (c.pc == pc);
    if (c.pc != ref.pc || hao_nzcv(&c) != hao_nzcv(&ref) || memcmp(c.x, ref.x, sizeof c.x) ||
        memcmp(c.v, ref.v, sizeof c.v)) {
        fprintf(stderr, "case %u failed, x0=%llx, nzcv=%u\n", checked, (unsigned long long)x0, nzcv);
        for (int k = 0; k < n; k++) fprintf(stderr, "%08x ", words[k]);
        fprintf(stderr, "\n");
        abort();
    }
    checked++;
}

static uint32_t random_word(void)
{
    static uint32_t s = 7187;
    s ^= s << 13; s ^= s >> 17; s ^= s << 5;
    return s;
}

static void check_conditions(void)
{
    for (unsigned f = 0; f < 16; f++) for (unsigned cond = 0; cond < 16; cond++)
        for (unsigned sf = 0; sf < 2; sf++) {
            /* Read and preserve the same incoming flags across all four
             * select forms. Reuse a CSET result and overwrite each input. */
            uint32_t sel = 0x1a800000u | sf << 31 | cond << 12;
            uint32_t code[] = {
                sel | 0x001f07e5, /* csinc r5,zr,zr */
                sel | 0x401f03e6, /* csinv r6,zr,zr */
                sel | 0x000000a7, /* csel  r7,r5,r0 */
                sel | 0x40060428, /* csneg r8,r1,r6 */
                sel | 0x00010400, /* csinc r0,r0,r1 */
                sel | 0x40010001, /* csinv r1,r0,r1 */
                sel | 0x0001001f, /* csel  zr,r0,r1 */
                0x9a010009        /* adc x9,x0,x1 */
            };
            uint64_t value = random_word();
            value = value << 32 | random_word();
            check(code, COUNT(code), value, f);
            for (unsigned op = 0; op < 4; op++) {
                /* CCMP/CCMN register or immediate. Exercise the NZCV
                 * literal arm and the subsequent consumer at both widths. */
                uint32_t cmp = 0x3a400000u | sf << 31 | (op & 1) << 30 | (op >> 1) << 11 |
                               (op < 2 ? 1u : 31u) << 16 | cond << 12 | (f ^ 15);
                uint32_t seq[] = {cmp,0x9a02000a};
                check(seq, COUNT(seq), value, f);
            }
        }
}

static void differential(void)
{
    const uint32_t helper[] = {0xd53b4205,0xf1000400,0x54ffffc1};
    const uint32_t carry[] = {0x9a020021,0xf1000400,0x54ffffc1};
    const uint32_t bits[] = {0x91000400,0x3627ffe0};
    const uint32_t dirty[] = {0xeb01001f,0x35000080};
    const uint32_t wide[] = {0x8b000021,0x51000400,0x35ffffc0};
    const uint32_t cmps[] = {0xf101601f,0x7100001f,0xeb01081f,0xeb00001f};
    for (unsigned f = 0; f < 16; f++) {
#define RUN(a) check(a, COUNT(a), f+1, f)
        RUN(sum); RUN(cbnz); RUN(madd); RUN(indexed); RUN(mixed);
        RUN(helper); RUN(carry); RUN(bits); RUN(dirty); RUN(wide);
#undef RUN
        for (int i = 0; i < COUNT(cmps); i++) {
            uint32_t code[] = {cmps[i], 0x54000040 | f};
            check(code, 2, 88, f);
            check(code, 2, 0x8000000000000000ull, f);
        }
    }
    for (unsigned b = 0; b < 64; b++) for (unsigned inv = 0; inv < 2; inv++) {
        unsigned tb = 0x36000040 | (b >> 5) << 31 | (b & 31) << 19 | inv << 24;
        uint32_t cached[] = {0xeb01001f,0xaa0003e3,tb | 3}, zr = tb | 31;
        for (uint64_t v = 0; v < 2; v++) {
            check(cached, 3, v << b, b & 15);
            check(&tb, 1, v << b, b & 15);
        }
        check(&zr, 1, 0, b & 15);
    }
    /* Keep x0 as an independent loop counter. Vary pressure, live-ins,
     * partial writes and flag dependencies all the way to the block limit. */
    const uint32_t ops[] = {0x0b000000,0x4b000000,0x4a000000,0x0a000000,
                            0x2a000000,0x1b000000,0x6b000000,0x1a800000};
    for (int i = 0; i < 4096; i++) {
        uint32_t code[MAX_BLOCK_INSNS];
        int n = 2 + random_word() % (MAX_BLOCK_INSNS-1);
        for (int k = 0; k < n-2; k++) {
            unsigned op = ops[random_word() % COUNT(ops)], rd = 1 + random_word()%30;
            unsigned rn = random_word()%32, rm = random_word()%32;
            if (random_word() & 1) rn = rd;
            if (op == 0x1b000000) op |= (random_word()%32) << 10;
            code[k] = op | (random_word() & 0x80000000) | rm << 16 | rn << 5 | rd;
        }
        code[n-2] = i & 1 ? 0xf1000400 : 0xd1000400;
        code[n-1] = (i & 1 ? 0x54000001 : 0xb5000000) | ((1u-n) & 0x7ffffu) << 5;
        check(code, n, 2 + random_word()%10, i & 15);
    }
}

static void check_addresses(void)
{
    const uint32_t insns[] = {0x10000001,0x90000002,0x91004042,0x94000004};
    for (int pic = 0; pic < 2; pic++) {
        prepare(insns, 4);
        generate(4, pic, false, true);
        assert(!mprotect(arena, 4096, PROT_READ | PROT_WRITE));
        uint64_t base = image.base + 0x200000, a = pc + pic * 0x200000;
        memcpy(arena + 1024, &base, 8);
        executable();
        hao_cpu c = {.pc=a, .rt_exit=(uintptr_t)exit_stub};
        assert(jit_enter(&c, block) == HAO_EXIT_BRANCH);
        assert(c.x[1] == a && c.x[2] == a+16 && c.x[30] == a+16 && c.pc == a+28);
        prepare(insns, 4);
        memcpy(arena + 1024, &image.base, 8);
    }
}

static void check_buffer(void)
{
    for (int dry = 0; dry < 2; dry++) for (int w = 2; w <= 8; w *= 2) for (int s = 0; s <= w+1; s++) {
        uint8_t buf[12] = {0};
        xbuf b;
        xb_init(&b, buf+1, s);
        b.count = dry;
        if (w == 2) xb_u16(&b, 0x201);
        if (w == 4) xb_u32(&b, 0x4030201);
        if (w == 8) xb_u64(&b, 0x807060504030201ull);
        int put = s < w ? s : w;
        assert(b.p == buf+1+put && b.overflow == (s < w));
        for (int j = 0; j < COUNT(buf); j++) assert(buf[j] == (!dry && j <= put ? j : 0));
    }
    /* With no index, a scale of two is immaterial and selects the
     * general ModRM encoder. Compare each prefix, including overflow
     * and invalid operands, with the register-file fast path. */
    const int disp[] = {INT32_MIN,-129,-128,-1,0,1,127,128,INT32_MAX};
    for (int r = -1; r <= 16; r++) for (int k = 0; k < COUNT(disp); k++)
        for (int load = 0; load < 2; load++) for (int dry = 0; dry < 2; dry++) for (int room = 0; room <= 8; room++) {
            uint8_t bytes[2][12];
            memset(bytes, 0xa5, sizeof bytes);
            xbuf b[2];
            for (int j = 0; j < 2; j++) {
                xb_init(&b[j], bytes[j]+1, room);
                b[j].count = dry;
                xmem m = xmi(RBX, XNONE, j+1, disp[k]);
                if (load) x_mov_ld(&b[j], 8, r, m);
                else x_mov_st(&b[j], 8, m, r);
            }
            assert(b[0].bad == b[1].bad && b[0].overflow == b[1].overflow && xb_len(&b[0]) == xb_len(&b[1]));
            assert(!memcmp(bytes[0], bytes[1], sizeof bytes[0]));
        }
}

static double now(void)
{
    struct timespec t;
    assert(clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t) == 0);
    return t.tv_sec * 1e9 + t.tv_nsec;
}

#include "JITDispatch.inc"

#ifndef BENCH_BASE
#include "JITEffects.inc"

static void check_recovery(void)
{
    prepare(sum, COUNT(sum));
    size_t len = generate(COUNT(sum), false, true, true);
    for (unsigned i = 0; i < len; i++) {
        int8_t map[32];
        tctx t = {.dry=true, .im=&image, .loc_map=map, .loc_rel=i};
        xb_init_count(&t.b, block, MAX_BLOCK_BYTES);
        emit_block(&t, pc, sum, COUNT(sum));
        assert(loop_ready(&t) && xb_len(&t.b) == len);
        if (i == 0) assert(map[0] < 0 && map[1] < 0);
        /* During a write the slot is unmapped until the corresponding
         * store has committed. Both mappings must agree at the back edge. */
        for (int r = 0; r < 2; r++) assert(map[r] < 0 || map[r] == rc_host[r]);
        if (i == t.loop_body || i == len-1) assert(map[0] == rc_host[0] && map[1] == rc_host[1]);
    }
    prepare(sum, COUNT(sum));
    tctx oracle = {.win=sum, .win_n=COUNT(sum), .win_base=pc};
    xb_init(&oracle.b, block, MAX_BLOCK_BYTES);
    emit_block(&oracle, pc, sum, COUNT(sum));
    assert(!oracle.loop_regs && !oracle.b.bad && !oracle.b.overflow);
    executable();
    hao_cpu c = {.pc=pc, .x={3}, .rt_exit=(uintptr_t)exit_stub};
    assert(jit_enter(&c, block) == HAO_EXIT_BRANCH && c.pc == pc && c.x[0] == 2 && c.x[1] == 3);
}
#endif

static void bench(const char *name, const uint32_t *words, int n, bool run)
{
    enum { REPEATS = 50000, TRIPS = 10000000 };
    prepare(words, n);
    double start = now();
    size_t bytes = 0;
    for (int i = 0; i < REPEATS; i++) bytes = generate(n, false, false, false);
    printf("emit_%s,%.5f,%zu\n", name, (now()-start)/REPEATS, bytes);
    if (run) {
        generate(n, false, true, false);
        hao_cpu c = {.pc=pc, .rt_exit=(uintptr_t)exit_stub, .rt_helper=(uintptr_t)a64_exec_helper,
                     .x={TRIPS,1,3,7,(uintptr_t)data, [29]=17, [30]=31, [31]=(uintptr_t)(data+128)}};
        start = now();
        assert(jit_enter(&c, block) == HAO_EXIT_BRANCH && c.pc == pc+4u*n && !c.x[0]);
        printf("run_%s,%.5f,%d\n", name, (now()-start)/TRIPS, TRIPS);
        assert(c.x[29] == 17 && c.x[30] == 31 && c.x[31] == (uintptr_t)(data+128));
    }
}

/* Benchmark raw Demo bytes or scan a thin Mach-O's __TEXT,__text once.
 * Static words may include padding, jump tables and unreachable traps.
 * The helper count describes emitted sites, not runtime calls. */
static void translate_text(const char *path, char **section, bool scan)
{
    FILE *f = fopen(path, "rb");
    assert(f && !fseek(f, 0, SEEK_END));
    long end = ftell(f);
    long offset = section ? strtol(section[0], NULL, 0) : 0;
    long size = section ? strtol(section[1], NULL, 0) : end;
    assert(offset >= 0 && size > 0 && !(size & 3) && size <= end - offset);
    assert(!fseek(f, offset, SEEK_SET));
    uint32_t *text = malloc(size);
    assert(text && fread(text, 1, size, f) == (size_t)size);
    fclose(f);
    prepare(text, 1);
    uint64_t lo = section ? strtoull(section[2], NULL, 0) : image.base + 0x8f0, hi = lo+size;
    assert(hi > lo && !(lo & 3));
    image.code_lo[0] = lo;
    image.code_hi[0] = hi;
    image.code_delta = (uintptr_t)text-lo;
    int repeats = scan ? 1 : 1500;
    uint64_t cpu = scan ? hao_cpu_host() & HAO_CPU_JIT : 0;
    size_t blocks = 0, bytes = 0, traps = 0, zeros = 0;
    double start = now();
    for (int i = 0; i < repeats; i++) {
        size_t used = 0;
        blocks = bytes = 0;
        for (uint64_t a = lo; a < hi; ) {
            struct aot_link links[128];
            uint32_t words[MAX_BLOCK_INSNS];
            int n = fetch_block(a, &image, words);
            assert(n > 0);
            tctx t = {.base=image.base, .base_slot=arena+1024, .cpu=cpu, .links=links, .caplinks=COUNT(links),
#ifdef BENCH_BASE
                      .wknown=true,
#endif
            };
            assert(used < MAX_BLOCK_BYTES);
            xb_init(&t.b, block + used, MAX_BLOCK_BYTES - used);
            emit_block(&t, a, words, n);
            assert(!t.b.bad && !t.b.overflow);
            bytes += xb_len(&t.b);
            blocks++;
            if (scan) {
                uint32_t last = words[n-1] & 0xFFE0001Fu;
                traps += last == 0xD4200000 || last == 0xD4400000;
                zeros += words[n-1] == 0;
            } else used += (xb_len(&t.b)+15) & ~(size_t)15;
            a += n * 4u;
        }
    }
    if (scan) {
        assert(st_native + st_helper == st_insns && st_insns == (uint64_t)size / 4);
        printf("blocks=%zu words=%zu native=%zu helper_sites=%zu brk_hlt=%zu zero_words=%zu bytes=%zu\n",
               blocks, (size_t)st_insns, (size_t)st_native, (size_t)st_helper, traps, zeros, bytes);
    } else printf("emit_demo_%zu,%.5f,%zu\n", blocks, (now()-start)/(repeats*blocks), bytes);
    free(text);
}

int main(int argc, char **argv)
{
    alarm(90);
    bool measure = argc > 1 && !strcmp(argv[1], "--bench");
    init(!measure && argc > 1 && !strcmp(argv[1], "--stats"));
    if (argc == 6 && !strcmp(argv[1], "--scan")) {
        translate_text(argv[2], argv+3, true);
    } else if (measure) {
        const uint32_t guard[] = {0xf9400028,0xb4000088}, tag[] = {0xf9400028,0x36380088};
        const uint32_t call[] = {0xa9bd7bfd,0x910003fd,0xf9400028,0x94000004};
        const uint32_t ret[] = {0xa8c37bfd,0xd65f03c0};
        const uint32_t stack[] = {0xa9bf7bfd,0xa8c17bfd,0xf1000400,0x54ffffa1};
        const uint32_t acquire[] = {0xd9408086,0x8b060021,0xf1000400,0x54ffffa1};
        const uint32_t prefetch[] = {0xf8a27880,0x8b000021,0xf1000400,0x54ffffa1};
        const uint32_t select[] = {0xeb01001f,0x9a821021,0x1a9f17e6,0xf1000400,0x54ffff81};
#define BENCH(a, run) bench(#a, a, COUNT(a), run)
        BENCH(sum, true); BENCH(cbnz, true); BENCH(madd, true); BENCH(indexed, true); BENCH(mixed, true);
        BENCH(guard, false); BENCH(tag, false); BENCH(call, false); BENCH(ret, false);
        BENCH(stack, true); BENCH(acquire, true); BENCH(prefetch, true);
        BENCH(select, true);
#undef BENCH
        for (int mode = 0; mode < 3; mode++) bench_single(mode);
        bench_trace(128, false); bench_trace(128, true);
        bench_trace(256, false); bench_trace(256, true);
        if (argc > 2) translate_text(argv[2], argc == 6 ? argv+3 : NULL, false);
    } else {
#ifndef BENCH_BASE
        check_buffer();
        check_addresses();
        check_recovery();
        check_cache();
        check_dispatch();
        differential();
        check_conditions();
        check_memory();
        check_traps();
        check_fp_bits();
        check_fnmul();
        uint32_t pair[] = {0xf100047f,0xb4000040,0x36000080};
        for (int i = 0; i < 3; i++) check(pair, 3, i, 0);
        printf("PASS: %u JIT/interpreter comparisons, recovery, dispatch and cache%s\n",
               checked, jit_count_dispatch ? " (instrumented)" : "");
#endif
    }
    free(table);
    munmap(arena, SPACE);
    return 0;
}
