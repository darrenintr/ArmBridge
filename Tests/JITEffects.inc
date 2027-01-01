/* Run the same block twice at the same data addresses. Restore all bytes
 * before entering generated code so that a missed store cannot pass. */
static void check_effects(const uint32_t *code, int n, uint64_t index, bool tagged, int reason)
{
    uint64_t original[COUNT(data)], expected[COUNT(data)];
    memcpy(original, data, sizeof data);
    prepare(code, n);
    uint64_t helpers = st_helper;
    generate(n, checked & 1, false, true);
    assert(st_helper - helpers == (reason == HAO_EXIT_UNDEF ? 1u : 0u));
    hao_cpu c = {.pc=pc, .rt_exit=(uintptr_t)exit_stub, .rt_helper=(uintptr_t)a64_exec_helper};
    for (int r = 0; r < 32; r++) {
        c.x[r] = 0x9123456789abcdefull * (r+1);
        c.v[r].d[0] = c.x[r];
        c.v[r].d[1] = ~c.x[r];
    }
    c.x[0] = index;
    c.x[4] = c.x[31] = (uintptr_t)(data+128) | (tagged ? 0xabull << 56 : 0);
    hao_set_nzcv(&c, checked & 15);
    hao_cpu ref = c;
    int result = HAO_EXIT_NONE;
    for (int k = 0; k < n && result == HAO_EXIT_NONE; k++)
        result = a64_exec(&ref, code[k], ref.pc);
    assert(result == reason);
    memcpy(expected, data, sizeof data);
    memcpy(data, original, sizeof data);
    int actual = jit_enter(&c, block);
    if (actual != (reason ? reason : HAO_EXIT_BRANCH) || c.pc != ref.pc || c.exit_insn != ref.exit_insn ||
        hao_nzcv(&c) != hao_nzcv(&ref) || memcmp(c.x, ref.x, sizeof c.x) ||
        memcmp(c.v, ref.v, sizeof c.v) || memcmp(data, expected, sizeof data)) {
        fprintf(stderr, "memory/exit case %u failed, reason %d vs %d:", checked, actual, reason);
        for (int k = 0; k < n; k++) fprintf(stderr, " %08x", code[k]);
        fprintf(stderr, "\n");
        abort();
    }
    memcpy(data, original, sizeof data);
    checked++;
}

static void check_memory(void)
{
    /* Signed imm9 extrema, unaligned accesses, sign extension into W/X,
     * tagged data addresses, SP vs ZR and overlapping base/destination. */
    const int offsets[] = {-256,-9,-1,0,1,8,255};
    for (int form = 0; form < 2; form++) for (unsigned size = 0; size < 4; size++)
        for (unsigned op = 0; op < 4; op++) for (int k = 0; k < COUNT(offsets); k++) {
            bool invalid = (op == 3 && size >= 2) || (op == 2 && size == 3);
            unsigned rn = k & 1 ? 31 : 4, rt = k < 2 ? 31 : k == 4 ? 4 : 2;
            uint32_t i = (form ? 0x19000000u : 0x38000800u) | size << 30 | op << 22 |
                         ((unsigned)offsets[k] & 511) << 12 | rn << 5 | rt;
            uint32_t code[] = {0xf100041f, i, 0x9a020085}; /* cmp; access; adc x5,x4,x2 */
            check_effects(code, COUNT(code), k, k % 3 != 0, invalid ? HAO_EXIT_UNDEF : HAO_EXIT_NONE);
        }

    /* A cached index is read both by the access and after it. Include
     * vector scale 16, negative SXTW, dirty upper halves and aliasing. */
    const uint32_t forms[] = {0xf8200800,0xf8600800,0xb8a00800,0x3ca00800,0x3ce00800,0xf8a00800};
    for (int f = 0; f < COUNT(forms); f++) for (unsigned opt = 0; opt < 8; opt++)
        for (unsigned scale = 0; scale < 2; scale++) for (int k = 0; k < 4; k++) {
            unsigned rm = k == 3 ? 31 : 5, rt = k == 0 ? 5 : k == 1 ? 4 : 2;
            uint32_t i = forms[f] | rm << 16 | opt << 13 | scale << 12 | 4 << 5 | rt;
            uint64_t index = opt == 2 ? 0x8765432100000003ull : opt == 6 ? 0x12345678fffffffdull : 3;
            uint32_t code[] = {0xaa0003e5,0xf100041f,i,0x9a050086};
            check_effects(code, COUNT(code), index, false, opt & 2 ? HAO_EXIT_NONE : HAO_EXIT_UNDEF);
        }

    const unsigned pairs[][2] = {{29,30},{20,19},{0,1},{30,31},{31,30},{31,31},{7,7}};
    for (int p = 0; p < COUNT(pairs); p++) for (unsigned mode = 0; mode < 4; mode++)
        for (unsigned load = 0; load < 2; load++) for (int off = -2; off <= 2; off++) {
            unsigned rt = pairs[p][0], rt2 = pairs[p][1];
            uint32_t i = 0xa80003e0 | mode << 23 | load << 22 | ((unsigned)off & 127) << 15 | rt2 << 10 | rt;
            uint32_t code[] = {0x91000400,i,0x8b010002}; /* cache x0, then read both x0 and x1 */
            check_effects(code, COUNT(code), 13, false, load && rt == rt2 ? HAO_EXIT_UNDEF : HAO_EXIT_NONE);
        }
}

