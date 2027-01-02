/*
 * Swift's Intel standard library does not implement binary16 arithmetic.
 * Handle only the exact arm64 Swift signatures below. In particular
 * half arguments live in h0/h1, not in integer registers or host float slots.
 */
#include "hao/runtime.h"
#include <dlfcn.h>
#include <math.h>
#include <string.h>

static uint16_t bits(double value)
{
    _Float16 h = (_Float16)value;
    uint16_t result;
    memcpy(&result, &h, sizeof result);
    return result;
}

static double value(uint16_t raw)
{
    _Float16 h;
    memcpy(&h, &raw, sizeof h);
    return (double)h;
}

enum operation {
    IDENTITY, NARROW_LITERAL, RAW, FROM_RAW, PARTS, SIGN, MAGNITUDE, COPY_SIGN, NEG, SCALE,
    EXP_BITS, FRAC_BITS, EXPONENT, SIGNIFICAND, WIDTH, BINADE, ULP, NEXT, PAYLOAD,
    FINITE, INFINITE, NORMAL, SUBNORMAL, ZERO, NAN_VALUE, SIGNALING, CANONICAL,
    EQUAL, LESS, LESS_EQUAL, ADD, SUB, MUL, DIV, SET, NEGATE, SQRT, REM, MOD, FMA,
    ADD_ASSIGN, SUB_ASSIGN, MUL_ASSIGN, DIV_ASSIGN, FROM_INT, FROM_FLOAT, FROM_DOUBLE,
    TO_FLOAT, TO_DOUBLE, EXACT_HALF, EXACT_FLOAT, EXACT_DOUBLE, FLOAT_EXACT, DOUBLE_EXACT,
    CONSTANT, HALF_CONSTANT, INTEGER, EXACT_INTEGER
};

#define HALF "_$ss7Float16V"
#define INT_CONV(prefix, result, width) \
    { "_$s" prefix "y" result "s7Float16VcfC", INTEGER, width }, \
    { "_$s" prefix "7exactly" result "Sgs7Float16V_tcfC", EXACT_INTEGER, width }

