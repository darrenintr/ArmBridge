#pragma once
#import "Policy.h"

// Application-scoped XPC only. Do not change service domains, install launch
// daemons or claim publisher entitlements for the translated process.
static NSDictionary *serviceInfo(NSURL *service, NSDictionary *parent, BOOL *native) {
    if (![service.pathExtension isEqual:@"xpc"] || ![standardURL(service).path isEqual:service.path]) return nil;
    NSURL *plist = child(service, @"Contents/Info.plist");
    if (![standardURL(plist).path isEqual:plist.path]) return nil;
    NSDictionary *p = [NSDictionary dictionaryWithContentsOfURL:plist error:nil];
    NSDictionary *settings = p[@"XPCService"];
    NSString *name = p[@"CFBundleExecutable"], *identifier = p[@"CFBundleIdentifier"];
    if (![p[@"CFBundlePackageType"] isEqual:@"XPC!"] || !safeExecutableName(name) ||
        !safeExecutableName(identifier) || ![settings isKindOfClass:NSDictionary.class] ||
        ![settings[@"ServiceType"] isEqual:@"Application"] || settings.count != 1 ||
        p[@"LSEnvironment"] || p[@"MachServices"] || p[@"SMPrivilegedExecutables"]) return nil;
    NSURL *file = child(child(service, @"Contents/MacOS"), name);
    if (![standardURL(file).path isEqual:file.path]) return nil;
    int fd = open(file.fileSystemRepresentation, fileFlags);
    if (fd < 0) return nil;
    struct stat st;
    InfoPair pair = {0};
    BOOL parsed = fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && (st.st_mode & 0111) &&
        !(st.st_mode & (S_ISUID | S_ISGID)) && readMach(fd, st.st_size, &pair);
    close(fd);
    if (!parsed || !codeID(service)) return nil;
    NSDictionary *code = signingInfo(service);
    if (!code || ![code[(__bridge id)kSecCodeInfoIdentifier] isEqual:identifier]) return nil;
    NSString *team = code[(__bridge id)kSecCodeInfoTeamIdentifier] ?: @"";
    if (![team isEqual:parent[@"Team"]]) return nil;
    unsigned flags = [code[(__bridge id)kSecCodeInfoFlags] unsignedIntValue];
    if (!team.length && (!(flags & 2) || [parent[@"Downloaded"] boolValue] ||
                         hasQuarantine(service) || hasQuarantine(file))) return nil;
    NSDictionary *entitlements = code[(__bridge id)kSecCodeInfoEntitlementsDict];
    *native = pair.intel.found && pair.intel.platform == PLATFORM_MACOS && !pair.intel.encrypted &&
              pair.intel.minimumOS <= systemVersion();
    if (*native) {
        // Keep the entire native bundle, its signature and real App Sandbox.
        if (entitlements.count && ![entitlements isEqual:@{@"com.apple.security.app-sandbox":@YES}]) return nil;
    } else {
        // Only local ad-hoc development services can use the translated entry.
        if (team.length || entitlements || !pair.arm.found || pair.arm.platform != PLATFORM_MACOS ||
            pair.arm.encrypted || pair.arm.minimumOS > systemVersion()) return nil;
    }
    return p;
}
