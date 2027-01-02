#pragma once

// Inspect bundles as files. The same code is compiled into the CLI and wrapper.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <libkern/OSByteOrder.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/xattr.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <string.h>
#import <unistd.h>

static NSError *problem(NSString *message) {
    return [NSError errorWithDomain:@"dev.local.ArmBridge"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSString *labelForVersion(uint32_t version) {
    if (!version) return @"";
    unsigned major = version >> 16;
    unsigned minor = (version >> 8) & 255;
    unsigned patch = version & 255;
    if (patch) return [NSString stringWithFormat:@"%u.%u.%u", major, minor, patch];
    return [NSString stringWithFormat:@"%u.%u", major, minor];
}

static uint32_t versionNumber(NSString *version) {
    if (![version isKindOfClass:NSString.class]) return 0;
    NSArray<NSString *> *components = [version componentsSeparatedByString:@"."];
    if (components.count > 3) return 0;

    uint32_t number = 0;
    for (NSUInteger index = 0; index < components.count; index++) {
        NSString *component = components[index];
        uint32_t limit = index ? 255 : 65535;
        uint32_t value = 0;
        if (!component.length) return 0;
        for (NSUInteger digit = 0; digit < component.length; digit++) {
            unichar character = [component characterAtIndex:digit];
            if (character < '0' || character > '9') return 0;
            value = value * 10 + character - '0';
            if (value > limit) return 0;
        }
        number |= value << (16 - 8 * index);
    }
    return number;
}

static uint32_t systemVersion(void) {
    NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
    return (uint32_t)((version.majorVersion << 16) | (version.minorVersion << 8) | version.patchVersion);
}

static NSURL *standardURL(NSURL *url) {
    return url.URLByStandardizingPath.URLByResolvingSymlinksInPath;
}

typedef struct {
    BOOL found;
    BOOL encrypted;
    BOOL signedImage;
    uint32_t minimumOS;
    uint32_t platform;
    uint32_t subtype;
} MachInfo;

typedef struct {
    MachInfo intel;
    MachInfo arm;
    BOOL nonDeviceSlice, anyEncrypted, anySigned, anyUnsigned;
} InfoPair;

typedef struct {
    uint64_t offset;
    uint64_t size;
    uint32_t cpu;
    uint32_t subtype;
    uint32_t alignment;
} FatSlice;

static BOOL readAt(int fd, uint64_t offset, void *buffer, size_t length) {
    uint8_t *destination = buffer;
    while (length) {
        ssize_t count = pread(fd, destination, length, (off_t)offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return NO;
        offset += count;
        length -= count;
        destination += count;
    }
    return YES;
}

static BOOL macPlatform(uint32_t platform) {
    return platform == PLATFORM_MACOS || platform == PLATFORM_MACCATALYST;
}

static int armSliceRank(uint32_t subtype) {
    // Keep in step with hao_macho_choose_slice.
    if ((subtype & ~CPU_SUBTYPE_MASK) != CPU_SUBTYPE_ARM64E) return 1;
    uint32_t capabilities = subtype & CPU_SUBTYPE_MASK;
    return capabilities == 0 || capabilities == 0x80000000u ? 3 : 2;
}

static BOOL inspectSlice(int fd, uint64_t offset, uint64_t size, const FatSlice *slice, InfoPair *pair,
                         uint32_t fileType) {
    struct mach_header_64 header;
    if (size < sizeof(header) || !readAt(fd, offset, &header, sizeof(header)) ||
        header.magic != MH_MAGIC_64 || header.filetype != fileType ||
        (slice && (slice->cpu != (uint32_t)header.cputype || slice->subtype != (uint32_t)header.cpusubtype)) ||
        header.sizeofcmds > size - sizeof(header) || header.sizeofcmds > 16 * 1024 * 1024 ||
        !header.ncmds || header.ncmds > 65535 ||
        header.ncmds > header.sizeofcmds / sizeof(struct load_command)) {
        return NO;
    }
    if (header.cputype != CPU_TYPE_ARM64 && header.cputype != CPU_TYPE_X86_64) return NO;

    // Read only the bounded command region.
    NSMutableData *commands = [NSMutableData dataWithLength:header.sizeofcmds];
    if (!readAt(fd, offset + sizeof(header), commands.mutableBytes, commands.length)) return NO;

    MachInfo info = {.found = YES, .subtype = (uint32_t)header.cpusubtype};
    BOOL sawVersion = NO;
    BOOL sawEncryption = NO;
    const uint8_t *cursor = commands.bytes;
    size_t remaining = commands.length;
    for (uint32_t index = 0; index < header.ncmds; index++) {
        struct load_command command;
        if (remaining < sizeof(command)) return NO;
        memcpy(&command, cursor, sizeof(command));
        if (command.cmdsize < sizeof(command) || command.cmdsize > remaining || command.cmdsize % 8) return NO;

        switch (command.cmd) {
            case LC_BUILD_VERSION: {
                struct build_version_command version;
                if (sawVersion || command.cmdsize < sizeof(version)) return NO;
                memcpy(&version, cursor, sizeof(version));
                size_t toolsLength = command.cmdsize - sizeof(version);
                if (toolsLength % sizeof(struct build_tool_version) ||
                    version.ntools != toolsLength / sizeof(struct build_tool_version)) return NO;
                info.platform = version.platform;
                info.minimumOS = version.minos;
                sawVersion = YES;
                break;
            }
            case LC_VERSION_MIN_MACOSX:
            case LC_VERSION_MIN_IPHONEOS:
            case LC_VERSION_MIN_TVOS:
            case LC_VERSION_MIN_WATCHOS: {
                struct version_min_command version;
                if (sawVersion || command.cmdsize != sizeof(version)) return NO;
                memcpy(&version, cursor, sizeof(version));
                info.platform = command.cmd == LC_VERSION_MIN_MACOSX ? PLATFORM_MACOS :
                                command.cmd == LC_VERSION_MIN_IPHONEOS ? PLATFORM_IOS :
                                command.cmd == LC_VERSION_MIN_TVOS ? PLATFORM_TVOS : PLATFORM_WATCHOS;
                info.minimumOS = version.version;
                sawVersion = YES;
                break;
            }
            case LC_CODE_SIGNATURE:
                info.signedImage = YES;
                break;
            case LC_ENCRYPTION_INFO_64: {
                struct encryption_info_command_64 encryption;
                if (sawEncryption || command.cmdsize != sizeof(encryption)) return NO;
                memcpy(&encryption, cursor, sizeof(encryption));
                if (encryption.cryptoff > size || encryption.cryptsize > size - encryption.cryptoff) return NO;
                info.encrypted = encryption.cryptid != 0;
                sawEncryption = YES;
                break;
            }
            case LC_ENCRYPTION_INFO:
                // This load command belongs to 32-bit Mach-O.
                return NO;
        }

        cursor += command.cmdsize;
        remaining -= command.cmdsize;
    }
    if (remaining) return NO;

    pair->nonDeviceSlice |= header.cputype != CPU_TYPE_ARM64 || info.platform != PLATFORM_IOS;
    pair->anyEncrypted |= info.encrypted;
    pair->anySigned |= info.signedImage;
    pair->anyUnsigned |= !info.signedImage;
    if (header.cputype == CPU_TYPE_ARM64) {
        if (!pair->arm.found || armSliceRank(info.subtype) > armSliceRank(pair->arm.subtype)) {
            pair->arm = info;
        }
    } else if (!pair->intel.found ||
               (macPlatform(info.platform) && !macPlatform(pair->intel.platform)) ||
               (macPlatform(info.platform) == macPlatform(pair->intel.platform) &&
                (info.subtype & ~CPU_SUBTYPE_MASK) == CPU_SUBTYPE_X86_64_ALL)) {
        pair->intel = info;
    }
    return YES;
}

static BOOL readFatSlice(int fd, uint64_t position, BOOL wide, FatSlice *slice) {
    if (wide) {
        struct fat_arch_64 arch;
        if (!readAt(fd, position, &arch, sizeof(arch)) || arch.reserved) return NO;
        *slice = (FatSlice){
            .offset = OSSwapBigToHostInt64(arch.offset),
            .size = OSSwapBigToHostInt64(arch.size),
            .cpu = OSSwapBigToHostInt32(arch.cputype),
            .subtype = OSSwapBigToHostInt32(arch.cpusubtype),
            .alignment = OSSwapBigToHostInt32(arch.align),
        };
    } else {
        struct fat_arch arch;
        if (!readAt(fd, position, &arch, sizeof(arch))) return NO;
        *slice = (FatSlice){
            .offset = OSSwapBigToHostInt32(arch.offset),
            .size = OSSwapBigToHostInt32(arch.size),
            .cpu = OSSwapBigToHostInt32(arch.cputype),
            .subtype = OSSwapBigToHostInt32(arch.cpusubtype),
            .alignment = OSSwapBigToHostInt32(arch.align),
        };
    }
    return YES;
}

static BOOL readMachOfType(int fd, uint64_t length, InfoPair *pair, uint32_t fileType) {
    struct fat_header header;
    if (length < sizeof(header) || !readAt(fd, 0, &header, sizeof(header))) return NO;
    if (header.magic == MH_MAGIC_64) return inspectSlice(fd, 0, length, NULL, pair, fileType);

    BOOL wide = header.magic == FAT_CIGAM_64;
    if (!wide && header.magic != FAT_CIGAM) return NO;
    enum { maxFatSlices = 64 };
    uint32_t count = OSSwapBigToHostInt32(header.nfat_arch);
    size_t stride = wide ? sizeof(struct fat_arch_64) : sizeof(struct fat_arch);
    uint64_t tableEnd = sizeof(header) + (uint64_t)stride * count;
    if (!count || count > maxFatSlices || tableEnd > length) return NO;

    FatSlice slices[maxFatSlices];
    for (uint32_t index = 0; index < count; index++) {
        FatSlice slice;
        if (!readFatSlice(fd, sizeof(header) + stride * index, wide, &slice) ||
            slice.offset < tableEnd || slice.offset >= length || !slice.size ||
            slice.size > length - slice.offset || slice.alignment >= 63 ||
            slice.offset % (UINT64_C(1) << slice.alignment)) return NO;

        for (uint32_t previous = 0; previous < index; previous++) {
            FatSlice other = slices[previous];
            if ((slice.cpu == other.cpu && slice.subtype == other.subtype) ||
                (slice.offset < other.offset + other.size && other.offset < slice.offset + slice.size)) return NO;
        }
        slices[index] = slice;
    }

    for (uint32_t index = 0; index < count; index++) {
        FatSlice *slice = &slices[index];
        if (slice->cpu != CPU_TYPE_ARM64 && slice->cpu != CPU_TYPE_X86_64) {
            pair->nonDeviceSlice = YES;
            continue;
        }
        if (!inspectSlice(fd, slice->offset, slice->size, slice, pair, fileType)) return NO;
    }
    return pair->intel.found || pair->arm.found;
}

static BOOL readMach(int fd, uint64_t length, InfoPair *pair) {
    return readMachOfType(fd, length, pair, MH_EXECUTE);
}

static NSString *deviceIssue(InfoPair pair) {
    if (!pair.arm.found || pair.nonDeviceSlice) return @"IPA 只支援 ARM64 或 ARM64e 的 iPhoneOS 真機程式碼。";
    if (pair.anyEncrypted) return @"不支援加密的 IPA。請使用本機未加密的開發版本。";
    if (pair.anySigned && pair.anyUnsigned) return @"不同架構的簽署狀態不一致。";
    if (pair.arm.minimumOS > systemVersion()) return @"此 IPA 要求較新的 iOS 執行環境。";
    return nil;
}

static const int directoryFlags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY;
static const int fileFlags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK;

static BOOL safeExecutableName(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length || [name containsString:@"/"] ||
        [name isEqualToString:@"."] || [name isEqualToString:@".."]) return NO;
    for (NSUInteger index = 0; index < name.length; index++) {
        if ([name characterAtIndex:index] == 0) return NO;
    }
    return YES;
}

static BOOL supportedBundleLocation(NSURL *url) {
    NSArray<NSString *> *components = url.pathComponents;
    for (NSUInteger index = 0; index + 1 < components.count; index++) {
        if (![components[index].pathExtension.lowercaseString isEqualToString:@"app"]) continue;
        // A nested Intel helper uses the same layout under a reserved
        // directory. Its unmodified source helper is never a public input.
        if (components.count == index + 9 &&
            [components[index + 1] isEqualToString:@"Contents"] &&
            [components[index + 2] isEqualToString:@"Helpers"] &&
            [components[index + 3] isEqualToString:@"ArmBridgeApps"] &&
            [components[index + 4] isEqualToString:components.lastObject]) index += 4;
        // An installed wrapper keeps its intact signed payload at this exact location.
        return components.count == index + 5 &&
               [components[index + 1] isEqualToString:@"Contents"] &&
               [components[index + 2] isEqualToString:@"Resources"] &&
               [components[index + 3] isEqualToString:@"ArmBridgeOriginal"];
    }
    return YES;
}

static BOOL sameFile(struct stat a, struct stat b) {
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
           a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
           a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec;
}

@interface Target : NSObject
@property (strong, readonly) NSURL *url, *binary;
@property (copy, readonly) NSString *name, *arch, *message, *bundleID, *minimum;
@property (copy, readonly) NSArray<NSNumber *> *deviceFamilies;
@property (readonly) BOOL native, valid, ios, signedImage;
- (instancetype)initWithURL:(NSURL *)url;
- (instancetype)initWithURL:(NSURL *)url ios:(BOOL)ios;
- (NSDictionary *)summary;
@end

@interface Target () {
    struct stat _infoStatus;
    struct stat _binaryStatus;
}
- (BOOL)matchesFilesOf:(Target *)target;
@end

@implementation Target

- (instancetype)initWithURL:(NSURL *)url {
    return [self initWithURL:url ios:NO];
}

- (instancetype)initWithURL:(NSURL *)url ios:(BOOL)ios {
    self = [super init];
    if (self) {
        _ios = ios;
        _url = url.isFileURL ? standardURL(url) : url;
        _name = _url.lastPathComponent.stringByDeletingPathExtension ?: @"App";
        _arch = @"";
        _minimum = @"";
        _bundleID = @"";
        _message = [self inspect] ?: @"";
        _valid = !_message.length;
    }
    return self;
}

- (NSString *)inspect {
    if (!_url.isFileURL || ![_url.pathExtension.lowercaseString isEqualToString:@"app"]) {
        return @"請選擇一個 macOS 應用程式（.app）。";
    }
    if ([_url.path isEqualToString:standardURL(NSBundle.mainBundle.bundleURL).path]) {
        return @"請選擇其他應用程式。ArmBridge 無法開啟自己。";
    }
    if (!supportedBundleLocation(_url)) {
        return @"請選擇最外層的 .app。內附的輔助程式須由主程式開啟。";
    }

    const char *bundlePath = _url.fileSystemRepresentation;
    int bundle = bundlePath ? open(bundlePath, directoryFlags) : -1;
    if (bundle < 0) return @"找不到應用程式目錄，或沒有讀取權限。";
    int contents = openat(bundle, _ios ? "." : "Contents", directoryFlags);
    close(bundle);
    if (contents < 0) return @"找不到有效的 Contents 目錄。請先完整解壓應用程式。";
    NSString *issue = [self inspectContents:contents];
    close(contents);
    return issue;
}

- (NSString *)inspectContents:(int)contents {
    int info = openat(contents, "Info.plist", fileFlags);
    if (info < 0) return @"找不到有效的 Contents/Info.plist。請先完整解壓應用程式。";
    NSMutableData *data = nil;
    if (fstat(info, &_infoStatus) == 0 && S_ISREG(_infoStatus.st_mode) &&
        _infoStatus.st_size > 0 && _infoStatus.st_size <= 4 * 1024 * 1024) {
        data = [NSMutableData dataWithLength:(NSUInteger)_infoStatus.st_size];
        if (!readAt(info, 0, data.mutableBytes, data.length)) data = nil;
    }
    close(info);
    NSDictionary *plist = data ? [NSPropertyListSerialization propertyListWithData:data
                                                                           options:NSPropertyListImmutable
                                                                            format:NULL
                                                                             error:NULL] : nil;
    if (![plist isKindOfClass:NSDictionary.class]) return @"無法讀取 Info.plist，或檔案格式錯誤。";

    NSString *executable = plist[@"CFBundleExecutable"];
    if (!safeExecutableName(executable)) return @"CFBundleExecutable 無效，無法識別主程式。";
    if ([plist[@"CFBundleIdentifier"] isKindOfClass:NSString.class]) {
        _bundleID = [plist[@"CFBundleIdentifier"] copy];
    }

    NSURL *folder = _ios ? _url : [_url URLByAppendingPathComponent:@"Contents/MacOS" isDirectory:YES];
    _binary = [folder URLByAppendingPathComponent:executable isDirectory:NO];
    const char *binaryPath = _binary.fileSystemRepresentation;
    if (!binaryPath || strlen(binaryPath) >= PATH_MAX) return @"應用程式路徑過長，請將它移到較淺的目錄。";

    int macOS = openat(contents, _ios ? "." : "MacOS", directoryFlags);
    if (macOS < 0) return @"找不到有效的 Contents/MacOS 目錄，主程式目錄不可使用符號連結。";
    const char *binaryName = [NSFileManager.defaultManager fileSystemRepresentationWithPath:executable];
    int binary = binaryName ? openat(macOS, binaryName, fileFlags) : -1;
    if (binary < 0) {
        close(macOS);
        return @"無法讀取原裝主程式檔案，主程式不可使用符號連結。";
    }

    BOOL executableFile = fstat(binary, &_binaryStatus) == 0 && S_ISREG(_binaryStatus.st_mode) &&
        !(_binaryStatus.st_mode & (S_ISUID | S_ISGID)) &&
        faccessat(macOS, binaryName, X_OK, AT_SYMLINK_NOFOLLOW | AT_EACCESS) == 0;
    close(macOS);
    InfoPair pair = {0};
    BOOL validMach = executableFile && _binaryStatus.st_size >= 0 &&
        readMach(binary, (uint64_t)_binaryStatus.st_size, &pair);
    close(binary);

    if (!executableFile) return @"主程式須為可執行的普通檔案，不支援特權程式。";
    if (!validMach) return @"主程式不是受支援的 64 位元 Mach-O 執行檔。";

    _native = pair.intel.found && macPlatform(pair.intel.platform);
    if (pair.arm.found && pair.intel.found) {
        _arch = @"Universal";
    } else if (pair.intel.found) {
        _arch = @"x86_64";
    } else {
        _arch = (pair.arm.subtype & ~CPU_SUBTYPE_MASK) == CPU_SUBTYPE_ARM64E ? @"arm64e" : @"arm64";
    }
    MachInfo chosen = _native ? pair.intel : pair.arm;
    _signedImage = chosen.signedImage;
    if (_ios) {
        NSString *issue = deviceIssue(pair);
        if (issue) return issue;
        if (!_bundleID.length || !safeExecutableName(_bundleID) || ![plist[@"CFBundlePackageType"] isEqual:@"APPL"] ||
            (plist[@"CFBundleSupportedPlatforms"] && ![plist[@"CFBundleSupportedPlatforms"] isEqual:@[@"iPhoneOS"]]))
            return @"無效的 iOS 應用程式資料。";
        NSArray *families = plist[@"UIDeviceFamily"];
        if (families) {
            if (![families isKindOfClass:NSArray.class] ||
                (![families containsObject:@1] && ![families containsObject:@2]))
                return @"此套件未列出 iPhone 或 iPad 支援。";
            NSMutableArray *supported = [NSMutableArray array];
            for (NSNumber *family in @[@1, @2]) if ([families containsObject:family]) [supported addObject:family];
            _deviceFamilies = [supported copy];
        }
        uint32_t minimum = MAX(chosen.minimumOS, versionNumber(plist[@"MinimumOSVersion"]));
        _minimum = labelForVersion(minimum);
        if (minimum > systemVersion()) return @"此 IPA 要求較新的 iOS 執行環境。";
        return nil;
    }
    if (!chosen.found || !macPlatform(chosen.platform)) {
        return @"只支援 macOS 應用程式，包括 Mac Catalyst。";
    }

    uint32_t minimum = versionNumber(plist[@"LSMinimumSystemVersion"]);
    NSDictionary *minimumByArchitecture = plist[@"LSMinimumSystemVersionByArchitecture"];
    if ([minimumByArchitecture isKindOfClass:NSDictionary.class]) {
        NSString *architecture = _native ? @"x86_64" : @"arm64";
        minimum = MAX(minimum, versionNumber(minimumByArchitecture[architecture]));
    }
    if (chosen.platform == PLATFORM_MACOS) minimum = MAX(minimum, chosen.minimumOS);
    _minimum = labelForVersion(minimum);
    if (minimum > systemVersion()) {
        return [NSString stringWithFormat:@"此應用程式需要 macOS %@ 或以上版本。", _minimum];
    }
    if (!_native && chosen.encrypted) return @"此 ARM 應用程式的執行檔已加密，無法轉譯。";
    if (!_native && [_url.path.lowercaseString hasPrefix:@"/system/"]) {
        return @"請選擇獨立安裝的 Mac 應用程式。系統內置程式不支援轉譯。";
    }
    return nil;
}

- (BOOL)matchesFilesOf:(Target *)target {
    return target.valid && _native == target.native && _ios == target.ios &&
           [_url.path isEqualToString:target.url.path] && [_binary.path isEqualToString:target.binary.path] &&
           sameFile(_infoStatus, target->_infoStatus) && sameFile(_binaryStatus, target->_binaryStatus);
}

- (NSDictionary *)summary {
    return @{
        @"app": _name,
        @"bundleID": _bundleID,
        @"architecture": _arch,
        @"minimumOS": _minimum,
        @"route": !_valid ? @"unsupported" : _native ? @"native" : _ios ? @"hao-ios" : @"hao",
        @"reason": _message,
    };
}

@end

static NSDictionary<NSString *, NSString *> *guestEnvironment(void) {
    NSDictionary<NSString *, NSString *> *environment = NSProcessInfo.processInfo.environment;
    NSMutableDictionary<NSString *, NSString *> *clean = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"HOME", @"USER", @"LOGNAME", @"TMPDIR", @"LANG", @"LC_ALL", @"LC_CTYPE", @"SHELL", @"TZ"]) {
        if (environment[key]) clean[key] = environment[key];
    }
    clean[@"PATH"] = @"/usr/bin:/bin:/usr/sbin:/sbin";
    return clean;
}

