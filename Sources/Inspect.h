// Inspect the app as data. Never load code from a bundle to read its metadata.
#import <Cocoa/Cocoa.h>
#import <Security/Security.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>
#import <sys/stat.h>
#import <sys/xattr.h>
#import <sys/sysctl.h>
#import <fcntl.h>
#import <unistd.h>
#import <libkern/OSByteOrder.h>

static NSString * const TAError = @"dev.local.TahoeARMLauncher";

static NSError *problem(NSString *s) {
    return [NSError errorWithDomain:TAError code:1 userInfo:@{NSLocalizedDescriptionKey:s}];
}
static NSString *labelForVersion(uint32_t v) {
    if (!v) return @"";
    if (v & 255) return [NSString stringWithFormat:@"%u.%u.%u", v>>16,(v>>8)&255,v&255];
    return [NSString stringWithFormat:@"%u.%u",v>>16,(v>>8)&255];
}
static uint32_t versionNumber(NSString *s) {
    if (![s isKindOfClass:NSString.class]) return 0;
    NSArray<NSString *> *p=[s componentsSeparatedByString:@"."];
    unsigned v[3]={};
    for(NSUInteger i=0;i<MIN(3,p.count);i++) v[i]=(unsigned)MAX(0,MIN(i?255:65535,p[i].integerValue));
    return (v[0]<<16)|(v[1]<<8)|v[2];
}
static uint32_t systemVersion(void) {
    NSOperatingSystemVersion v=NSProcessInfo.processInfo.operatingSystemVersion;
    return (uint32_t)((v.majorVersion<<16)|(v.minorVersion<<8)|v.patchVersion);
}
static NSURL *standardURL(NSURL *url) {
    return url.URLByStandardizingPath.URLByResolvingSymlinksInPath;
}
typedef struct {
    BOOL found, encrypted;
    uint32_t minOS, platform, subtype;
} MachInfo;
typedef struct { MachInfo intel, arm; } InfoPair;