static const struct entry {
    const char *name;
    enum operation op;
    int parameter;
} entries[] = {
    // Apple arm64 uses a Double literal for all three precisions. Intel
    // Swift also has an extended-precision literal ABI, so never forward
    // these device declarations to a native extended-precision initializer.
    { "_$sSd20_builtinFloatLiteralSdBf64__tcfC", IDENTITY },
    { "_$sSf20_builtinFloatLiteralSfBf64__tcfC", NARROW_LITERAL },
    { HALF "10bitPatternABs6UInt16V_tcfC", FROM_RAW },
    { HALF "10bitPatterns6UInt16Vvg", RAW },
    { HALF "4sign18exponentBitPattern011significanddE0ABs17FloatingPointSignO_Sus6UInt16VtcfC", PARTS },
    { HALF "4sign8exponent11significandABs17FloatingPointSignO_SiABtcfC", SCALE },
    { HALF "4signs17FloatingPointSignOvg", SIGN },
    { HALF "11isSignMinusSbvg", SIGN },
    { HALF "9magnitudeABvg", MAGNITUDE },
    { HALF "6signOf09magnitudeC0A2B_ABtcfC", COPY_SIGN },
    { HALF "18exponentBitPatternSuvg", EXP_BITS },
    { HALF "21significandBitPatterns6UInt16Vvg", FRAC_BITS },
    { HALF "8exponentSivg", EXPONENT },
    { HALF "11significandABvg", SIGNIFICAND },
    { HALF "16significandWidthSivg", WIDTH },
    { HALF "6binadeABvg", BINADE },
    { HALF "3ulpABvg", ULP },
    { HALF "6nextUpABvg", NEXT },
    { HALF "3nan9signalingABs6UInt16V_SbtcfC", PAYLOAD },
    { HALF "8isFiniteSbvg", FINITE },
    { HALF "10isInfiniteSbvg", INFINITE },
    { HALF "8isNormalSbvg", NORMAL },
    { HALF "11isSubnormalSbvg", SUBNORMAL },
    { HALF "6isZeroSbvg", ZERO },
    { HALF "5isNaNSbvg", NAN_VALUE },
    { HALF "14isSignalingNaNSbvg", SIGNALING },
    { HALF "11isCanonicalSbvg", CANONICAL },
    { HALF "16exponentBitCountSivgZ", CONSTANT, 5 },
    { HALF "19significandBitCountSivgZ", CONSTANT, 10 },
    { HALF "13_exponentBiasSuvgZ", CONSTANT, 15 },
    { HALF "17_infinityExponentSuvgZ", CONSTANT, 31 },
    { HALF "13_quietNaNMasks6UInt16VvgZ", CONSTANT, 512 },
    { HALF "16_significandMasks6UInt16VvgZ", CONSTANT, 1023 },
    { HALF "8infinityABvgZ", HALF_CONSTANT, 0x7c00 },
    { HALF "12signalingNaNABvgZ", HALF_CONSTANT, 0x7d00 },
    { HALF "3nanABvgZ", HALF_CONSTANT, 0x7e00 },
    { HALF "8quietNaNABvgZ", HALF_CONSTANT, 0x7e00 },
    { HALF "23greatestFiniteMagnitudeABvgZ", HALF_CONSTANT, 0x7bff },
    { HALF "20leastNormalMagnitudeABvgZ", HALF_CONSTANT, 0x0400 },
    { HALF "21leastNonzeroMagnitudeABvgZ", HALF_CONSTANT, 1 },
    { HALF "8ulpOfOneABvgZ", HALF_CONSTANT, 0x1400 },
    { HALF "2piABvgZ", HALF_CONSTANT, 0x4248 },
    { HALF "7isEqual2toSbAB_tF", EQUAL },
    { HALF "6isLess4thanSbAB_tF", LESS },
    { HALF "19isLessThanOrEqualToySbABF", LESS_EQUAL },
    { HALF "1sopyA2BFZ", NEG },
    { HALF "1poiyA2B_ABtFZ", ADD },
    { HALF "1soiyA2B_ABtFZ", SUB },
    { HALF "1moiyA2B_ABtFZ", MUL },
    { HALF "1doiyA2B_ABtFZ", DIV },
    { HALF "8advanced2byA2B_tF", ADD },
    { HALF "8distance2toA2B_tF", SUB },
    { HALF "2peoiyyABz_ABtFZ", ADD_ASSIGN },
    { HALF "2seoiyyABz_ABtFZ", SUB_ASSIGN },
    { HALF "2meoiyyABz_ABtFZ", MUL_ASSIGN },
    { HALF "2deoiyyABz_ABtFZ", DIV_ASSIGN },
    { HALF "6negateyyF", NEGATE },
    { HALF "14formSquareRootyyF", SQRT },
    { HALF "13formRemainder10dividingByyAB_tF", REM },
    { HALF "23formTruncatingRemainder10dividingByyAB_tF", MOD },
    { HALF "10addProductyyAB_ABtF", FMA },
    { HALF "6_valueBf16_vs", SET },
    { HALF "6_valueBf16_vg", IDENTITY },
    { HALF "yABBf16_cfC", IDENTITY },
    { HALF "yA2BcfC", IDENTITY },
    { HALF "12floatLiteralA2B_tcfC", IDENTITY },
    { HALF "20_builtinFloatLiteralABBf64__tcfC", FROM_DOUBLE },
    { HALF "14integerLiteralABs5Int64V_tcfC", FROM_INT },
    { HALF "yABSicfC", FROM_INT },
    { HALF "yABSfcfC", FROM_FLOAT },
    { HALF "yABSdcfC", FROM_DOUBLE },
    { HALF "7exactlyABSgAB_tcfC", EXACT_HALF },
    { HALF "7exactlyABSgSf_tcfC", EXACT_FLOAT },
    { HALF "7exactlyABSgSd_tcfC", EXACT_DOUBLE },
    { "_$sSfySfs7Float16VcfC", TO_FLOAT },
    { "_$sSdySds7Float16VcfC", TO_DOUBLE },
    { "_$sSf7exactlySfSgs7Float16V_tcfC", FLOAT_EXACT },
    { "_$sSd7exactlySdSgs7Float16V_tcfC", DOUBLE_EXACT },
    // Negative widths are signed destinations.
    INT_CONV("Si", "Si", -64), INT_CONV("Su", "Su", 64),
    INT_CONV("s4Int8V", "AB", -8), INT_CONV("s5UInt8V", "AB", 8),
    INT_CONV("s5Int16V", "AB", -16), INT_CONV("s6UInt16V", "AB", 16),
    INT_CONV("s5Int32V", "AB", -32), INT_CONV("s6UInt32V", "AB", 32),
    INT_CONV("s5Int64V", "AB", -64), INT_CONV("s6UInt64V", "AB", 64),
};

