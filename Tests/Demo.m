#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#ifndef __arm64__
#error The test target must contain only an arm64 slice.
#endif

static NSString *result(void) {
    NSMutableArray *nums=[NSMutableArray array];
    for(int i=1;i<=6;i++) [nums addObject:@(i*i)];
    return [NSString stringWithFormat:@"%@ • %@", [@"arm64" uppercaseString], [nums valueForKeyPath:@"@sum.self"]];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *bundle=NSBundle.mainBundle.bundleIdentifier;
        NSColor *c=[NSColor colorWithSRGBRed:0.4 green:0.35 blue:0.95 alpha:1];
        IMP test=imp_implementationWithBlock(^(id obj){ return 84; });
        int number=((int(*)(id,SEL))test)(nil,@selector(copy));
        imp_removeBlock(test);
        BOOL ok=number==84 && [bundle isEqualToString:@"dev.local.TahoeARMDemo"] &&
            [result() isEqualToString:@"ARM64 • 91"] && c.blueComponent>0.9;
        if(argc>1&&!strcmp(argv[1],"--probe")){
            printf("ARM64 AppKit %s • %s • %s\n",result().UTF8String,bundle.UTF8String,ok?"PASS":"FAIL");
            return ok?0:4;
        }
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSAlert *alert=[NSAlert new];
        alert.messageText=ok?@"ARM64 轉譯成功":@"未通過全部檢查";
        alert.informativeText=[NSString stringWithFormat:@"呢個測試 App 只有 arm64。已經呼叫 Foundation 同 AppKit。\n\n1² + 2² + 3² + 4² + 5² + 6² = %@\n%@",[result() componentsSeparatedByString:@" • "].lastObject,bundle?:@"無法讀取 Bundle ID"];
        [alert addButtonWithTitle:@"完成"];
        [NSApp activate];
        [alert runModal];
        return ok?0:4;
    }
}
