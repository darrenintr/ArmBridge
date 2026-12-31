/* Launch Services can choose the nested ARM bundle for the running Dock
 * tile. Give AppKit the original unbadged artwork from our native wrapper.
 * Do not link AppKit into every guest or construct an application for a CLI. */
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <dispatch/dispatch.h>
#import <libproc.h>
#import <sys/stat.h>

static void install_icon(void *context) {
    char *path = context;
    NSApplication **application = dlsym(RTLD_DEFAULT, "NSApp");
    if (application && *application && [*application activationPolicy] == NSApplicationActivationPolicyRegular) {
        Class strings = objc_lookUpClass("NSString");
        Class images = objc_lookUpClass("NSImage");
        NSString *name = [strings stringWithUTF8String:path];
        NSImage *icon = [[images alloc] initWithContentsOfFile:name];
        if (icon && icon.valid) [*application setApplicationIconImage:icon];
        [icon release];
    }
    free(path);
}

void hao_app_dock_icon(const char *guest) {
    const char *marker = strstr(guest, ".app/Contents/Resources/ArmBridgeOriginal/");
    if (!marker || !objc_lookUpClass("NSApplication")) return;
    size_t n = (size_t)(marker - guest) + 4;
    char executable[PROC_PIDPATHINFO_MAXSIZE], path[PATH_MAX];
    if (n >= sizeof path || proc_pidpath(getpid(), executable, sizeof executable) <= 0 ||
        strncmp(executable, guest, n) || strcmp(executable + n, "/Contents/Helpers/hao")) return;
    int length = snprintf(path, sizeof path, "%.*s/Contents/Resources/Icon.icns", (int)n, guest);
    struct stat st;
    if (length < 0 || length >= (int)sizeof path || lstat(path, &st) || !S_ISREG(st.st_mode) ||
        st.st_size <= 0 || st.st_size > 16*1024*1024) return;
    char *copy = strdup(path);
    if (copy) dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2),
                               dispatch_get_main_queue(), copy, install_icon);
}
