#import "Inspect.h"
#import <mach-o/dyld.h>
#import <stdio.h>
#import <stdlib.h>
#import <sysexits.h>

extern char **environ;

static const char runnerName[] = "armbridge-run";
static BOOL quarantinedPath(const char *path);

static int fail(int status, const char *path, const char *message) {
    fprintf(stderr, "%s: %s: %s\n", runnerName, path, message);
    return status;
}

static const char *basenameOf(const char *path) {
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

static BOOL validName(const char *name) {
    const char *first = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_";
    const char *all = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.+-";
    size_t length = strlen(name);
    return length && length <= 128 && strchr(first, *name) && strspn(name, all) == length;
}

static BOOL ownLink(const char *path, char target[PATH_MAX]) {
    struct stat st;
    if (lstat(path, &st) || !S_ISLNK(st.st_mode) || st.st_uid != getuid()) return NO;
    ssize_t length = readlink(path, target, PATH_MAX - 1);
    if (length <= 0 || length >= PATH_MAX - 1 || target[0] != '/') return NO;
    target[length] = '\0';
    return YES;
}

static BOOL ownedDirectory(const char *path, mode_t disallowed) {
    struct stat st;
    return !lstat(path, &st) && S_ISDIR(st.st_mode) && st.st_uid == getuid() && !(st.st_mode & disallowed);
}

static BOOL installedTarget(const char *name, const char *self, char target[PATH_MAX]) {
    const char *home = getenv("HOME");
    if (!home || home[0] != '/' || !validName(name)) return NO;
    char local[PATH_MAX], bin[PATH_MAX], shim[PATH_MAX], registry[PATH_MAX], entry[PATH_MAX], runner[PATH_MAX];
    if ((size_t)snprintf(local, sizeof local, "%s/.local", home) >= sizeof local ||
        (size_t)snprintf(bin, sizeof bin, "%s/bin", local) >= sizeof bin ||
        (size_t)snprintf(shim, sizeof shim, "%s/%s", bin, name) >= sizeof shim ||
        (size_t)snprintf(registry, sizeof registry, "%s/.armbridge-cli", bin) >= sizeof registry ||
        (size_t)snprintf(entry, sizeof entry, "%s/%s", registry, name) >= sizeof entry) return NO;
    return ownedDirectory(local, 022) && ownedDirectory(bin, 022) && ownedDirectory(registry, 077) &&
        ownLink(shim, runner) && !strcmp(runner, self) && !quarantinedPath(shim) && ownLink(entry, target);
}

// Resolve the first executable entry, preserving the PATH selected by the caller.
static int lookup(const char *name, char path[PATH_MAX]) {
    if (strchr(name, '/')) return strlcpy(path, name, PATH_MAX) < PATH_MAX ? 0 : ENAMETOOLONG;
    const char *configured = getenv("PATH");
    char *entries = strdup(configured ?: "/usr/bin:/bin");
    if (!entries) return ENOMEM;
    int result = ENOENT;
    char *next = entries;
    for (char *directory; (directory = strsep(&next, ":"));) {
        if (snprintf(path, PATH_MAX, "%s/%s", *directory ? directory : ".", name) >= PATH_MAX) continue;
        struct stat st;
        if (stat(path, &st) || !S_ISREG(st.st_mode)) continue;
        if (access(path, X_OK) == 0) { result = 0; break; }
        result = EACCES;
    }
    free(entries);
    return result;
}

static BOOL quarantinedPath(const char *path) {
    char absolute[PATH_MAX];
    if (path[0] == '/') {
        if (strlcpy(absolute, path, sizeof absolute) >= sizeof absolute) return YES;
    } else {
        char cwd[PATH_MAX];
        if (!getcwd(cwd, sizeof cwd) || (size_t)snprintf(absolute, sizeof absolute, "%s/%s", cwd, path) >= sizeof absolute) return YES;
    }
    // Inspect the invocation path as well as the resolved file checked by hao.
    // Quarantine can be attached to a symlink or a containing directory.
    for (;;) {
        if (getxattr(absolute, "com.apple.quarantine", NULL, 0, 0, XATTR_NOFOLLOW) >= 0 ||
            (errno != ENOATTR && errno != ENOTSUP)) return YES;
        char *slash = strrchr(absolute, '/');
        if (!slash || slash == absolute) return NO;
        *slash = '\0';
    }
}

static int translate(const char *self, const char *file, int fd, BOOL check, int argc, char **argv) {
    int translated = 0;
    size_t size = sizeof translated;
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion != 26 ||
        (sysctlbyname("sysctl.proc_translated", &translated, &size, NULL, 0) == 0 && translated))
        return fail(EX_UNAVAILABLE, file, "ARM translation requires an Intel Mac running macOS 26");

    char engine[PATH_MAX];
    strlcpy(engine, self, sizeof engine);
    char *slash = strrchr(engine, '/');
    if (!slash) return fail(EX_UNAVAILABLE, file, "invalid engine path");
    size_t room = sizeof engine - (size_t)(slash + 1 - engine);
    if (strlcpy(slash + 1, "hao", room) >= room) return fail(EX_UNAVAILABLE, file, "invalid engine path");
    struct stat launcher, runtime;
    if (stat(self, &launcher) || lstat(engine, &runtime) || !S_ISREG(runtime.st_mode) ||
        runtime.st_uid != launcher.st_uid || (runtime.st_mode & (S_ISUID | S_ISGID | 022)) || access(engine, X_OK)) {
        return fail(EX_UNAVAILABLE, engine, "missing or unsafe ArmBridge engine");
    }

    // Keep the actual file selected by the preflight open across exec.
    int inherited = fcntl(fd, F_DUPFD, 3);
    if (inherited < 0) return fail(126, file, strerror(errno));
    char fdEntry[64], fileEntry[PATH_MAX + 32], argv0Entry[PATH_MAX + 32];
    snprintf(fdEntry, sizeof fdEntry, "HAO_ARM_CLI_FD=%d", inherited);
    snprintf(fileEntry, sizeof fileEntry, "HAO_ROUTED_PATH=%s", file);
    snprintf(argv0Entry, sizeof argv0Entry, "HAO_ROUTED_ARGV0=%s", argv[0]);

    size_t envCount = 0;
    while (environ[envCount]) envCount++;
    char **env = calloc(envCount + 4, sizeof *env);
    char **arguments = calloc((size_t)argc + 5, sizeof *arguments);
    if (!env || !arguments) return fail(EX_OSERR, file, "out of memory");

    size_t index = 0;
    for (char **entry = environ; *entry; entry++) {
        if (strncmp(*entry, "HAO_", 4) && strncmp(*entry, "DYLD_", 5) &&
            strncmp(*entry, "OBJC_DISABLE_TAG_OBFUSCATION=", sizeof "OBJC_DISABLE_TAG_OBFUSCATION=" - 1)) env[index++] = *entry;
    }
    env[index++] = fdEntry;
    env[index++] = fileEntry;
    env[index] = argv0Entry;

    index = 0;
    arguments[index++] = engine;
    arguments[index++] = "--arm-cli";
    if (check) arguments[index++] = "--check-only";
    arguments[index++] = "--";
    arguments[index++] = (char *)file;
    memcpy(arguments + index, argv + 1, (size_t)(argc - 1) * sizeof *arguments);
    execve(engine, arguments, env);
    return fail(126, engine, strerror(errno));
}