static void check_traps(void)
{
    const uint32_t ops[] = {0xd4000001,0xd4200000,0xd4400000,0xd4200001};
    const int reasons[] = {HAO_EXIT_SVC,HAO_EXIT_BRK,HAO_EXIT_HLT,HAO_EXIT_UNDEF};
    const unsigned imm[] = {0,1,0x8000,0xffff};
    for (int k = 0; k < COUNT(ops); k++) for (int j = 0; j < COUNT(imm); j++) {
        uint32_t code[] = {0xf1000400,ops[k] | imm[j] << 5};
        check_effects(code, COUNT(code), j, false, reasons[k]);
    }
    const uint32_t udf[] = {0xf1000400,0};
    check_effects(udf, COUNT(udf), 0, false, HAO_EXIT_UDF);
}

static void check_fp_bits(void)
{
    for (unsigned type = 0; type < 4; type++) {
        if (type == 2) continue;
        unsigned t = type << 22;
        for (unsigned imm = 0; imm < 256; imm++) {
            uint32_t code[] = {
                0x1e201001 | t | imm << 13,             /* fmov f1,#imm */
                0x1e204022 | t, 0x1e20c043 | t,         /* fmov f2,f1; fabs f3,f2 */
                0x1e214021 | t,                         /* fneg f1,f1 */
                0x1e230c24 | t | (imm >> 4) << 12,      /* fcsel f4,f1,f3,cond */
                0x9a010009                              /* ADC reads the preserved carry */
            };
            check_effects(code, COUNT(code), 0, false, HAO_EXIT_NONE);
        }
        for (unsigned sf = 0; sf < 2; sf++) {
            unsigned op = t | sf << 31;
            uint32_t code[] = {
                0x1e270001 | op, 0x1e260022 | op,        /* GPR -> FP -> GPR */
                0x1e20c023 | t, 0x1e214024 | t,         /* keep NaN payloads */
                0x1e2703e5 | op, 0x1e26003f | op         /* XZR source and destination */
            };
            bool valid = type == 3 || type == sf;
            check_effects(code, valid ? COUNT(code) : 1, 0xfff00000ff807c01ull, false,
                          valid ? HAO_EXIT_NONE : HAO_EXIT_UNDEF);
        }
    }
    uint32_t lanes[] = {0x9eaf0001,0x9eae0022,0x9eaf03e1,0x9eae003f};
    check_effects(lanes, COUNT(lanes), 0xfe00000001234567ull, false, HAO_EXIT_NONE);
}

static unsigned declines;
static int count_decline(hao_cpu *c, uint64_t descriptor, uint64_t a, unsigned declined)
{
    assert(declined);
    declines++;
    return a64_exec_helper(c, descriptor, a);
}

static void check_fnmul(void)
{
    /* Normal, inexact, signed zero, tiny input/result, overflow, infinity
     * and NaN. Compare sticky exception bits with a fresh host environment
     * for each run. The result aliases each source in turn. */
    const uint64_t operands[][2] = {
        {0x3ff8000000000000,0xc000000000000000}, {0xbff0000000000001,0x3ff0000000000001},
        {0x8000000000000000,0x3ff0000000000000}, {1,0x3ff0000000000000},
        {0x0010000000000000,0x3fd0000000000000}, {0x7fefffffffffffff,0x4000000000000000},
        {0x7ff0000000000000,0}, {0xfff8000000001234,0x3ff0000000000000},
        {0x7ff0000000000123,0x7ff8000000004567}
    };
    fenv_t saved;
    assert(fegetenv(&saved) == 0);
    for (unsigned rd = 0; rd <= 2; rd++) {
        uint32_t code[] = {0xf100041f,0x1e628820 | rd,0x9a010005};
        prepare(code, COUNT(code));
        generate(COUNT(code), rd == 1, false, true);
        for (unsigned mode = 0; mode < 16; mode++) for (int k = 0; k < COUNT(operands); k++) {
            hao_cpu c = {.pc=pc, .rt_exit=(uintptr_t)exit_stub, .rt_helper=(uintptr_t)count_decline};
            c.x[0] = k;
            memset(c.v, 0xa5, sizeof c.v);
            c.v[1].d[0] = operands[k][0];
            c.v[2].d[0] = operands[k][1];
            hao_cpu ref = c;
            a64_fpcr_write(&ref, mode << 22);
            a64_fpsr_write(&ref, 1u << 27);
            for (int j = 0; j < COUNT(code); j++) assert(a64_exec(&ref, code[j], ref.pc) == HAO_EXIT_NONE);
            uint32_t status = a64_fpsr_read(&ref);
            a64_fpcr_write(&c, mode << 22);
            a64_fpsr_write(&c, 1u << 27);
            declines = 0;
            assert(jit_enter(&c, block) == HAO_EXIT_BRANCH);
            /* Positive overflow rounds to max finite under RM and RZ.
             * SSE already set OFC|IXC, so this result can stay inline. */
            bool finite_overflow = k == 5 && (mode & 2);
            assert(declines == (unsigned)(k >= 2 && !finite_overflow));
            assert(a64_fpsr_read(&c) == status && a64_fpcr_read(&c) == mode << 22);
            assert(c.pc == ref.pc && hao_nzcv(&c) == hao_nzcv(&ref) && !memcmp(c.x, ref.x, sizeof c.x));
            assert(!memcmp(c.v, ref.v, sizeof c.v));
            checked++;
        }
    }
    assert(fesetenv(&saved) == 0);
}
