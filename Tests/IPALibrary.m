// The main EXE has no direct reference to the leaf dylib. Its constructor
// and the framework resource lookup both have to work inside the guest.
#import <Foundation/Foundation.h>
extern int ipaLeaf(void);

int ipaFramework(void) {
    NSBundle *bundle = [NSBundle bundleWithIdentifier:@"dev.local.ArmBridge.IPA.Kit"];
    NSURL *asset = [bundle URLForResource:@"Message" withExtension:@"txt"];
    if (!asset) return -1;
    NSString *value = [NSString stringWithContentsOfURL:asset encoding:NSUTF8StringEncoding error:NULL];
    return [value isEqual:@"kit resource"] ? ipaLeaf() + 2 : -2;
}
