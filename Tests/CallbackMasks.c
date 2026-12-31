#include "hao/bridge.h"
#include <dlfcn.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static void lookalike(void) {}

static void check(const char *name, void *address, uint16_t wanted, bool direct)
{
    if (!address) { fprintf(stderr, "missing %s\n", name); exit(1); }
    uint64_t pc = (uintptr_t)address;
    hao_bridge_bind(name, name, pc);
    const hao_plan *p = hao_bridge_lookup(pc);
    unsigned actual = p && (p->flags & HAO_PLAN_MASKED) ? p->argmask : HAO_BR_SCAN_ALL;
    if (!p || actual != wanted || p->raw != direct || p->cls == HAO_BR_REFUSED ||
        (direct && (p->cls != HAO_BR_EXACT || p->redirect || p->swiftfn))) {
        fprintf(stderr,"%s mask=%#x expected=%#x direct=%d expected=%d\n",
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
    CHECK(swift_getEnumTagSinglePayloadGeneric,HAO_BR_SCAN_ALL,false);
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
    puts("PASS: native callback masks, block-capable ARC, unknown calls and same-name fallback");
}