static void integer_result(hao_cpu *c, double x, int parameter, bool exact)
{
    unsigned width = parameter < 0 ? -parameter : parameter;
    double limit = ldexp(1., width - (parameter < 0));
    double truncated = trunc(x);
    bool valid = truncated >= (parameter < 0 ? -limit : 0.) && truncated < limit;
    // All finite halves are in Int64 range. Swift's plain conversion
    // traps for nonfinite and out-of-range inputs, exactly: returns nil.
    if (!exact && !valid) __builtin_trap();
    bool none = !valid || x != truncated;
    uint64_t raw = valid ? (uint64_t)(int64_t)truncated : 0;
    if (width == 64) {
        c->x[0] = raw;
        if (exact) c->x[1] = none;
    } else {
        c->x[0] = raw & ((1ull << width) - 1);
        if (exact && none) c->x[0] = 1ull << width;
    }
}

static void scalar(hao_thread *t, uint64_t index)
{
    hao_cpu *c = &t->cpu;
    const struct entry *e = &entries[index];
    uint16_t a = c->v[0].h[0], b = c->v[1].h[0], mag = a & 0x7fff;
    unsigned exp = mag >> 10, frac = mag & 1023;
    uint64_t *x = c->x;
    uint16_t *r = &c->v[0].h[0];
    // Mutating methods take swiftself in x20. Static assignment operators
    // take an ordinary inout first argument in x0.
    uint16_t *self = (uint16_t *)(uintptr_t)x[20], *lhs = (uint16_t *)(uintptr_t)x[0];
    switch (e->op) {
    case IDENTITY: break;
    case NARROW_LITERAL: c->v[0].f[0] = (float)c->v[0].df[0]; break;
    case CONSTANT: x[0] = e->parameter; break;
    case HALF_CONSTANT: *r = e->parameter; break;
    case RAW: x[0] = a; break;
    case FROM_RAW: *r = x[0]; break;
    case PARTS: *r = ((x[0]&1)<<15) | ((x[1]&31)<<10) | (x[2]&1023); break;
    case SIGN: x[0] = a >> 15; break;
    case MAGNITUDE: *r = mag; break;
    case COPY_SIGN: *r = (a & 0x8000) | (b & 0x7fff); break;
    case NEG: *r = a ^ 0x8000; break;
    case EXP_BITS: x[0] = exp; break;
    case FRAC_BITS: x[0] = frac; break;
    case EXPONENT:
        x[0] = exp == 31 ? INT64_MAX : !mag ? INT64_MIN : ilogb(value(a));
        break;
    case SIGNIFICAND:
        *r = mag > 0x7c00 ? a : exp == 31 || !mag ? mag :
             bits(scalbn(value(mag), -ilogb(value(mag))));
        break;
    case WIDTH:
        x[0] = exp == 31 || !mag ? -1 : !frac ? 0 :
               (exp ? 10 : 31 - __builtin_clz(frac)) - __builtin_ctz(frac);
        break;
    case BINADE:
        *r = exp == 31 ? 0x7e00 : !exp && frac ?
             (a & 0x8000) | (1u << (31 - __builtin_clz(frac))) : a & 0xfc00;
        break;
    case ULP: *r = exp == 31 ? 0x7e00 : !exp ? 1 : bits(ldexp(1., (int)exp-25)); break;
    case NEXT:
        *r = mag > 0x7c00 ? a | 0x200 : a == 0x7c00 ? a : !mag ? 1 :
             a + (a & 0x8000 ? -1 : 1);
        break;
    case SCALE: {
        int64_t n = x[1];
        uint16_t s = a ^ ((x[0]&1)<<15);
        // Swift scales in representable normal steps. Preserve rounding
        // at the subnormal boundary and bound the work for extreme Ints.
        if (!mag || exp == 31) { *r = s; break; }
        if (n < -42) n = -42;
        if (n > 45) n = 45;
        while (n < -14) { s = bits(scalbn(value(s), -14)); n += 14; }
        while (n > 15) { s = bits(scalbn(value(s), 15)); n -= 15; }
        *r = bits(scalbn(value(s), (int)n));
        break;
    }
    case PAYLOAD:
        if ((uint16_t)x[0] > 255) __builtin_trap();
        *r = ((x[1]&1) ? 0x7d00 : 0x7e00) | x[0];
        break;
    case FINITE: x[0] = exp != 31; break;
    case INFINITE: x[0] = mag == 0x7c00; break;
    case NORMAL: x[0] = exp && exp != 31; break;
    case SUBNORMAL: x[0] = !exp && frac; break;
    case ZERO: x[0] = !mag; break;
    case NAN_VALUE: x[0] = mag > 0x7c00; break;
    case SIGNALING: x[0] = mag > 0x7c00 && !(frac & 512); break;
    case CANONICAL: x[0] = 1; break; // binary16 with subnormal support
    // Nonmutating instance methods pass the scalar receiver last.
    case EQUAL: x[0] = value(b) == value(a); break;
    case LESS: x[0] = value(b) < value(a); break;
    case LESS_EQUAL: x[0] = value(b) <= value(a); break;
    case ADD: *r = bits(value(a) + value(b)); break;
    case SUB: *r = bits(value(a) - value(b)); break;
    case MUL: *r = bits(value(a) * value(b)); break;
    case DIV: *r = bits(value(a) / value(b)); break;
    case SET: *self = a; break;
    case NEGATE: *self ^= 0x8000; break;
    case SQRT: *self = bits(sqrt(value(*self))); break;
    case REM: *self = bits(remainder(value(*self), value(a))); break;
    case MOD: *self = bits(fmod(value(*self), value(a))); break;
    case FMA: *self = bits(fma(value(a), value(b), value(*self))); break;
    case ADD_ASSIGN: *lhs = bits(value(*lhs) + value(a)); break;
    case SUB_ASSIGN: *lhs = bits(value(*lhs) - value(a)); break;
    case MUL_ASSIGN: *lhs = bits(value(*lhs) * value(a)); break;
    case DIV_ASSIGN: *lhs = bits(value(*lhs) / value(a)); break;
    case FROM_INT: *r = bits((double)(int64_t)x[0]); break;
    case FROM_FLOAT: *r = bits(c->v[0].f[0]); break;
    case FROM_DOUBLE: *r = bits(c->v[0].df[0]); break;
    case TO_FLOAT: c->v[0].f[0] = value(a); break;
    case TO_DOUBLE: c->v[0].df[0] = value(a); break;
    // A scalar Optional has a trailing tag. Values through 32 bits and
    // the tag are packed together. A 64-bit payload uses a second GPR.
    case EXACT_HALF: x[0] = mag > 0x7c00 ? 0x10000 : a; break;
    case EXACT_FLOAT: case EXACT_DOUBLE: {
        double source = e->op == EXACT_FLOAT ? c->v[0].f[0] : c->v[0].df[0];
        uint16_t h = bits(source);
        x[0] = value(h) == source ? h : 0x10000;
        break;
    }
    case FLOAT_EXACT: {
        float f = value(a);
        uint32_t raw;
        memcpy(&raw, &f, sizeof raw);
        x[0] = mag > 0x7c00 ? 1ull << 32 : raw;
        break;
    }
    case DOUBLE_EXACT: {
        double d = value(a);
        memcpy(x, &d, sizeof d);
        x[1] = mag > 0x7c00;
        break;
    }
    case INTEGER: case EXACT_INTEGER: integer_result(c, value(a), e->parameter, e->op == EXACT_INTEGER); break;
    }
}


