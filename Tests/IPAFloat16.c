// Import the Swift symbols from the device dylib directly. Swift normally
// inlines most of these operations, hiding missing imports in a Swift fixture.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef _Float16 Half;
#define CORE(ret, name, args, symbol) extern ret __attribute__((swiftcall)) name args __asm__("_$s" symbol)
#define HALF(ret, name, args, suffix) CORE(ret, name, args, "s7Float16V" suffix)
#define SELF Half * __attribute__((swift_context))
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "Float16 failed at %d: %s\n", __LINE__, #expr); exit(23); } } while (0)

CORE(float, floatLiteral, (double), "Sf20_builtinFloatLiteralSfBf64__tcfC");
CORE(double, doubleLiteral, (double), "Sd20_builtinFloatLiteralSdBf64__tcfC");
HALF(Half, fromBits, (uint16_t), "10bitPatternABs6UInt16V_tcfC");
HALF(uint16_t, raw, (Half), "10bitPatterns6UInt16Vvg");
HALF(Half, parts, (uint8_t,uint64_t,uint16_t), "4sign18exponentBitPattern011significanddE0ABs17FloatingPointSignO_Sus6UInt16VtcfC");
HALF(Half, fromDouble, (double), "yABSdcfC");
HALF(Half, fromInteger, (int64_t), "yABSicfC");
HALF(uint32_t, exact, (float), "7exactlyABSgSf_tcfC");
HALF(Half, up, (Half), "6nextUpABvg");
HALF(Half, ulp, (Half), "3ulpABvg");
HALF(Half, binade, (Half), "6binadeABvg");
HALF(int64_t, width, (Half), "16significandWidthSivg");
HALF(int64_t, exponentOf, (Half), "8exponentSivg");
HALF(Half, significandOf, (Half), "11significandABvg");
HALF(_Bool, signaling, (Half), "14isSignalingNaNSbvg");
HALF(_Bool, equal, (Half,Half), "7isEqual2toSbAB_tF");
HALF(_Bool, less, (Half,Half), "6isLess4thanSbAB_tF");
HALF(Half, subtract, (Half,Half), "1soiyA2B_ABtFZ");
HALF(Half, divide, (Half,Half), "1doiyA2B_ABtFZ");
HALF(void, plusEqual, (Half *,Half), "2peoiyyABz_ABtFZ");
HALF(void, product, (Half,Half,SELF), "10addProductyyAB_ABtF");
HALF(void, negate, (SELF), "6negateyyF");
HALF(void, root, (SELF), "14formSquareRootyyF");
CORE(float, asFloat, (Half), "SfySfs7Float16VcfC");
CORE(int64_t, asInt, (Half), "SiySis7Float16VcfC");
CORE(uint16_t, exactByte, (Half), "s5UInt8V7exactlyABSgs7Float16V_tcfC");
typedef struct { uint64_t payload; uint8_t nilTag; } OptionalWord;
CORE(OptionalWord, exactWord, (Half), "Su7exactlySuSgs7Float16V_tcfC");

typedef struct { Half x, y; } Pair;
typedef Half Four __attribute__((ext_vector_type(4)));
typedef Half Eight __attribute__((ext_vector_type(8)));
typedef struct { Eight part[4]; } Block;
typedef struct { Eight part[8]; } Large;
CORE(Pair, abs2, (Pair), "4simd3absys5SIMD2Vys7Float16VGAGF");
CORE(Four, min4, (Four,Four), "4simd3minys5SIMD4Vys7Float16VGAG_AGtF");
CORE(Four, ceil4, (Four), "4simd4ceilys5SIMD4Vys7Float16VGAGF");
CORE(Eight, root8, (Eight), "4simd4sqrtys5SIMD8Vys7Float16VGAGF");
CORE(Block, max32, (Block,Block), "4simd3maxys6SIMD32Vys7Float16VGAG_AGtF");
CORE(Block, min32s, (Block,Half), "4simd3minys6SIMD32Vys7Float16VGAG_AFtF");
HALF(Half, get32, (int64_t,Block), "13SIMD32StorageVyABSicig");
HALF(Large, zero64, (void), "13SIMD64StorageVADycfC");
HALF(Half, get64, (int64_t,Large), "13SIMD64StorageVyABSicig");
HALF(void, put64, (Half,int64_t,Large * __attribute__((swift_context))), "13SIMD64StorageVyABSicis");