static BOOL readAt(int fd,uint64_t off,void *ptr,size_t n) {
    return pread(fd,ptr,n,(off_t)off)==(ssize_t)n;
}
static BOOL inspectSlice(int fd,uint64_t off,uint64_t size,uint32_t expected,InfoPair *pair) {
    struct mach_header_64 mh;
    if(size<sizeof(mh)|| !readAt(fd,off,&mh,sizeof(mh)) || mh.magic!=MH_MAGIC_64 ||
       (expected && expected!=(uint32_t)mh.cputype) || mh.filetype!=MH_EXECUTE ||
       mh.sizeofcmds>size-sizeof(mh) || mh.sizeofcmds>16*1024*1024 || mh.ncmds>65535 ||
       mh.ncmds>mh.sizeofcmds/sizeof(struct load_command) || !mh.ncmds) return NO;
    if(mh.cputype!=CPU_TYPE_ARM64 && mh.cputype!=CPU_TYPE_X86_64) return YES;
    MachInfo m={YES,NO,0,0,(uint32_t)mh.cpusubtype & ~CPU_SUBTYPE_MASK};
    uint64_t cur=off+sizeof(mh),end=cur+mh.sizeofcmds;
    // Read only the bounded command region, never the code or a multi-GB app.
    NSMutableData *bytes=[NSMutableData dataWithLength:mh.sizeofcmds];
    if(!readAt(fd,cur,bytes.mutableBytes,bytes.length))return NO;
    const uint8_t *p=bytes.bytes;
    for(uint32_t i=0;i<mh.ncmds;i++){
        if(end-cur<sizeof(struct load_command))return NO;
        struct load_command lc; memcpy(&lc,p,sizeof(lc));
        if(lc.cmdsize<sizeof(lc)||lc.cmdsize>end-cur || lc.cmdsize%4)return NO;
        if(lc.cmd==LC_BUILD_VERSION){
            struct build_version_command bv;
            if(lc.cmdsize<sizeof(bv))return NO;
            memcpy(&bv,p,sizeof(bv));m.platform=bv.platform;m.minOS=bv.minos;
        }else if(lc.cmd==LC_VERSION_MIN_MACOSX||lc.cmd==LC_VERSION_MIN_IPHONEOS||
                 lc.cmd==LC_VERSION_MIN_TVOS||lc.cmd==LC_VERSION_MIN_WATCHOS){
            struct version_min_command vm;
            if(lc.cmdsize<sizeof(vm))return NO;
            memcpy(&vm,p,sizeof(vm));m.platform=lc.cmd==LC_VERSION_MIN_MACOSX?PLATFORM_MACOS:PLATFORM_IOS;
            m.minOS=vm.version;
        }else if(lc.cmd==LC_ENCRYPTION_INFO_64||lc.cmd==LC_ENCRYPTION_INFO){
            struct encryption_info_command enc;
            if(lc.cmdsize<sizeof(enc))return NO;
            memcpy(&enc,p,sizeof(enc));if(enc.cryptid)m.encrypted=YES;
        }
        cur+=lc.cmdsize; p+=lc.cmdsize;
    }
    if(cur!=end)return NO;
    if(mh.cputype==CPU_TYPE_ARM64){
        if(!pair->arm.found||m.subtype==CPU_SUBTYPE_ARM64E) pair->arm=m;
    }else if(!pair->intel.found||m.subtype==CPU_SUBTYPE_X86_64_ALL) pair->intel=m;
    return YES;
}
static BOOL readMach(int fd,uint64_t length,InfoPair *pair) {
    struct fat_header hdr;
    if(length<sizeof hdr||!readAt(fd,0,&hdr,sizeof hdr))return NO;
    if(hdr.magic==MH_MAGIC_64)return inspectSlice(fd,0,length,0,pair);
    BOOL wide=hdr.magic==FAT_CIGAM_64;
    if(!wide&&hdr.magic!=FAT_CIGAM)return NO;
    uint32_t count=OSSwapBigToHostInt32(hdr.nfat_arch);
    size_t stride=wide?sizeof(struct fat_arch_64):sizeof(struct fat_arch);
    if(!count||count>64||length<sizeof hdr+stride*count)return NO;
    for(uint32_t i=0;i<count;i++){
        uint64_t pos=sizeof hdr+stride*i,off,len;
        uint32_t cpu;
        if(wide){
            struct fat_arch_64 arch;
            if(!readAt(fd,pos,&arch,sizeof arch))return NO;
            off=OSSwapBigToHostInt64(arch.offset);len=OSSwapBigToHostInt64(arch.size);
            cpu=OSSwapBigToHostInt32(arch.cputype);
        }else{
            struct fat_arch arch;
            if(!readAt(fd,pos,&arch,sizeof arch))return NO;
            off=OSSwapBigToHostInt32(arch.offset);len=OSSwapBigToHostInt32(arch.size);
            cpu=OSSwapBigToHostInt32(arch.cputype);
        }
        if(off<sizeof hdr+stride*count||off>=length||len>length-off)return NO;
        if(cpu==CPU_TYPE_ARM64 || cpu==CPU_TYPE_X86_64)
            if(!inspectSlice(fd,off,len,cpu,pair))return NO;
    }
    return pair->intel.found||pair->arm.found;
}

