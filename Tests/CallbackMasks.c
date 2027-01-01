#include "hao/bridge.h"
#include "hao/runtime.h"
#include <dlfcn.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static void lookalike(void) {}
static void copy_lookalike(void) {}
static void font_lookalike(void) {}
static void scroll_lookalike(void) {}
static void utf8_lookalike(void) {}
static void bridge_lookalike(void) {}
static void root_set_lookalike(void) {}
static void root_init_lookalike(void) {}
static void clock_lookalike(void) {}
static void metadata_lookalike(void) {}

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
        (direct && (p->cls != HAO_BR_EXACT || p->redirect || p->swiftfn != (direct == HAO_RAW_SWIFT_WORD)))) {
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
    check_register_args("_$sSd11descriptionSSvg", swift, 0);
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
    check_register_args("_$sSSySJSS5IndexVcig", swift, 0);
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
    check_register_args(string, foundation, 1);
    const char *toObject = "_$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF";
    check(toObject, bridge_lookalike, HAO_BR_SCAN_ALL, false);
    check_word(toObject, foundation);

    /* A stale proof, another specialization, or a later bind must fall
     * back without dereferencing a stale address. */
    if (!dlopen("@rpath/libhao_identity.dylib", RTLD_NOW | RTLD_GLOBAL)) return 1;
    hao_install_fault_handler();
    check_method("layoutSubtreeIfNeeded", "v16@0:8", 2, 0);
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
    static uint64_t table[6] = {0, 0x12340, 0x54320}, meta[3] = {(uintptr_t)table, 0x200, 0x4000};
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
    check_word("_$s7SwiftUI5ColorV4blueACvgZ", RTLD_DEFAULT);
    check_register_args("_$s7SwiftUI9AlignmentV6centerACvgZ", RTLD_DEFAULT, 0);
    check_register_args("_$s7SwiftUI4FontV6WeightV8semiboldAEvgZ", RTLD_DEFAULT, 0);
    const char *font = "_$s7SwiftUI4TextV4fontyAcA4FontVSgF";
    const char *text = "_$s7SwiftUI4TextVyACxcSyRzlufC";
    check(font, font_lookalike, HAO_BR_SCAN_ALL, false);
    check(font, dlsym(RTLD_DEFAULT, font + 1), 0, false);
    check(text, dlsym(RTLD_DEFAULT, text + 1), 1, false);
    const char *rootSet = "_$s7SwiftUI13NSHostingViewC04rootD0xvsTj";
    const char *rootInit = "_$s7SwiftUI13NSHostingViewC04rootD0ACyxGx_tcfc";
    check(rootSet, root_set_lookalike, HAO_BR_SCAN_ALL, false);
    check(rootInit, root_init_lookalike, HAO_BR_SCAN_ALL, false);
    if (!check(rootSet, dlsym(RTLD_DEFAULT, rootSet + 1), 1, false)->register_args ||
        !check(rootInit, dlsym(RTLD_DEFAULT, rootInit + 1), 1, false)->register_args) return 17;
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
    const char *types[] = {"$s7SwiftUI4TextVN", "$s7SwiftUI8MaterialVN", "$s10Foundation3URLVN"};
    unsigned recognized = 0;
    for (unsigned i = 0; i < sizeof types / sizeof *types; ++i) {
        const uint64_t *m = dlsym(RTLD_DEFAULT, types[i]);
        if (!m) continue;
        const uint64_t *vwt = (const uint64_t *)(uintptr_t)m[-1];
        for (unsigned slot = 1; slot <= 2; ++slot) {
            t.cpu.x[1] = t.cpu.x[2] = 0;
            t.cpu.x[slot] = (uintptr_t)m;
            const hao_plan *p = hao_bridge_plan_for_call(&t, vwt[slot]);
            if (!p || !p->witness_descriptor || p->witness_descriptor != m[1] ||
                p->witness_slot != slot) continue;
            if (hao_call_argmask(p, &t) != 0) return 12;
            t.cpu.x[slot] = 0;
            if (hao_call_argmask(p, &t) != HAO_BR_SCAN_ALL) return 13;
            ++recognized;
        }
    }
    printf("SwiftUI/Foundation private witnesses verified on this OS: %u\n", recognized);
    puts("PASS: native callback masks, block-capable ARC, unknown calls and same-name fallback");
}
