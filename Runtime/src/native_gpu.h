#pragma once
#include <limits.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define HAO_GPU_ROOT "/Library/GPUBundles/"
#define HAO_COREFOUNDATION "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation"

/* CoreFoundation opens the primary plug-in. Only native code inside that
 * same driver can request its private dependencies, including nested bundles.
 * Both paths must use the actual on-disk spelling. */
static bool hao_gpu_request(const char *path, const char *from)
{
    if (strncmp(path, HAO_GPU_ROOT, sizeof HAO_GPU_ROOT - 1)) return false;
    const char *name = path + sizeof HAO_GPU_ROOT - 1;
    const char *suffix = strstr(name, ".bundle/Contents/");
    if (!suffix || suffix == name || memchr(name, '/', suffix - name)) return false;
    const char *inside = suffix + strlen(".bundle/Contents/");
    if (!strcmp(from, HAO_COREFOUNDATION)) {
        size_t len = suffix - name;
        return !strncmp(inside, "MacOS/", 6) && strlen(inside + 6) == len && !memcmp(name, inside + 6, len);
    }
    return !strncmp(path, from, inside - path);
}

/* /Library is outside the sealed system volume. Reject aliases and check
 * every component, including the directories that can replace a file. */
static bool hao_gpu_protected_path(const char *path)
{
    char real[PATH_MAX];
    if (!realpath(path, real) || strcmp(path, real)) return false;
    for (char *p = real + 1; ; p++) {
        if (*p && *p != '/') continue;
        char sep = *p;
        *p = 0;
        struct stat st;
        if (lstat(real, &st) || st.st_uid != 0 || (st.st_mode & (S_IWGRP | S_IWOTH)) ||
            (sep ? !S_ISDIR(st.st_mode) : !S_ISREG(st.st_mode)) || !access(real, W_OK)) return false;
        if (!sep) return true;
        *p = sep;
    }
}
