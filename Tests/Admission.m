// Measure exactly the wrapper's admission policy without starting a guest.
#import "Policy.h"
int main(int argc, char **argv) {
    if (argc != 2) return EX_USAGE;
    @autoreleasepool {
        NSProcessInfo *process = NSProcessInfo.processInfo;
        NSURL *root = [NSURL fileURLWithPath:process.arguments[1]];
        NSDictionary *receipt = [NSDictionary dictionaryWithContentsOfURL:child(root, @"Contents/Info.plist") error:nil][@"ArmBridge"];
        if (!safeExecutableName(receipt[@"Payload"])) return EX_DATAERR;
        NSURL *app = child(child(root, @"Contents/Resources/ArmBridgeOriginal"), receipt[@"Payload"]);
        double t = process.systemUptime;
        NSError *error = nil;
        NSDictionary *decision = admit([[Target alloc] initWithURL:app], [receipt[@"Guest"][@"Downloaded"] boolValue], &error);
        if (![decision isEqual:receipt[@"Guest"]]) {
            fprintf(stderr, "admission failed: %s\n", error.localizedDescription.UTF8String ?: "identity changed");
            return EX_NOPERM;
        }
        printf("%s %.4f\n", root.lastPathComponent.UTF8String, process.systemUptime - t);
    }
}