static int run(const char *self, const char *input, BOOL onlyArm, BOOL check, int argc, char **argv) {
    char chosen[PATH_MAX], file[PATH_MAX];
    int error = lookup(input, chosen);
    if (error) return fail(error == ENOENT ? 127 : 126, input, strerror(error));
    if (!realpath(chosen, file)) return fail(errno == ENOENT ? 127 : 126, chosen, strerror(errno));
    if (!strcmp(file, self)) {
        const char *name = basenameOf(chosen);
        if (!strcmp(name, runnerName) || !installedTarget(name, self, chosen) || !realpath(chosen, file) || !strcmp(file, self))
            return fail(126, input, "cannot dispatch to the launcher itself");
        onlyArm = YES;
    }

    int fd = open(file, fileFlags);
    if (fd < 0) return fail(126, file, strerror(errno));
    struct stat initial, current;
    if (fstat(fd, &initial) || !S_ISREG(initial.st_mode) || (initial.st_mode & (S_ISUID | S_ISGID)) ||
        access(file, X_OK) || stat(file, &current) || !sameFile(initial, current)) {
        close(fd);
        return fail(126, file, "requires a regular executable without set-user-ID or set-group-ID bits");
    }

    InfoPair info = {0};
    BOOL mach = initial.st_size >= 0 && readMach(fd, (uint64_t)initial.st_size, &info);
    char prefix[2];
    BOOL script = readAt(fd, 0, prefix, sizeof prefix) && !memcmp(prefix, "#!", sizeof prefix);
    if (!onlyArm && (script || (mach && info.intel.found && macPlatform(info.intel.platform)))) {
        close(fd);
        execv(chosen, argv);
        return fail(126, input, strerror(errno));
    }
    if (!mach || !info.arm.found || info.intel.found || info.arm.platform != PLATFORM_MACOS || info.arm.encrypted) {
        close(fd);
        return fail(126, file, "requires an ARM64-only macOS Mach-O executable");
    }
    if (info.arm.minimumOS > systemVersion()) {
        close(fd);
        return fail(126, file, "requires a newer macOS version");
    }
    if (strcasestr(file, ".app/Contents/") || !strncasecmp(file, "/System/", sizeof "/System/" - 1)) {
        close(fd);
        return fail(126, file, "requires a standalone command-line executable");
    }
    if (quarantinedPath(chosen)) {
        close(fd);
        return fail(126, input, "the executable or a containing path is quarantined or cannot be assessed");
    }
    return translate(self, file, fd, check, argc, argv);
}

static void usage(FILE *stream) {
    fputs("Usage: armbridge-run [--] PROGRAM [ARG ...]\n"
          "       armbridge-run --check-arm PROGRAM\n", stream);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (getuid() == 0 || geteuid() != getuid() || getegid() != getgid() || issetugid())
            return fail(EX_NOPERM, runnerName, "run as an ordinary user");

        char invoked[PATH_MAX], self[PATH_MAX], installed[PATH_MAX];
        uint32_t size = sizeof invoked;
        if (_NSGetExecutablePath(invoked, &size) || !realpath(invoked, self))
            return fail(EX_UNAVAILABLE, runnerName, "cannot locate ArmBridge");

        const char *name = basenameOf(argv[0]);
        if (strcmp(name, runnerName)) {
            if (!installedTarget(name, self, installed)) return fail(127, name, "no ArmBridge CLI registration");
            return run(self, installed, YES, NO, argc, argv);
        }

        int program = argc > 1 && !strcmp(argv[1], "--") ? 2 : 1;
        BOOL check = argc == 3 && !strcmp(argv[1], "--check-arm");
        if (check) program = 2;
        if (argc == 2 && !strcmp(argv[1], "--help")) { usage(stdout); return 0; }
        if (program >= argc || (program == 1 && argv[1][0] == '-')) { usage(stderr); return EX_USAGE; }
        return run(self, argv[program], check, check, argc - program, argv + program);
    }
}
