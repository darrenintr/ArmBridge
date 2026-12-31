#include "hao/bridge.h"
#include "hao/runtime.h"
#include <dlfcn.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static void lookalike(void) {}

static void check(const char *name, void *address, uint16_t wanted, unsigned direct)
{
    if (!address) { fprintf(stderr, "missing %s\n", name); exit(1); }
    uint64_t pc = (uintptr_t)address;
    hao_bridge_bind(name, name, pc);
    const hao_plan *p = hao_bridge_lookup(pc);
    unsigned actual = p && (p->flags & HAO_PLAN_MASKED) ? p->argmask : HAO_BR_SCAN_ALL;
    if (!p || actual != wanted || p->raw != direct || p->cls == HAO_BR_REFUSED ||
        (direct && (p->cls != HAO_BR_EXACT || p->redirect || p->swiftfn))) {
        fprintf(stderr,"%s mask=%#x expected=%#x direct=%d expected=%u\n",
                name,actual,wanted,p ? p->raw : -1,direct);
        exit(1);
    }
}

int main(void)
{
    void *swift = dlopen("/usr/lib/swift/libswiftCore.dylib", RTLD_NOW | RTLD_GLOBAL);
    if (!swift) return 1;
    check("_objc_release", lookalike, HAO_BR_SCAN_ALL, false);
#define CHECK(name,mask,direct) check("_" #name, dlsym(RTLD_DEFAULT, #name), (mask), (direct))
    CHECK(objc_retain,1,true);
    CHECK(objc_release,1,true);
    CHECK(objc_retainAutoreleasedReturnValue,1,true);
    CHECK(objc_retainBlock,1,true);
    CHECK(objc_storeStrong,2,true);
    CHECK(swift_unknownObjectRelease,1,true);
    CHECK(swift_getGenericMetadata,0,false);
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
    check(string, dlsym(foundation, string + 1), 1, false);

    /* A stale proof, another specialization, or a later bind must fall
     * back without dereferencing a stale address. */
    if (!dlopen("@rpath/libhao_identity.dylib", RTLD_NOW | RTLD_GLOBAL)) return 1;
    hao_install_fault_handler();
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
