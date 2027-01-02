// A Catalyst scene must be created by a LaunchServices-launched Catalyst
// process. An exec of a separate helper loses that launch context. Keep the
// native bundle as NSBundle.main and enter HAO in the original process.
#import "Policy.h"
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <os/log.h>

extern int hao_ipa_main(int argc, char **argv, bool no_keychain_ui);
__attribute__((used, section("__TEXT,__hao_noreexec"))) static const char marker = 1;
__attribute__((used, visibility("default"))) const char *const hao_oslog_format = "%{public}s";

static NSBundle *deviceBundle;
NSBundle *hao_ipa_main_bundle(void) { return deviceBundle; }
// Keep a +1 reference for the life of the guest. CFBundleGetMainBundle is
// a Get API, and the Catalyst process still needs its own main bundle.
static CFBundleRef deviceCFBundle;
CFBundleRef hao_ipa_main_cf_bundle(void) { return deviceCFBundle; }

// Some drivers expose a working Metal renderer but no family flags.
// Check an actual offscreen render pass once on such a device.
static BOOL supportsColorRendering(id<MTLDevice> device) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                width:16 height:16 mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = [device newTextureWithDescriptor:td];
    if (!pass.colorAttachments[0].texture) return NO;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    if (!encoder) return NO;
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    return buffer.status == MTLCommandBufferStatusCompleted;
}

// Limit the legacy compatibility profile to iOS GPUFamily1 v1, v2 and v3.
// More recent families and platform-specific capabilities stay native.
bool hao_ipa_feature_supported(id<MTLDevice> device, uint64_t feature) {
    if ((feature != 0 && feature != 2 && feature != 5) || ![device conformsToProtocol:@protocol(MTLDevice)])
        return false;
    if ([device supportsFamily:MTLGPUFamilyCommon1] || [device supportsFamily:MTLGPUFamilyMac2]) return true;
    static char renderingKey;
    NSNumber *result = objc_getAssociatedObject(device, &renderingKey);
    if (!result) {
        result = @(supportsColorRendering(device));
        objc_setAssociatedObject(device, &renderingKey, result, OBJC_ASSOCIATION_RETAIN);
    }
    return result.boolValue;
}

static int reject(NSString *reason) {
    os_log_error(OS_LOG_DEFAULT, "ArmBridge IPA validation failed: %{public}@", reason);
    fprintf(stderr, "ArmBridge IPA: %s\n", reason.UTF8String);
    return EX_DATAERR;
}

static NSString *verifyIPA(NSURL *root, NSDictionary *record, Target *target) {
    if (hasQuarantine(root) || !codeID(root)) return @"IPA 相容版的來源或外層簽章驗證失敗。";
    NSError *error = nil;
    NSDictionary *guest = admit(target, NO, &error);
    if (!guest || ![guest isEqual:record[@"Guest"]] || ![guest[@"Mode"] isEqual:@"--arm-app"] ||
        [guest[@"Team"] length]) return error.localizedDescription ?: @"IPA 開發副本未通過驗證。";
    NSDictionary *ids = engineIDs(child(root, @"Contents/Helpers"));
    if (!ids || ![ids isEqual:[record dictionaryWithValuesForKeys:ids.allKeys]])
        return @"ArmBridge 引擎簽章已改變。";
    return nil;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
        NSURL *root = standardURL(bundle.bundleURL);
        NSDictionary *record = bundle.infoDictionary[@"ArmBridge"];
        if (![record isKindOfClass:NSDictionary.class] || ![record[@"Version"] isEqual:@1] ||
            ![record[@"iOS"] isEqual:@YES] || !safeExecutableName(record[@"Payload"]) ||
            ![record[@"Guest"] isKindOfClass:NSDictionary.class])
            return reject(@"安裝紀錄或外層簽章無效，請從本機開發版 IPA 重新安裝。");
        NSURL *app = child(child(root, @"Contents/Resources/ArmBridgeOriginal"), record[@"Payload"]);
        if (![standardURL(app).path isEqual:app.path]) return reject(@"無效的 IPA 路徑。");
        Target *target = [[Target alloc] initWithURL:app ios:YES];
        NSString *failure = verifyIPA(root, record, target);
        if (failure && target.valid) {
            // On first launch, filesystem metadata can change during the
            // signature walk. Discard that inspection and redo every check
            // once on a fresh snapshot, before executing any guest code.
            Target *fresh = [[Target alloc] initWithURL:app ios:YES];
            if (fresh.valid && ![target matchesFilesOf:fresh]) {
                target = fresh;
                failure = verifyIPA(root, record, target);
            }
        }
        if (failure) return reject(failure);
        deviceBundle = [NSBundle bundleWithURL:app];
        deviceCFBundle = CFBundleCreate(kCFAllocatorDefault, (__bridge CFURLRef)app);
        if (!deviceBundle || !deviceCFBundle) return reject(@"無法建立 iOS 程式的資源套件。");

        // Use the same signed-image checks as --arm-app. The stage-two
        // arguments always come from the verified bundle, never the caller.
        char **args = calloc(argc + 1, sizeof(char *));
        if (!args || !(args[0] = strdup(target.binary.fileSystemRepresentation))) return EX_OSERR;
        for (int i = 1; i < argc; i++) args[i] = argv[i];
        return hao_ipa_main(argc, args, [record[@"NoKeychainUI"] isEqual:@YES]);
    }
}
