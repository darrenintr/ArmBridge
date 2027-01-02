#include "hao/bridge.h"
#include "hao/runtime.h"
#include <assert.h>
#include <dlfcn.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static void lookalike(void) {}
static void copy_lookalike(void) {}
static void font_lookalike(void) {}
static void style_lookalike(void) {}
static void sizing_lookalike(void) {}
static void text_lookalike(void) {}
static void alignment_lookalike(void) {}
static void scroll_lookalike(void) {}
static void utf8_lookalike(void) {}
static void bridge_lookalike(void) {}
static void root_set_lookalike(void) {}
static void root_init_lookalike(void) {}
static void clock_lookalike(void) {}
static void metadata_lookalike(void) {}
static void unique_lookalike(void) {}
static void design_lookalike(void) {}

/* Exact metadata reads include small descriptor flags, whole pointers,
 * and spans crossing words. A failed span must leave the destination
 * untouched. A formerly unreadable page can become readable again. */
static void check_guarded_reads(void)
{
    size_t page = (size_t)getpagesize();
    unsigned char *data = mmap(NULL, page * 2, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    assert(data != MAP_FAILED && hao_probe_safe(hao_current()));
    for (size_t i = 0; i < 2 * page; i++) data[i] = (unsigned char)(i * 31 + 5);
    unsigned char dst[514];
    const unsigned lengths[] = {1, 2, 3, 4, 7, 8, 9, 16, 24, 504, 511, 512, 513};
    for (unsigned off = 0; off < 8; ++off) {
        for (unsigned i = 0; i < sizeof lengths / sizeof *lengths; ++i) {
            unsigned n = lengths[i];
            memset(dst, 0x55, sizeof dst);
            assert(hao_read_guarded((uintptr_t)(data + off), dst, n));
            assert(!memcmp(dst, data + off, n) && dst[n] == 0x55);
        }
    }
    assert(mprotect(data + page, page, PROT_NONE) == 0);
    uint64_t edge = (uintptr_t)(data + page);
    uint64_t word = UINT64_MAX;
    assert(!hao_read_guarded(edge - 1, &word, 2) && word == UINT64_MAX);
    assert(!hao_read_guarded(edge, &word, 8) && word == UINT64_MAX);
    assert(!hao_read_guarded(UINT64_MAX - 2, &word, 8));
    assert(mprotect(data + page, page, PROT_READ) == 0);
    assert(hao_read_guarded(edge, &word, 8) && !memcmp(&word, data + page, 8));
    assert(munmap(data, 2 * page) == 0);
}

/* Metadata can point at entries other than the field getters we saw
 * during profiling. Only the exact Swift result convention is eligible. */
static void check_projections(void)
{
    static uint32_t code[][3] = {
        {0xf9400289, 0xf9000109, 0xd65f03c0}, /* ldr x9,[x20]; str x9,[x8]; ret */
        {0xb9400e8a, 0xb900010a, 0xd65f03c0}, /* 32-bit field at offset 12 */
        {0x7940068b, 0x7900010b, 0xd65f03c0},
        {0x39400a8f, 0x3900010f, 0xd65f03c0},
        {0xf9400269, 0xf9000109, 0xd65f03c0}, /* source x19 */
        {0xf9400289, 0xf9000129, 0xd65f03c0}, /* destination x9 */
        {0xf9400289, 0xf9000509, 0xd65f03c0}, /* store offset */
        {0xf9400289, 0xf900010a, 0xd65f03c0}, /* different temporary */
        {0xf9400289, 0xb9000109, 0xd65f03c0}, /* truncated store */
        {0xf9400280, 0xf9000100, 0xd65f03c0}, /* clobbers result register */
        {0xf9400289, 0xf9000109, 0xd61f0120}, /* br x9 */
        {0xf9400289, 0xf9000109, 0xd65f03c0}, /* return outside code */
    };
    static hao_image image;
    image.base = image.code_lo[0] = (uintptr_t)code;
    image.vmsize = sizeof code;
    image.ncode = 1;
    image.code_hi[0] = image.base + sizeof code - 4;
    hao_image_register(&image);
    for (unsigned i = 0; i < sizeof code / sizeof *code; i++) {
        uint64_t pc = (uintptr_t)code[i];
        assert(!hao_leaf_ok(pc));
        assert(hao_leaf_projection(pc) == (i < 4));
        assert(!hao_leaf_projection(pc + 1));
    }
}

static void check_method(const char *selector, const char *encoding, unsigned gprs, unsigned code)
{
    const char *copy;
    const void *sig = hao_sig_interned(encoding, &copy);
    unsigned slots;
    bool simple, fnret, memret;
    hao_sig_msgsend_facts(sig, &simple, &slots, &fnret, &memret);
    unsigned actual = hao_sig_msgsend_gprs(sig, selector);
    if (actual != gprs || slots != code) {
        fprintf(stderr, "%s gprs=%u expected=%u code=%#x expected=%#x\n", selector, actual, gprs, slots, code);
        exit(1);
    }
}

static const hao_plan *check(const char *name, void *address, uint16_t wanted, unsigned direct)
{
    if (!address) { fprintf(stderr, "missing %s\n", name); exit(1); }
    uint64_t pc = (uintptr_t)address;
    hao_bridge_bind(name, name, pc);
    const hao_plan *p = hao_bridge_lookup(pc);
    unsigned actual = p && (p->flags & HAO_PLAN_MASKED) ? p->argmask : HAO_BR_SCAN_ALL;
    if (!p || actual != wanted || p->raw != direct || p->cls == HAO_BR_REFUSED ||
        (direct && (p->cls != (direct == HAO_RAW_SWIFT_TEXT ? HAO_BR_UNKNOWN : HAO_BR_EXACT) ||
                    p->redirect || p->swiftfn != (direct >= HAO_RAW_SWIFT_WORD && direct != HAO_RAW_UNIQUE)))) {
        fprintf(stderr,"%s mask=%#x expected=%#x direct=%d expected=%u\n",
                name,actual,wanted,p ? p->raw : -1,direct);
        exit(1);
    }
    return p;
}

static void check_word(const char *name, void *image)
{
    const hao_plan *p = check(name, dlsym(image, name + 1), 0, HAO_RAW_SWIFT_WORD);
    if (!p->register_args || p->kind || p->swiftcall || p->swift_enum) exit(1);
}

static void check_register_args(const char *name, void *image, unsigned mask)
{
    const hao_plan *p = check(name, dlsym(image, name + 1), mask, false);
    if (!p->swiftfn || !p->register_args || p->kind) { fprintf(stderr, "unexpected Swift register ABI %s\n", name); exit(1); }
}

/* A framework loaded after the initial scan can add a known name to an
 * already loaded function. Resolve the re-export, then hit it again. */
static void check_reexport(const char *leaf_path, const char *alias_path)
{
    void *leaf = dlopen(leaf_path, RTLD_LAZY | RTLD_LOCAL);
    void *fn = leaf ? dlsym(leaf, "testLabelLeaf") : NULL;
    uint64_t trap = 0, again = 0;
    if (!fn || hao_bridge_trap_at((uintptr_t)fn, &trap) != 0) {
        fprintf(stderr, "unexpected binding before loading re-export\n");
        exit(1);
    }
    void *alias = dlopen(alias_path, RTLD_LAZY | RTLD_LOCAL);
    if (!alias || dlsym(alias, "NSGetSizeAndAlignment") != fn ||
        hao_bridge_trap_at((uintptr_t)fn, &trap) != 1 || !trap ||
        hao_bridge_trap_at((uintptr_t)fn, &again) != 1 || again != trap) {
        fprintf(stderr, "late re-export missing or unstable\n");
        exit(1);
    }
    puts("PASS: late renamed re-export discovered and retained");
}

int main(int argc, char **argv)
{
    void *swift = dlopen("/usr/lib/swift/libswiftCore.dylib", RTLD_NOW | RTLD_GLOBAL);
    if (!swift) return 1;
    check("_objc_release", lookalike, HAO_BR_SCAN_ALL, false);
#define CHECK(name,mask,direct) check("_" #name, dlsym(RTLD_DEFAULT, #name), (mask), (direct))
    check("_memcpy", copy_lookalike, HAO_BR_SCAN_ALL, false);
    check("_clock_gettime_nsec_np", clock_lookalike, HAO_BR_SCAN_ALL, false);
    CHECK(clock_gettime_nsec_np,0,true);
    CHECK(clock_gettime,0,true);
    CHECK(mach_absolute_time,0,true);
    CHECK(mach_continuous_time,0,true);
    CHECK(mach_approximate_time,0,true);
    CHECK(mach_timebase_info,0,true);
    CHECK(memcpy,0,true);
    CHECK(memmove,0,true);
    CHECK(objc_autoreleasePoolPush,0,true);
    CHECK(objc_autoreleasePoolPop,0,true);
    CHECK(_objc_autoreleasePoolPush,0,true);
    CHECK(_objc_autoreleasePoolPop,0,true);
    CHECK(objc_retain,1,true);
    CHECK(objc_release,1,true);
    CHECK(objc_retainAutoreleasedReturnValue,1,true);
    CHECK(objc_retainBlock,1,true);
    CHECK(objc_opt_self,1,true);
    CHECK(objc_opt_class,1,true);
    CHECK(objc_opt_isKindOfClass,1,true);
    CHECK(objc_opt_respondsToSelector,1,true);
    CHECK(objc_storeStrong,2,true);
    CHECK(swift_unknownObjectRelease,1,true);
    CHECK(swift_getObjectType,1,true);
    CHECK(swift_dynamicCastObjCClass,1,true);
    CHECK(swift_getObjCClassMetadata,0,true);
    CHECK(swift_getWitnessTable,0,true);
    check("_swift_getOpaqueTypeConformance2", metadata_lookalike, HAO_BR_SCAN_ALL, false);
    CHECK(swift_getOpaqueTypeConformance2,0,true);
    CHECK(swift_getTypeByMangledNameInContext2,0,true);
    CHECK(swift_getTypeByMangledNameInContextInMetadataState2,0,true);
    CHECK(swift_getGenericMetadata,0,false);
    CHECK(_swift_pod_destroy,0,false);
    CHECK(os_unfair_lock_lock,0,true);
    CHECK(os_unfair_lock_unlock,0,true);
    /* Swift -Osize lowering places extra-inhabitant callbacks last. */
    CHECK(swift_getEnumTagSinglePayloadGeneric,1u << 3,false);
    CHECK(swift_storeEnumTagSinglePayloadGeneric,1u << 4,false);
    CHECK(swift_retain,0,HAO_RAW_UNARY);
    CHECK(swift_release,0,HAO_RAW_UNARY);
    CHECK(swift_bridgeObjectRetain,0,HAO_RAW_UNARY);
    CHECK(swift_bridgeObjectRelease,0,HAO_RAW_UNARY);
    check("_swift_isUniquelyReferenced_native", unique_lookalike, HAO_BR_SCAN_ALL, false);
    if (CHECK(swift_isUniquelyReferenced_native,0,HAO_RAW_UNIQUE)->kind != 'B' ||
        CHECK(swift_isUniquelyReferenced_nonNull_native,0,HAO_RAW_UNIQUE)->kind != 'B') return 22;
    CHECK(swift_release_n,0,true);
    CHECK(swift_conformsToProtocol2,0,false);
    CHECK(swift_unknownObjectWeakLoadStrong,0,false);
    CHECK(swift_unknownObjectWeakDestroy,0,false);
    CHECK(swift_unknownObjectWeakCopyInit,0,false);
    const char *hash = "_$sSS4hash4intoys6HasherVz_tF";
    check(hash, dlsym(swift, hash + 1), 0, false);
    const char *append = "_$sSS6appendyySSF";
    check_register_args(append, swift, 0);
    check_register_args("_$ss11_StringGutsV4growyySiF", swift, 0);
    check_register_args("_$ss11_StringGutsV16_foreignCopyUTF84intoSiSgSrys5UInt8VG_tF", swift, 0);
    check_register_args("_$ss27_stringCompareWithSmolCheck__9expectingSbs11_StringGutsV_ADs01_G16ComparisonResultOtF", swift, 0);
    check_register_args("_$sSs8UTF8ViewV8distance4from2toSiSS5IndexV_AGtF", swift, 0);
    check("_$sSd11descriptionSSvg", dlsym(swift, "$sSd11descriptionSSvg"), 0, HAO_RAW_SWIFT_VIEW);
    check_register_args("_$ss23CustomStringConvertibleP11descriptionSSvgTj", swift, 0);
    const char *index = "_$sSS8UTF8ViewV13_foreignIndex5afterSS0D0VAF_tF";
    if (check(index, utf8_lookalike, HAO_BR_SCAN_ALL, false)->kind != HAO_KIND_SITEPACK) return 15;
    check_word(index, swift);
    check_word("_$sSS8UTF8ViewV17_foreignSubscript8positions5UInt8VSS5IndexV_tF", swift);
    check_word("_$sSS8UTF8ViewV13_foreignIndex_8offsetBySS0D0VAF_SitF", swift);
    check_word("_$sSS8UTF8ViewV13_foreignCountSiyF", swift);
    check_word("_$sSS9UTF16ViewV13_foreignCountSiyF", swift);
    check_word("_$sSS9UTF16ViewV5countSivg", swift);
    check_word("_$sSS9UTF16ViewV5index_8offsetBySS5IndexVAF_SitF", swift);
    check_word("_$sSS9UTF16ViewV16_nativeGetOffset3forSiSS5IndexV_tF", swift);
    check_word("_$sSS5index5afterSS5IndexVAD_tF", swift);
    check_word("_$sSS5index_8offsetBySS5IndexVAD_SitF", swift);
    check_register_args("_$sSS8IteratorV4nextSJSgyF", swift, 0);
    check("_$sSSySJSS5IndexVcig", dlsym(swift, "$sSSySJSS5IndexVcig"), 0, HAO_RAW_SWIFT_VIEW);
    check_word("_$sSS5countSivg", swift);
    check(hash, dlsym(swift, "$ss6HasherV9_finalizeSiyF"), HAO_BR_SCAN_ALL, false);
    const char *object = "_$ss018_bridgeAnyObjectToB0yypyXlSgF";
    check(object, dlsym(swift, object + 1), 1, false);
    void *observation = dlopen("/usr/lib/swift/libswiftObservation.dylib", RTLD_NOW | RTLD_GLOBAL);
    if (!observation) return 1;
    const char *read = "_$s11Observation0A9RegistrarV6access_7keyPathyx_s03KeyE0Cyxq_GtAA10ObservableRzr0_lF";
    check(read, dlsym(observation, read + 1), 3, false);
    const char *combine = "_$ss6HasherV8_combineyySuF";
    check(combine, dlsym(swift, combine + 1), 0, false);
    void *foundation = dlopen("/System/Library/Frameworks/Foundation.framework/Foundation", RTLD_NOW | RTLD_GLOBAL);
    if (!foundation) return 1;
    const char *string = "_$sSS10FoundationE36_unconditionallyBridgeFromObjectiveCySSSo8NSStringCSgFZ";
    check(string, dlsym(foundation, string + 1), 1, HAO_RAW_SWIFT_VIEW);
    const char *toObject = "_$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF";
    check(toObject, bridge_lookalike, HAO_BR_SCAN_ALL, false);
    check_word(toObject, foundation);

    /* A stale proof, another specialization, or a later bind must fall
     * back without dereferencing a stale address. */
    if (!dlopen("@rpath/libhao_identity.dylib", RTLD_NOW | RTLD_GLOBAL)) return 1;
    hao_install_fault_handler();
    check_guarded_reads();
    check_method("layoutSubtreeIfNeeded", "v16@0:8", 2, 0);
    check_method("fittingSize", "{CGSize=dd}16@0:8", 2, 0);
    check_method("staleSize", "{CGSize=dd}24@0:8d16", 8, 0);
    check_method("missing:", "v16@0:8", 8, 0);
    check_method("scrollToPoint:", "v32@0:8{CGPoint=dd}16", 2, 0);
    check_method("insertText:replacementRange:", "v40@0:8@16{_NSRange=QQ}24", 5, 0);
    check_method("withPoint:finish:", "v@:{CGPoint=dd}@?", 3, 1u << 2);
    check_method("withRect:finish:", "v@:{Box=qqq}^?", 4, 1u << 3);
    check_method("apply:to:", "v@:{Pair=q@?}@", 5, 1u << 3);
    check_method("a:b:c:d:e:f:run:", "v@:@@@@@@@?", 8, 1u << 8);
    check_method("missing:", "v@:", 8, 0);
    check_method("unknown", NULL, 8, 0);
    check_method("function", "v^v:", 8, 0);
    check_method("variadic:", "v@:@.", 8, 0);
    static hao_thread t;
    static uint64_t table[8] = {0, 0x12340, 0x54320, 0, 0, 0, 0x82340, 0x92340};
    static uint64_t meta[3] = {(uintptr_t)table, 0x200, 0x4000};
    t.cpu.x[1] = (uintptr_t)(meta + 1);
    hao_plan w = {.flags=HAO_PLAN_DLADDR | HAO_PLAN_PROBE, .cls=HAO_BR_UNKNOWN,
                  .witness_slot=1, .native=table[1], .witness_descriptor=meta[2]};
    if (hao_call_argmask(&w, &t)) return 2;
    w.witness_slot = 2;
    w.native = table[2];
    if (hao_call_argmask(&w, &t) != HAO_BR_SCAN_ALL) return 3;
    t.cpu.x[2] = t.cpu.x[1];
    if (hao_call_argmask(&w, &t)) return 4;
    table[2]++;
    if (hao_call_argmask(&w, &t) != HAO_BR_SCAN_ALL) return 5;
    table[2]--;
    meta[2]++;
    if (hao_call_argmask(&w, &t) != HAO_BR_SCAN_ALL) return 6;
    meta[2]--;
    w.swiftfn = 1;
    if (hao_call_argmask(&w, &t) != HAO_BR_SCAN_ALL) return 7;
    w.swiftfn = 0;
    w.cls = HAO_BR_TYPED;
    if (hao_call_argmask(&w, &t) != HAO_BR_SCAN_ALL) return 8;
    w.cls = HAO_BR_UNKNOWN;
    /* Single-payload enum tag reader and writer have different metadata
     * registers. Recheck the current table, case count and tag each time. */
    for (unsigned slot = 6; slot <= 7; ++slot) {
        unsigned reg = slot == 6 ? 2 : 3;
        w.witness_slot = slot;
        w.native = table[slot];
        t.cpu.x[1] = t.cpu.x[2] = t.cpu.x[3] = 1;
        t.cpu.x[reg] = (uintptr_t)(meta + 1);
        bool witness;
        assert(hao_call_arguments(&w, &t, &witness) == 0 && witness);
        hao_plan masked = w;
        masked.flags |= HAO_PLAN_MASKED;
        assert(hao_call_arguments(&masked, &t, &witness) == 0 && !witness);
        assert(hao_call_arguments(&w, &t, &witness) == 0 && witness);
        table[slot]++;
        assert(hao_call_arguments(&w, &t, &witness) == HAO_BR_SCAN_ALL && !witness);
        table[slot]--;
        t.cpu.x[reg - 1] = 0;
        assert(hao_call_argmask(&w, &t) == HAO_BR_SCAN_ALL);
        t.cpu.x[reg - 1] = UINT64_MAX;
        assert(hao_call_argmask(&w, &t) == HAO_BR_SCAN_ALL);
        t.cpu.x[reg - 1] = 1;
        if (slot == 7) {
            t.cpu.x[1] = 2;
            assert(hao_call_argmask(&w, &t) == HAO_BR_SCAN_ALL);
            t.cpu.x[1] = 0;
            assert(hao_call_argmask(&w, &t) == 0);
        }
        t.cpu.x[reg] = 0;
        assert(hao_call_argmask(&w, &t) == HAO_BR_SCAN_ALL);
    }
    w.witness_slot = 2;
    w.native = table[2];
    t.cpu.x[2] = (uintptr_t)(meta + 1);
    t.sig_nest = 1;
    if (hao_call_argmask(&w, &t) != HAO_BR_SCAN_ALL) return 14;
    t.sig_nest = 0;
    w.flags |= HAO_PLAN_SWIFTASYNC;
    if (hao_call_argmask(&w, &t) != HAO_BR_SCAN_ALL) return 9;
    w.flags |= HAO_PLAN_MASKED;
    w.argmask = 9;
    if (hao_call_argmask(&w, &t) != 9) return 10;
    /* Exercise the real first-call recognizer as well. Symbol visibility
     * varies by OS build. Count eligible private entries separately. */
    if (!dlopen("/System/Library/Frameworks/SwiftUI.framework/SwiftUI", RTLD_NOW | RTLD_GLOBAL)) return 11;
    hao_bridge_init();
    if (argc == 3) check_reexport(argv[1], argv[2]);
    check_word("_$s7SwiftUI19HorizontalAlignmentV6centerACvgZ", RTLD_DEFAULT);
    check_word("_$s7SwiftUI17VerticalAlignmentV6centerACvgZ", RTLD_DEFAULT);
    check_word("_$s7SwiftUI17VerticalAlignmentV6bottomACvgZ", RTLD_DEFAULT);
    check_word("_$s7SwiftUI19HorizontalAlignmentV7leadingACvgZ", RTLD_DEFAULT);
    if (check("_$s7SwiftUI4FontV4bodyACvgZ", style_lookalike, 0, false)->register_args ||
        check("_$s7SwiftUI22NSHostingSizingOptionsV7minSizeACvgZ", sizing_lookalike, 0, false)->register_args) return 21;
    const char *getters[] = {
        "_$s7SwiftUI5ColorV6orangeACvgZ", "_$s7SwiftUI5ColorV4pinkACvgZ",
        "_$s7SwiftUI5ColorV6purpleACvgZ", "_$s7SwiftUI5ColorV4grayACvgZ",
        "_$s7SwiftUI5ColorV6yellowACvgZ", "_$s7SwiftUI5ColorV6indigoACvgZ",
        "_$s7SwiftUI5ColorV4mintACvgZ", "_$s7SwiftUI5ColorV4tealACvgZ",
        "_$s7SwiftUI5ColorV4cyanACvgZ", "_$s7SwiftUI5ColorV5brownACvgZ",
        "_$s7SwiftUI5ColorV06accentC0ACvgZ", "_$s7SwiftUI4FontV4bodyACvgZ",
        "_$s7SwiftUI4FontV7calloutACvgZ", "_$s7SwiftUI4FontV7captionACvgZ",
        "_$s7SwiftUI4FontV8caption2ACvgZ", "_$s7SwiftUI4FontV8footnoteACvgZ",
        "_$s7SwiftUI4FontV8headlineACvgZ", "_$s7SwiftUI4FontV11subheadlineACvgZ",
        "_$s7SwiftUI4FontV5titleACvgZ", "_$s7SwiftUI4FontV6title2ACvgZ",
        "_$s7SwiftUI4FontV6title3ACvgZ", "_$s7SwiftUI4FontV10largeTitleACvgZ",
        "_$s7SwiftUI5ColorV4blueACvgZ", "_$s7SwiftUI5ColorV3redACvgZ", "_$s7SwiftUI5ColorV5greenACvgZ",
        "_$s7SwiftUI5ColorV7primaryACvgZ", "_$s7SwiftUI5ColorV9secondaryACvgZ", "_$s7SwiftUI5ColorV5clearACvgZ",
        "_$s7SwiftUI5ColorV5blackACvgZ", "_$s7SwiftUI5ColorV5whiteACvgZ",
        "_$s7SwiftUI4EdgeO3SetV8verticalAEvgZ", "_$s7SwiftUI4EdgeO3SetV7leadingAEvgZ",
        "_$s7SwiftUI4EdgeO3SetV8trailingAEvgZ", "_$s7SwiftUI4EdgeO3SetV3topAEvgZ",
        "_$s7SwiftUI4EdgeO3SetV6bottomAEvgZ", "_$s7SwiftUI4EdgeO3SetV3allAEvgZ"
    };
    for (unsigned i = 0; i < sizeof getters / sizeof *getters; ++i) check_word(getters[i], RTLD_DEFAULT);
    check_word("_$s7SwiftUI4EdgeO3SetV10horizontalAEvgZ", RTLD_DEFAULT);
    check_word("_$s7SwiftUI4AxisO3SetV8verticalAEvgZ", RTLD_DEFAULT);
    check("_$s7SwiftUI4FontV6DesignOMa", design_lookalike, 0, false);
    check_word("_$s7SwiftUI19HorizontalAlignmentV8trailingACvgZ", RTLD_DEFAULT);
    check_word("_$s7SwiftUI17VerticalAlignmentV17firstTextBaselineACvgZ", RTLD_DEFAULT);
    check_word("_$s7SwiftUI17VerticalAlignmentV16lastTextBaselineACvgZ", RTLD_DEFAULT);
    check_word("_$s7SwiftUI4AxisO3SetV10horizontalAEvgZ", RTLD_DEFAULT);
    const char *views_abi[] = {
        "_$s7SwiftUI22NSHostingSizingOptionsV7minSizeACvgZ", "_$s7SwiftUI22NSHostingSizingOptionsV7maxSizeACvgZ",
        "_$s7SwiftUI22NSHostingSizingOptionsV20intrinsicContentSizeACvgZ", "_$s7SwiftUI22NSHostingSizingOptionsV14standardBoundsACvgZ",
        "_$s7SwiftUI4FontV6DesignOMa", "_$s7SwiftUI22NSHostingSizingOptionsVMa",
        "_$s7SwiftUI21PinnedScrollableViewsVMa", "_$s7SwiftUI14ScrollGeometryVMa",
        "_$s7SwiftUI9AlignmentV6centerACvgZ", "_$s7SwiftUI9AlignmentV7leadingACvgZ",
        "_$s7SwiftUI9AlignmentV8trailingACvgZ", "_$s7SwiftUI9AlignmentV3topACvgZ",
        "_$s7SwiftUI9AlignmentV6bottomACvgZ", "_$s7SwiftUI9AlignmentV10topLeadingACvgZ",
        "_$s7SwiftUI9AlignmentV11topTrailingACvgZ", "_$s7SwiftUI9AlignmentV13bottomLeadingACvgZ",
        "_$s7SwiftUI9AlignmentV14bottomTrailingACvgZ",
        "_$s7SwiftUI4FontV6WeightV10ultraLightAEvgZ", "_$s7SwiftUI4FontV6WeightV4thinAEvgZ",
        "_$s7SwiftUI4FontV6WeightV5lightAEvgZ", "_$s7SwiftUI4FontV6WeightV7regularAEvgZ",
        "_$s7SwiftUI4FontV6WeightV6mediumAEvgZ", "_$s7SwiftUI4FontV6WeightV8semiboldAEvgZ",
        "_$s7SwiftUI4FontV6WeightV4boldAEvgZ", "_$s7SwiftUI4FontV6WeightV5heavyAEvgZ",
        "_$s7SwiftUI4FontV6WeightV5blackAEvgZ",
        "_$s7SwiftUI4FontV6system4size6weight6designAC12CoreGraphics7CGFloatV_AC6WeightVSgAC6DesignOSgtFZ",
        "_$s7SwiftUI10EdgeInsetsV4_allAC12CoreGraphics7CGFloatV_tcfC",
        "_$s7SwiftUI12_FrameLayoutV5width6height9alignmentAC12CoreGraphics7CGFloatVSg_AjA9AlignmentVtcfC"
    };
    /* A demangled static getter still needs no callback argument scan.
     * Only the framework implementation qualifies for direct dispatch. */
    if (check(views_abi[0], alignment_lookalike, 0, false)->register_args != 0) return 19;
    for (unsigned i = 0; i < sizeof views_abi / sizeof *views_abi; ++i) {
        const hao_plan *p = check(views_abi[i], dlsym(RTLD_DEFAULT, views_abi[i] + 1), 0, HAO_RAW_SWIFT_VIEW);
        if (p->register_args != HAO_REG_SWIFT || p->kind || p->swiftcall || p->swift_enum) return 18;
    }
    const char *font = "_$s7SwiftUI4TextV4fontyAcA4FontVSgF";
    const char *text = "_$s7SwiftUI4TextVyACxcSyRzlufC";
    check(font, font_lookalike, HAO_BR_SCAN_ALL, false);
    check(font, dlsym(RTLD_DEFAULT, font + 1), 0, HAO_RAW_SWIFT_VIEW);
    check(text, text_lookalike, HAO_BR_SCAN_ALL, false);
    const hao_plan *label = check(text, dlsym(RTLD_DEFAULT, text + 1), 1, HAO_RAW_SWIFT_TEXT);
    if (label->register_args != HAO_REG_SWIFT || label->cls != HAO_BR_UNKNOWN ||
        label->flags != (HAO_PLAN_GENRESULT | HAO_PLAN_MASKED)) return 20;
    const char *rootSet = "_$s7SwiftUI13NSHostingViewC04rootD0xvsTj";
    const char *rootInit = "_$s7SwiftUI13NSHostingViewC04rootD0ACyxGx_tcfc";
    check(rootSet, root_set_lookalike, HAO_BR_SCAN_ALL, false);
    check(rootInit, root_init_lookalike, HAO_BR_SCAN_ALL, false);
    if (check(rootSet, dlsym(RTLD_DEFAULT, rootSet + 1), 1, false)->register_args != HAO_REG_HOST_UPDATE ||
        check(rootInit, dlsym(RTLD_DEFAULT, rootInit + 1), 1, false)->register_args != HAO_REG_SWIFT) return 17;
    const char *offset = "_$s7SwiftUI14ScrollGeometryV13contentOffsetSo7CGPointVvg";
    check(offset, scroll_lookalike, HAO_BR_SCAN_ALL, false);
    check(offset, dlsym(RTLD_DEFAULT, offset + 1), 0, false);
    const char *views[] = {
        "_$s7SwiftUI4ViewPAAE05_makeC04view6inputsAA01_C7OutputsVAA11_GraphValueVyxG_AA01_C6InputsVtFZ",
        "_$s7SwiftUI4ViewPAAE05_makeC4List4view6inputsAA01_cE7OutputsVAA11_GraphValueVyxG_AA01_cE6InputsVtFZ",
        "_$s7SwiftUI4ViewPAAE14_viewListCount6inputsSiSgAA01_ceF6InputsV_tFZ",
    };
    for (unsigned i = 0; i < sizeof views / sizeof *views; ++i)
        if (!check(views[i], dlsym(RTLD_DEFAULT, views[i] + 1), i == 2 ? 1 : 3, false)->register_args) return 16;
    const char *limitGet = "_$s7SwiftUI17EnvironmentValuesV9lineLimitSiSgvg";
    const char *limitSet = "_$s7SwiftUI17EnvironmentValuesV9lineLimitSiSgvs";
    check(limitGet, dlsym(RTLD_DEFAULT, limitGet + 1), 0, false);
    check(limitSet, dlsym(RTLD_DEFAULT, limitSet + 1), 0, false);
    const char *types[] = {"$s7SwiftUI4TextVN", "$s7SwiftUI8MaterialVN", "$s10Foundation3URLVN",
                           "$s7SwiftUI4FontV6DesignON"};
    unsigned recognized = 0;
    for (unsigned i = 0; i < sizeof types / sizeof *types; ++i) {
        const uint64_t *m = dlsym(RTLD_DEFAULT, types[i]);
        if (!m) continue;
        const uint64_t *vwt = (const uint64_t *)(uintptr_t)m[-1];
        const unsigned slots[] = {1, 2, 6, 7};
        for (unsigned j = 0; j < sizeof slots / sizeof *slots; ++j) {
            unsigned slot = slots[j], reg = slot == 7 ? 3 : slot == 1 ? 1 : 2;
            t.cpu.x[1] = t.cpu.x[2] = t.cpu.x[3] = slot >= 6 ? 1 : 0;
            t.cpu.x[reg] = (uintptr_t)m;
            const hao_plan *p = hao_bridge_plan_for_call(&t, vwt[slot]);
            if (!p || !p->witness_descriptor || p->witness_descriptor != m[1] ||
                p->witness_slot != slot) continue;
            if (hao_call_argmask(p, &t) != 0) return 12;
            t.cpu.x[reg] = 0;
            if (hao_call_argmask(p, &t) != HAO_BR_SCAN_ALL) return 13;
            ++recognized;
        }
    }
    printf("SwiftUI/Foundation private witnesses verified on this OS: %u\n", recognized);
    check_projections();
    /* A later Swift alias of a C import must drop the cached C guard.
     * Only inspect the replacement. Never call the synthetic alias. */
    uint64_t clock_pc = (uintptr_t)dlsym(RTLD_DEFAULT, "clock_gettime_nsec_np");
    const hao_plan *original = hao_bridge_lookup(clock_pc);
    if (!original || !original->raw || original->swiftfn) return 21;
    hao_bridge_bind("_$s4Test5clockSiyF", "_$s4Test5clockSiyF", clock_pc);
    const hao_plan *alias = hao_bridge_lookup(clock_pc);
    if (!alias || alias == original || !alias->swiftfn || alias->raw || !original->raw) return 22;
    puts("PASS: native callback masks, Swift projections, block-capable ARC, unknown calls and same-name fallback");
}