static BOOL hasQuarantine(NSURL *url) {
    const char *path = url.isFileURL ? url.fileSystemRepresentation : NULL;
    if (!path) return YES;
    if (getxattr(path, "com.apple.quarantine", NULL, 0, 0, XATTR_NOFOLLOW) >= 0) return YES;
    if (errno != ENOATTR && errno != ENOTSUP) return YES;
    struct statfs filesystem;
    return statfs(path, &filesystem) != 0 || (filesystem.f_flags & MNT_QUARANTINE) != 0;
}

static NSError *checkForRunPolicy(Target *target, BOOL forceAssessment, BOOL *assessed) {
    if (!target.valid) return problem(target.message ?: @"找不到要開啟的應用程式。");
    Target *current = [[Target alloc] initWithURL:target.url ios:target.ios];
    if (![target matchesFilesOf:current]) return problem(@"應用程式在檢查後已變更，請重新選擇。");
    if (target.native) return nil; // LaunchServices assesses native launches.

#if !defined(__x86_64__)
    return problem(@"目前在 Apple Silicon 主機上，請直接使用 Finder 開啟 ARM 應用程式。");
#endif
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion != 26) {
        return problem(@"ARM 轉譯需要 Intel 版 macOS Tahoe 26。");
    }
    int translated = 0;
    size_t translatedSize = sizeof(translated);
    if (sysctlbyname("sysctl.proc_translated", &translated, &translatedSize, NULL, 0) == 0 && translated) {
        return problem(@"目前在 Apple Silicon 主機上，請直接使用 Finder 開啟 ARM 應用程式。");
    }

