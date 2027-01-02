#ifndef HAO_UI_SYMBOLS_H
#define HAO_UI_SYMBOLS_H
#include <dlfcn.h>

/* The guest owns the framework. Avoid scanning every image at startup,
 * without loading UI libraries into CLI or helper processes. Some older
 * systems export constants through a different re-export chain. */
static inline void *hao_ui_symbol(const char *path, const char *name) {
    void *handle = dlopen(path, RTLD_NOLOAD | RTLD_LOCAL | RTLD_LAZY);
    if (handle) {
        void *symbol = dlsym(handle, name);
        dlclose(handle);
        if (symbol) return symbol;
    }
    return dlsym(RTLD_DEFAULT, name);
}

static inline void *hao_appkit_symbol(const char *name) {
    return hao_ui_symbol("/System/Library/Frameworks/AppKit.framework/AppKit", name);
}

static inline void *hao_hosting_view_descriptor(void) {
    return hao_ui_symbol("/System/Library/Frameworks/SwiftUI.framework/SwiftUI", "$s7SwiftUI13NSHostingViewCMn");
}
#endif
