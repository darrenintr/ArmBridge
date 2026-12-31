#include "hao/bridge.h"
#include <dlfcn.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static void lookalike(void) {}

static void check(const char *name, void *address, uint16_t wanted)
{
    if (!address) { fprintf(stderr, "missing %s\n", name); exit(1); }
    uint64_t pc = (uintptr_t)address;
    hao_bridge_bind(name, name, pc);
    const hao_plan *p = hao_bridge_lookup(pc);
    unsigned actual = p && (p->flags & HAO_PLAN_MASKED) ? p->argmask : HAO_BR_SCAN_ALL;
    if (!p || actual != wanted || p->raw || p->cls == HAO_BR_REFUSED) {
        fprintf(stderr,"%s mask=%#x expected=%#x\n",name,actual,wanted);
        exit(1);
    }
}

int main(void)
{
    void *swift = dlopen("/usr/lib/swift/libswiftCore.dylib", RTLD_NOW | RTLD_GLOBAL);
    if (!swift) return 1;
    check("_objc_release", lookalike, HAO_BR_SCAN_ALL);
#define CHECK(name,mask) check("_" #name, dlsym(RTLD_DEFAULT, #name), (mask))
    CHECK(objc_retain,1);
    CHECK(objc_release,1);
    CHECK(objc_retainAutoreleasedReturnValue,1);
    CHECK(objc_storeStrong,2);
    CHECK(swift_unknownObjectRelease,1);
    CHECK(swift_getGenericMetadata,0);
    CHECK(os_unfair_lock_lock,0);
    CHECK(os_unfair_lock_unlock,0);
    CHECK(swift_getEnumTagSinglePayloadGeneric,HAO_BR_SCAN_ALL);
    puts("PASS: native callback masks, block-capable ARC, unknown calls and same-name fallback");
}
