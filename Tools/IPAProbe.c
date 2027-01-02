// Run in a separate Catalyst process. Only the local SDK's system install
// names are candidates for dlopen. Never load code from a guest bundle.
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

extern bool _dyld_shared_cache_contains_path(const char *);

static void *system_image(const char *path) {
    char overlay[4096];
    if (snprintf(overlay, sizeof overlay, "/System/iOSSupport%s", path) >= (int)sizeof overlay)
        return NULL;
    if (!_dyld_shared_cache_contains_path(path) && !_dyld_shared_cache_contains_path(overlay))
        return NULL;
    return dlopen(path, RTLD_LAZY | RTLD_LOCAL);
}

// Keep the two-level namespace when checking runtime adapters. Register
// variants also require the native Swift base function. Run this separately
// so loading libhao cannot change the result of the system scan.
static int swift_adapters(const char *runtime, const char *path) {
    bool simd = !strcmp(path, "/usr/lib/swift/libswiftsimd.dylib");
    bool accelerate = !strcmp(path, "/usr/lib/swift/libswiftAccelerate.dylib");
    if (!simd && !accelerate && strcmp(path, "/usr/lib/swift/libswiftCore.dylib")) return 1;
    void *handle = dlopen(path, RTLD_LAZY | RTLD_GLOBAL);
    if (!handle) return 1;
    void *lib = dlopen(runtime, RTLD_NOW | RTLD_LOCAL);
    if (!lib) return 1;
    bool (*lookup)(const char *, uint64_t *) = dlsym(lib, simd ? "hao_swift_half_simd" :
        accelerate ? "hao_swift_accelerate_lookup" : "hao_regvar_interpose");
    bool (*adapter)(void *, const char *, uint64_t *) = dlsym(lib, "hao_swift_core_lookup");
    if (!lookup || !adapter) return 1;
    size_t size = 0;
    char *name = NULL;
    while (getline(&name, &size, stdin) > 0) {
        name[strcspn(name, "\n")] = 0;
        uint64_t addr = 0;
        if ((lookup(name, &addr) || (!simd && !accelerate && adapter(handle, name, &addr))) && addr) puts(name);
    }
    free(name);
    return ferror(stdin) || fflush(stdout) || ferror(stdout);
}

int main(int argc, char **argv) {
    if (argc == 3) return swift_adapters(argv[1], argv[2]);
    if (argc != 1) return 1;
    char *line = NULL;
    size_t size = 0;
    void *handle = NULL;
    while (getline(&line, &size, stdin) > 0) {
        line[strcspn(line, "\n")] = 0;
        if (*line == '>') {
            const char *path = line + 1;
            handle = NULL;
            const char *route = "missing";
            if (!strcmp(path, "/System/Library/Frameworks/ActivityKit.framework/ActivityKit")) {
                route = "host";
            } else if ((handle = system_image(path))) {
                route = "system";
            } else if (!strcmp(path, "/System/Library/Frameworks/OpenGLES.framework/OpenGLES") &&
                       (handle = system_image("/System/Library/Frameworks/OpenGL.framework/OpenGL"))) {
                route = "OpenGL";
            } else if (!strcmp(path, "/System/Library/Frameworks/MarketplaceKit.framework/MarketplaceKit")) {
                route = "host";
            }
            printf(">%s %s\n", path, route);
        } else if (*line != '_') {
            return 1;
        } else if (!handle || !dlsym(handle, line + 1)) {
            puts(line);
        }
    }
    free(line);
    return ferror(stdin) || fflush(stdout) || ferror(stdout);
}