@interface Target : NSObject
@property(strong) NSURL *url,*binary;
@property(copy) NSString *name,*arch,*message,*bundleID,*minimum;
@property BOOL native,valid;
- (instancetype)initWithURL:(NSURL *)url;
- (NSDictionary *)summary;
@end
@implementation Target
- (instancetype)initWithURL:(NSURL *)url {
    if((self=[super init])){
        _url=standardURL(url);
        _name=_url.lastPathComponent.stringByDeletingPathExtension?:@"App";
        _arch=@"";_minimum=@"";_bundleID=@"";
        _message=[self inspect]?:@"";
        _valid=!_message.length;
    }return self;
}
- (NSString *)inspect {
    if(!_url.isFileURL || ![_url.pathExtension.lowercaseString isEqual:@"app"])
        return @"請揀一個 macOS 應用程式（.app）。";
    if([_url.path isEqual:standardURL(NSBundle.mainBundle.bundleURL).path])
        return @"請揀另一個 App，唔可以啟動自己。";
    if([_url.path containsString:@".app/Contents/"])return @"請揀最外層嘅 .app，唔好直接開內置 Helper。";
    NSURL *info=[_url URLByAppendingPathComponent:@"Contents/Info.plist"];
    struct stat si;
    if(lstat(info.fileSystemRepresentation,&si)||!S_ISREG(si.st_mode)||si.st_size>4*1024*1024 ||
       ![standardURL(info).path isEqual:info.path])
        return @"搵唔到有效嘅 Contents/Info.plist。請先解壓完整嘅 Mac App。";
    NSData *data=[NSData dataWithContentsOfURL:info];
    NSDictionary *pl=data?[NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nil error:nil]:nil;
    if(![pl isKindOfClass:NSDictionary.class]) return @"Info.plist 格式錯誤。";
    NSString *name=pl[@"CFBundleExecutable"];
    if(![name isKindOfClass:NSString.class]||!name.length||[name containsString:@"/"]||[name isEqual:@"."]||
        [name isEqual:@".."]||[name rangeOfString:@"\0"].location!=NSNotFound)
        return @"CFBundleExecutable 無效，無法識別主程式。";
    if([pl[@"CFBundleIdentifier"] isKindOfClass:NSString.class]) _bundleID=[pl[@"CFBundleIdentifier"] copy];
    NSURL *folder=[_url URLByAppendingPathComponent:@"Contents/MacOS" isDirectory:YES];
    NSURL *exe=[folder URLByAppendingPathComponent:name isDirectory:NO];
    _binary=standardURL(exe);
    if(![_binary.path isEqual:exe.path] || ![_binary.URLByDeletingLastPathComponent.path isEqual:folder.path])
        return @"主程式需要喺原裝 Contents/MacOS 目錄，唔支援符號連結。";
    if(strlen(_binary.fileSystemRepresentation)>=1024) return @"App 路徑太長，請移到較淺嘅目錄。";
    int fd=open(_binary.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0)return @"搵唔到主程式，或者冇權限讀取。";
    struct stat st;
    if(fstat(fd,&st)||!S_ISREG(st.st_mode)||(st.st_mode&(S_ISUID|S_ISGID))||
       access(_binary.fileSystemRepresentation,X_OK)){
        close(fd);return @"需要可執行嘅普通檔案，唔支援特權程式。";
    }
    InfoPair pair={};
    BOOL ok=readMach(fd,st.st_size,&pair);close(fd);
    if(!ok||(!pair.arm.found&&!pair.intel.found))return @"主程式唔係支援嘅 64 位元 Mach-O 檔案。";
    _native=pair.intel.found;
    _arch=_native?(pair.arm.found?@"Universal":@"x86_64"):(pair.arm.subtype==CPU_SUBTYPE_ARM64E?@"arm64e":@"arm64");
    MachInfo chosen=_native?pair.intel:pair.arm;
    if(chosen.platform!=PLATFORM_MACOS&&chosen.platform!=PLATFORM_MACCATALYST)
        return @"只支援 Mac App，唔支援 iPhone、iPad 或模擬器程式。";
    uint32_t min=versionNumber(pl[@"LSMinimumSystemVersion"]);
    if(chosen.platform==PLATFORM_MACOS)min=MAX(min,chosen.minOS);
    _minimum=labelForVersion(min);
    if(min>systemVersion())return [NSString stringWithFormat:@"呢個 App 需要 macOS %@ 或以上。轉譯唔會補齊新版 API。",_minimum];
    if(!_native && chosen.encrypted)return @"呢個 ARM App 有加密保護，啟動器無法轉譯。";
    if(!_native&&[_url.path hasPrefix:@"/System/"])return @"請揀獨立安裝嘅 Mac App，唔支援系統內置程式。";
    return nil;
}
- (NSDictionary *)summary {
    return @{@"app":_name,@"bundleID":_bundleID,@"architecture":_arch,@"minimumOS":_minimum,
             @"route":!_valid?@"unsupported":_native?@"native":@"hao",@"reason":_message};
}
@end