// Force device-side calls to both halves of the yield-once accessor ABI.
// The caller owns a separate four-word frame for every outstanding yield.
typedef void __attribute__((swiftcall)) Resume(void *, _Bool);
typedef struct { Resume *resume; Half *address; } Yield;
typedef Yield __attribute__((swiftcall)) ModifyStorage(void *, SELF);
typedef Yield __attribute__((swiftcall)) ModifyLane(void *, int64_t, SELF);
HALF(Yield, modifyScalar, (void *, SELF), "6_valueBf16_vM");
#define ACCESSORS(n, prefix) \
    HALF(Yield, modify##n, (void *, SELF), prefix "StorageV6_valueBf16_Bv" #n "_vM"); \
    HALF(Yield, element##n, (void *, int64_t, SELF), prefix "StorageVyABSiciM")
ACCESSORS(2, "12SIMD2");
ACCESSORS(4, "12SIMD4");
ACCESSORS(8, "12SIMD8");
ACCESSORS(16, "13SIMD16");
ACCESSORS(32, "13SIMD32");
ACCESSORS(64, "13SIMD64");

static void modifyStorage(unsigned lanes, ModifyStorage *storage, ModifyLane *lane) {
    _Alignas(16) Half values[64] = {0};
    uint64_t a[4], b[4];
    Yield all = storage(a, values);
    CHECK(all.address == values);
    all.address[lanes - 1] = -2;
    all.resume(a, 0);
    CHECK(values[lanes - 1] == -2);
    if (!lane) return;
    _Alignas(16) Half other[64] = {9};
    Yield end = lane(a, lanes - 1, values);
    Yield start = lane(b, 0, other);
    CHECK(*end.address == -2 && *start.address == 9);
    *end.address = 4;
    *start.address = 12;
    start.resume(b, 1);
    end.resume(a, 0);
    CHECK(values[lanes - 1] == 4 && other[0] == 12);
    for (unsigned i=1; i<64; ++i) CHECK(other[i] == 0);
    for (unsigned i=0; i<64; ++i) CHECK(i == lanes - 1 || values[i] == 0);
}

static void vectors(void) {
    modifyStorage(1, modifyScalar, NULL);
    modifyStorage(2, modify2, element2);
    modifyStorage(4, modify4, element4);
    modifyStorage(8, modify8, element8);
    modifyStorage(16, modify16, element16);
    modifyStorage(32, modify32, element32);
    modifyStorage(64, modify64, element64);
    Half p = fromDouble(1.5), neg = fromDouble(-2.5), nan = fromBits(0x7e21);
    Pair pair = abs2((Pair){neg, p});
    CHECK(asFloat(pair.x) == 2.5f && asFloat(pair.y) == 1.5f);
    Four a = {p, nan, fromBits(0x8000), neg}, b = {neg, p, fromBits(0), nan};
    Four c = min4(a,b);
    CHECK(raw(c[0]) == raw(neg) && raw(c[1]) == raw(p) && raw(c[2]) == 0x8000 && raw(c[3]) == raw(neg));
    c = ceil4(a);
    CHECK(asFloat(c[0]) == 2 && asFloat(c[3]) == -2);
    Eight roots = root8((Eight){0,1,4,9,16,25,36,49});
    CHECK(asFloat(roots[2]) == 2 && asFloat(roots[7]) == 7);
    Block x, y;
    for (int i=0; i<32; ++i) {
        x.part[i/8][i%8] = fromInteger(i);
        y.part[i/8][i%8] = fromInteger(31-i);
    }
    Block z = min32s(max32(x,y),fromInteger(24));
    for (int i=0; i<32; ++i) {
        int expected = i < 16 ? 31-i : i;
        CHECK(asInt(get32(i,z)) == (expected > 24 ? 24 : expected));
    }
    Large l = zero64();
    put64(neg, 63, &l);
    CHECK(raw(get64(63,l)) == raw(neg) && raw(get64(62,l)) == 0);
}

#define SWIFT __attribute__((swiftcall))
HALF(void, roundHalf, (const void *, SELF), "5roundyys25FloatingPointRoundingRuleOF");
HALF(void, hashInto, (void *,Half), "4hash4intoys6HasherVz_tF");
HALF(int64_t, seededHash, (int64_t,Half), "13_rawHashValue4seedS2i_tF");
HALF(int64_t, hashValue, (Half), "9hashValueSivg");

Half SWIFT ipaHalfRound(const void *rule, Half h) { roundHalf(rule,&h); return h; }
void SWIFT ipaHalfCombine(void *hasher, Half h) { hashInto(hasher,h); }
int64_t SWIFT ipaHalfSeeded(int64_t seed, Half h) { return seededHash(seed,h); }
int64_t SWIFT ipaHalfHash(Half h) { return hashValue(h); }
extern int64_t SWIFT ipaHalfHelpers(uint16_t);

void ipaFloat16(void) {
    CHECK(ipaHalfHelpers(0x8000) == 0);
    CHECK(ipaHalfHelpers(0x4100) == 0);
    CHECK(ipaHalfHelpers(0xc100) == 0);
    CHECK(doubleLiteral(1.0000000000000002) == 1.0000000000000002);
    CHECK(floatLiteral(1.0000000000000002) == 1.f && floatLiteral(-1.75) == -1.75f);
    vectors();
    // Sweep every binary16 encoding, including both zeros and all NaN
    // payloads. Use integer ordering as an independent nextUp oracle.
    for (unsigned i = 0; i < 65536; ++i) {
        unsigned mag = i & 0x7fff;
        Half half = fromBits(i);
        CHECK(raw(half) == i);
        CHECK(signaling(half) == (mag > 0x7c00 && mag < 0x7e00));
        if (mag <= 0x7c00) {
            unsigned next = i == 0x7c00 ? i : !mag ? 1 : (i & 0x8000) ? i-1 : i+1;
            CHECK(raw(up(half)) == next);
            CHECK(exact(asFloat(half)) == i);
        }
    }
    CHECK(raw(parts(1,47,1025)) == 0xbc01);
    CHECK(raw(fromDouble(1.0004882812500002)) == 0x3c01); // no intermediate Float rounding
    CHECK(raw(fromInteger(65520)) == 0x7c00);
    CHECK(exact(1.5f) == 0x3e00 && (exact(1.1f) >> 16) == 1);
    Half zero = fromBits(0x8000), nan = fromBits(0x7d42), tiny = fromBits(3);
    CHECK(raw(up(zero)) == 1 && raw(up(fromBits(0xfc00))) == 0xfbff);
    CHECK(signaling(nan) && !signaling(up(nan)) && !equal(nan,nan));
    CHECK(exponentOf(tiny) == -23 && width(tiny) == 1 && raw(binade(tiny)) == 2);
    CHECK(raw(ulp(tiny)) == 1 && raw(significandOf(tiny)) == 0x3e00);
    CHECK(exponentOf(zero) == INT64_MIN && exponentOf(nan) == INT64_MAX);
    Half a = fromInteger(2), b = fromInteger(6);
    CHECK(less(b,a) && !less(a,b) && asFloat(divide(b,a)) == 3);
    CHECK(asInt(subtract(a,b)) == -4 && asInt(fromDouble(-2.9)) == -2);
    CHECK(exactByte(b) == 6 && (exactByte(fromInteger(256)) >> 8) == 1);
    CHECK(exactWord(b).payload == 6 && exactWord(nan).nilTag == 1 && exactWord(tiny).nilTag == 1);
    plusEqual(&a,b);
    CHECK(asFloat(a) == 8);
    product(fromInteger(2),fromInteger(4),&a);
    CHECK(asFloat(a) == 16);
    root(&a);
    negate(&a);
    CHECK(asFloat(a) == -4);
}
