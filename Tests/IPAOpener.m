// Exercise the document handler without changing LaunchServices or user defaults.
#import "IPAOpen.h"
#import <assert.h>

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        assert(argc == 3);
        NSURL *work = [NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
        NSURL *cli = [NSURL fileURLWithPath:@(argv[2])];
        NSURL *src = child(work, @"測試 Other App.IPA");
        NSURL *snapshot = child(work, @"input.ipa");
        NSError *error = nil;
        assert([@"abc" writeToURL:src atomically:YES encoding:NSUTF8StringEncoding error:&error]);
        const char quarantine[] = "0081;00000000;ArmBridgeTest;";
        assert(!setxattr(src.fileSystemRepresentation, "com.apple.quarantine", quarantine,
                         sizeof(quarantine)-1, 0, XATTR_NOFOLLOW));
        NSString *hash = snapshotIPA(src, snapshot, &error);
        assert([hash isEqual:@"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"]);
        assert(hasQuarantine(src));
        char readback[sizeof(quarantine)] = {0};
        assert(getxattr(src.fileSystemRepresentation, "com.apple.quarantine", readback,
                       sizeof(readback), 0, XATTR_NOFOLLOW) == sizeof(quarantine)-1);
        assert(!strcmp(readback, quarantine));
        assert(!ipaCommand(cli, @"inspect", snapshot, &error));
        assert([error.localizedDescription containsString:@"損壞"]);
        assert([@"abcd" writeToURL:src atomically:YES encoding:NSUTF8StringEncoding error:&error]);
        NSString *changed = snapshotIPA(src, child(work, @"second.ipa"), &error);
        assert(changed && ![hash isEqual:changed]);
        assert([[NSString stringWithContentsOfURL:snapshot encoding:NSUTF8StringEncoding error:nil] isEqual:@"abc"]);
        NSURL *link = child(work, @"Link.ipa");
        assert(!symlink(src.fileSystemRepresentation, link.fileSystemRepresentation));
        assert(!snapshotIPA(link, child(work, @"linked.ipa"), &error));
        assert(!chmod(src.fileSystemRepresentation, 0666));
        assert(!snapshotIPA(src, child(work, @"shared.ipa"), &error));
        assert(!snapshotIPA(child(work, @"result"), child(work, @"wrong.ipa"), &error));
        puts("PASS: IPA snapshot, quarantine preserved, content identity, unsupported input and error details");
    }
    return 0;
}