static NSURL *engineURL(void) {
#ifdef LAUNCHER_UI_TEST
    return [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[3]];
#else
    return [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Helpers/hao"];
#endif
}
static NSDictionary *guestEnvironment(void) {
    NSDictionary *env=NSProcessInfo.processInfo.environment;
    NSMutableDictionary *clean=[NSMutableDictionary dictionary];
    for(NSString *k in @[@"HOME",@"USER",@"LOGNAME",@"TMPDIR",@"LANG",@"LC_ALL",@"LC_CTYPE",@"SHELL",@"TZ"]){
        if(env[k])clean[k]=env[k];
    }
    clean[@"PATH"]=@"/usr/bin:/bin:/usr/sbin:/sbin";
    return clean;
}
static BOOL hasQuarantine(NSURL *url) {
    if(getxattr(url.fileSystemRepresentation,"com.apple.quarantine",NULL,0,0,0)>=0)return YES;
    return errno!=ENOATTR&&errno!=ENOTSUP;
}
static NSError *checkForRun(Target *target) {
    if(!target.valid)return problem(target.message);
    if(target.native)return nil; // leave native assessment to LaunchServices
    if(![NSFileManager.defaultManager isExecutableFileAtPath:engineURL().path])
        return problem(@"搵唔到 HAO，請重新解壓完整嘅啟動器。");
    if([NSProcessInfo processInfo].operatingSystemVersion.majorVersion!=26)
        return problem(@"呢個版本只針對 x86_64 macOS Tahoe 26。");
    int translated=0;size_t n=sizeof translated;
    if(sysctlbyname("sysctl.proc_translated",&translated,&n,NULL,0)==0&&translated)
        return problem(@"目前係 Apple Silicon 主機，請直接用 Finder 開啟 ARM App。");
    SecStaticCodeRef code=NULL;
    OSStatus status=SecStaticCodeCreateWithPath((__bridge CFURLRef)target.url,kSecCSDefaultFlags,&code);
    if(status==errSecSuccess)status=SecStaticCodeCheckValidity(code,kSecCSStrictValidate|kSecCSCheckAllArchitectures,NULL);
    if(code)CFRelease(code);
    if(status!=errSecSuccess){
        NSString *msg=CFBridgingRelease(SecCopyErrorMessageString(status,NULL));
        return problem([NSString stringWithFormat:@"App 簽署驗證失敗（%d）。請用原裝已簽署版本。 %@",(int)status,msg?:@""]);
    }
    if(hasQuarantine(target.url)||hasQuarantine(target.binary)){
        NSTask *assessment=[NSTask new];
        assessment.executableURL=[NSURL fileURLWithPath:@"/usr/sbin/spctl"];
        assessment.arguments=@[@"--assess",@"--type",@"execute",target.url.path];
        assessment.environment=guestEnvironment();
        assessment.standardOutput=[NSFileHandle fileHandleWithNullDevice];
        assessment.standardError=[NSFileHandle fileHandleWithNullDevice];
        NSError *error=nil;
        if(![assessment launchAndReturnError:&error])return error;
        [assessment waitUntilExit];
        if(assessment.terminationStatus!=0)return problem(@"macOS 未能核准呢個下載嘅 App。請向開發者取得可信版本。");
    }
    return nil;
}
static NSTask *guestTask(Target *target,BOOL interp,BOOL stats,NSArray *args) {
    NSTask *t=[NSTask new];
    t.executableURL=engineURL();
    NSMutableArray *argv=[NSMutableArray array];
    if(interp)[argv addObject:@"--interp"];
    if(stats)[argv addObject:@"--stats"];
    [argv addObjectsFromArray:@[@"--arm-app",@"--",target.binary.path]];
    [argv addObjectsFromArray:args];
    t.arguments=argv;
    t.environment=guestEnvironment();
    t.currentDirectoryURL=[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
    return t;
}