// arm64 swiftcc splits a pair of halves into h0/h1, pads three lanes to
// four, and uses successive 128-bit registers for wider vectors. SIMD64
// storage is indirect. The SIMD overlay exports math only through 32 lanes.
enum vector_op {
    COUNT, INIT, GET, PUT, LOAD, STORE, ABS, CEIL, FLOOR, TRUNC, RINT, ROOT,
    MIN, MAX, MIN_SCALAR, MAX_SCALAR, MODIFY_STORAGE, MODIFY_LANE
};
struct vector_entry { const char *name; enum vector_op op; unsigned lanes; };

#define STORAGE(n, prefix) \
    { HALF prefix "StorageV11scalarCountSivg", COUNT, n }, \
    { HALF prefix "StorageVADycfC", INIT, n }, \
    { HALF prefix "StorageVyABSicig", GET, n }, \
    { HALF prefix "StorageVyABSicis", PUT, n }, \
    { HALF prefix "StorageVyABSiciM", MODIFY_LANE, n }, \
    { HALF prefix "StorageV6_valueBf16_Bv" #n "_vM", MODIFY_STORAGE, n }, \
    { HALF prefix "StorageV6_valueBf16_Bv" #n "_vg", LOAD, n }, \
    { HALF prefix "StorageV6_valueBf16_Bv" #n "_vs", STORE, n }

static const struct vector_entry storage[] = {
    { HALF "6_valueBf16_vM", MODIFY_STORAGE, 1 },
    STORAGE(2, "12SIMD2"), STORAGE(4, "12SIMD4"), STORAGE(8, "12SIMD8"),
    STORAGE(16, "13SIMD16"), STORAGE(32, "13SIMD32"), STORAGE(64, "13SIMD64"),
};

#define SIMD "_$s4simd"
#define MATH(n, type) \
    { SIMD "3absy" type "Vys7Float16VGAGF", ABS, n }, \
    { SIMD "4ceily" type "Vys7Float16VGAGF", CEIL, n }, \
    { SIMD "5floory" type "Vys7Float16VGAGF", FLOOR, n }, \
    { SIMD "5truncy" type "Vys7Float16VGAGF", TRUNC, n }, \
    { SIMD "4rinty" type "Vys7Float16VGAGF", RINT, n }, \
    { SIMD "4sqrty" type "Vys7Float16VGAGF", ROOT, n }, \
    { SIMD "3miny" type "Vys7Float16VGAG_AGtF", MIN, n }, \
    { SIMD "3maxy" type "Vys7Float16VGAG_AGtF", MAX, n }, \
    { SIMD "3miny" type "Vys7Float16VGAG_AFtF", MIN_SCALAR, n }, \
    { SIMD "3maxy" type "Vys7Float16VGAG_AFtF", MAX_SCALAR, n }

static const struct vector_entry math_ops[] = {
    MATH(2, "s5SIMD2"), MATH(3, "s5SIMD3"), MATH(4, "s5SIMD4"),
    MATH(8, "s5SIMD8"), MATH(16, "s6SIMD16"), MATH(32, "s6SIMD32"),
};

static uint16_t *lane(hao_cpu *c, unsigned n, unsigned start, unsigned i)
{
    if (n == 2) return &c->v[start+i].h[0];
    return &c->v[start+i/8].h[i%8];
}

// Swift's caller-allocated yield-once ABI supplies a 32-byte frame in x0.
// A stored property yields its address directly. The computed subscript
// materializes one lane and writes it back on normal and throwing exits.
typedef struct {
    uint16_t *destination;
    uint16_t value;
} half_modify_frame;
_Static_assert(sizeof(half_modify_frame) <= 32, "Swift coroutine frame");

static void resume_modify(hao_thread *t, uint64_t write_back)
{
    if (write_back) {
        const half_modify_frame *frame = (const void *)(uintptr_t)t->cpu.x[0];
        *frame->destination = frame->value;
    }
}

static void vector(hao_thread *t, uint64_t arg)
{
    const struct vector_entry *e = (const void *)(uintptr_t)arg;
    hao_cpu *c = &t->cpu;
    unsigned n = e->lanes;
    uint16_t *self = (uint16_t *)(uintptr_t)c->x[20];
    switch (e->op) {
    case COUNT: c->x[0] = n; return;
    case MODIFY_STORAGE:
        c->x[1] = (uintptr_t)self;
        c->x[0] = hao_trap_address("Float16._value.modify.resume", resume_modify, 0);
        return;
    case MODIFY_LANE: {
        half_modify_frame *frame = (void *)(uintptr_t)c->x[0];
        uint32_t i = c->x[1];
        if (i >= n) __builtin_trap();
        frame->destination = self + i;
        frame->value = self[i];
        c->x[1] = (uintptr_t)&frame->value;
        c->x[0] = hao_trap_address("Float16.SIMDStorage.subscript.modify.resume", resume_modify, 1);
        return;
    }
    case INIT:
        if (n == 64) memset((void *)(uintptr_t)c->x[8], 0, n*2);
        else for (unsigned i = 0; i < n; ++i) *lane(c, n, 0, i) = 0;
        return;
    case GET: case PUT: {
        uint32_t i = c->x[0];
        if (i >= n) __builtin_trap();
        if (e->op == PUT) self[i] = c->v[0].h[0];
        else c->v[0].h[0] = n == 64 ? ((const uint16_t *)(uintptr_t)c->x[1])[i] : *lane(c, n, 0, i);
        return;
    }
    case LOAD:
        if (n == 64) memmove((void *)(uintptr_t)c->x[8], (void *)(uintptr_t)c->x[0], n*2);
        return;
    case STORE:
        if (n == 64) memmove(self, (void *)(uintptr_t)c->x[0], n*2);
        else for (unsigned i = 0; i < n; ++i) self[i] = *lane(c, n, 0, i);
        return;
    default: break;
    }
    unsigned second = n == 2 ? 2 : (n+7)/8;
    for (unsigned i = 0; i < n; ++i) {
        uint16_t *p = lane(c, n, 0, i);
        switch (e->op) {
        case ABS: *p &= 0x7fff; break;
        case CEIL: *p = bits(ceil(value(*p))); break;
        case FLOOR: *p = bits(floor(value(*p))); break;
        case TRUNC: *p = bits(trunc(value(*p))); break;
        case RINT: *p = bits(rint(value(*p))); break;
        case ROOT: *p = bits(sqrt(value(*p))); break;
        case MIN: case MAX: case MIN_SCALAR: case MAX_SCALAR: {
            uint16_t other = e->op == MIN || e->op == MAX ?
                *lane(c, n, second, i) : c->v[second].h[0];
            // The overlay keeps the first operand on ties or when the
            // second is NaN. Preserve the selected bit pattern verbatim.
            double a = value(*p), b = value(other);
            bool min = e->op == MIN || e->op == MIN_SCALAR;
            if (!isnan(b) && !(min ? a <= b : a >= b)) *p = other;
            break;
        }
        default: __builtin_unreachable();
        }
    }
}

static bool vector_lookup(const char *name, uint64_t *addr, const struct vector_entry *table, size_t count)
{
    for (size_t i = 0; i < count; ++i) {
        if (strcmp(name, table[i].name)) continue;
        *addr = hao_trap_address(name, vector, (uint64_t)(uintptr_t)&table[i]);
        return true;
    }
    return false;
}

bool hao_swift_half_simd(const char *name, uint64_t *addr)
{
    return vector_lookup(name, addr, math_ops, sizeof math_ops / sizeof *math_ops);
}

/* Swift hashes the normalized bit pattern with the same two-byte Hasher
 * entry points as UInt16. Keep the process's seed and native Hasher state.
 * For a resilient rounding rule pass the opaque enum straight through to
 * Float.round(_:). Finite binary16 values widen exactly to Float. */
typedef void __attribute__((swiftcall)) combine_fn(void *, uint16_t);
typedef uint64_t __attribute__((swiftcall)) seeded_fn(uint64_t, uint16_t);
typedef uint64_t __attribute__((swiftcall)) hash_fn(uint16_t);
typedef void __attribute__((swiftcall)) round_fn(const void *, float * __attribute__((swift_context)));

static uint16_t hash_input(hao_thread *t)
{
    uint16_t raw = t->cpu.v[0].h[0];
    return (raw & 0x7fff) ? raw : 0;
}

static void combine_half(hao_thread *t, uint64_t fn)
{
    ((combine_fn *)(uintptr_t)fn)((void *)(uintptr_t)t->cpu.x[0], hash_input(t));
}

static void seeded_half(hao_thread *t, uint64_t fn)
{
    t->cpu.x[0] = ((seeded_fn *)(uintptr_t)fn)(t->cpu.x[0], hash_input(t));
}

static void hash_half(hao_thread *t, uint64_t fn)
{
    t->cpu.x[0] = ((hash_fn *)(uintptr_t)fn)(hash_input(t));
}

static void round_half(hao_thread *t, uint64_t fn)
{
    uint16_t *self = (uint16_t *)(uintptr_t)t->cpu.x[20];
    float f = value(*self);
    ((round_fn *)(uintptr_t)fn)((const void *)(uintptr_t)t->cpu.x[0], &f);
    *self = bits(f);
}

static const struct {
    const char *name, *native;
    hao_trap_fn trap;
} helpers[] = {
    { HALF "4hash4intoys6HasherVz_tF", "$ss6UInt16V4hash4intoys6HasherVz_tF", combine_half },
    { HALF "13_rawHashValue4seedS2i_tF", "$ss6UInt16V13_rawHashValue4seedS2i_tF", seeded_half },
    { HALF "9hashValueSivg", "$ss6UInt16V9hashValueSivg", hash_half },
    { HALF "5roundyys25FloatingPointRoundingRuleOF", "$sSf5roundyys25FloatingPointRoundingRuleOF", round_half },
    { HALF "14_roundSlowPathyys25FloatingPointRoundingRuleOF", "$sSf14_roundSlowPathyys25FloatingPointRoundingRuleOF", round_half },
};

bool hao_swift_float_core(void *core, const char *name, uint64_t *addr)
{
    if (!strstr(name, "s7Float16V") && !strstr(name, "_builtinFloatLiteral")) return false;
    for (size_t i = 0; i < sizeof entries / sizeof *entries; ++i) {
        if (strcmp(name, entries[i].name)) continue;
        *addr = hao_trap_address(name, scalar, i);
        return true;
    }
    for (size_t i = 0; i < sizeof helpers / sizeof *helpers; ++i) {
        if (strcmp(name, helpers[i].name)) continue;
        void *fn = dlsym(core, helpers[i].native);
        if (!fn) return false;
        *addr = hao_trap_address(name, helpers[i].trap, (uint64_t)(uintptr_t)fn);
        return true;
    }
    return vector_lookup(name, addr, storage, sizeof storage / sizeof *storage);
}