#if TARGET_OS_MACCATALYST
    // A local IPA host never launches assessment tools or accepts downloads.
    (void)assessed;
    if (!target.ios || forceAssessment || hasQuarantine(target.url) || hasQuarantine(target.binary))
        return problem(@"只可啟動本機 IPA 開發副本。");
#else
    // Both operations may walk the same large bundle. Keep all validation,
    // overlap the independent tasks, and reap spctl even if signing fails.
    // Limit concurrent reads to small executables. For large images the two
    // scans contend for I/O and have measured worse latency than sequential.
    struct stat binaryInfo;
    BOOL overlap = !lstat(target.binary.fileSystemRepresentation, &binaryInfo) &&
                   binaryInfo.st_size <= 16 * 1024 * 1024;
    NSTask *assessment = nil;
    if (forceAssessment || hasQuarantine(target.url) || hasQuarantine(target.binary)) {
        assessment = [NSTask new];
        assessment.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/spctl"];
        assessment.arguments = @[@"--assess", @"--type", @"execute", target.url.path];
        assessment.environment = guestEnvironment();
        assessment.standardOutput = NSFileHandle.fileHandleWithNullDevice;
        assessment.standardError = NSFileHandle.fileHandleWithNullDevice;
        NSError *error = nil;
        if (overlap && ![assessment launchAndReturnError:&error]) {
            return problem([NSString stringWithFormat:@"無法執行 macOS 安全性評估。%@", error.localizedDescription ?: @""]);
        }
    }
#endif
    SecStaticCodeRef code = NULL;
    OSStatus status = SecStaticCodeCreateWithPath((__bridge CFURLRef)target.url, kSecCSDefaultFlags, &code);
    if (status == errSecSuccess) {
        SecCSFlags flags = kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode;
        status = SecStaticCodeCheckValidity(code, flags, NULL);
    }
    if (code) CFRelease(code);
#if !TARGET_OS_MACCATALYST
    if (assessment && overlap) [assessment waitUntilExit];
#endif
    if (status != errSecSuccess) {
        NSString *message = CFBridgingRelease(SecCopyErrorMessageString(status, NULL));
        return problem([NSString stringWithFormat:@"應用程式的簽署驗證失敗（%d）。請使用原裝已簽署的版本。%@",
                                                  (int)status, message ? [@" " stringByAppendingString:message] : @""]);
    }

#if !TARGET_OS_MACCATALYST
    if (assessment) {
        if (!overlap) {
            NSError *error = nil;
            if (![assessment launchAndReturnError:&error]) return error;
            [assessment waitUntilExit];
        }
        if (assessment.terminationReason != NSTaskTerminationReasonExit || assessment.terminationStatus != 0)
            return problem(@"macOS 未核准此應用程式。請檢查開發者簽章及公證。");
        if (assessed) *assessed = YES;
    }
#endif

    current = [[Target alloc] initWithURL:target.url ios:target.ios];
    if (![target matchesFilesOf:current]) return problem(@"應用程式在驗證期間已變更，請重新選擇。");
    return nil;
}

static NSError *checkForRun(Target *target) {
    return checkForRunPolicy(target, NO, NULL);
}
