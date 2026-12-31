#import "Dock.h"

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 64;
        NSURL *outer = standardURL([NSURL fileURLWithPath:@(argv[1]) isDirectory:YES]);
        NSURL *inner = child(child(outer, @"Contents/Resources/ArmBridgeOriginal"), outer.lastPathComponent);
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:child(outer, @"Contents/Info.plist") error:nil];
        NSString *old = inner.absoluteString;
        NSDictionary *tile = @{@"GUID":@1234, @"tile-type":@"file-tile",
            @"tile-data":@{@"file-data":@{@"_CFURLString":old, @"_CFURLStringType":@15},
                @"file-label":@"Demo", @"bundle-identifier":@"old", @"book":[NSData data]}};
        NSError *error = nil;
        NSDictionary *new = repairedDockTile(tile, outer, inner, info, &error);
        NSDictionary *data = new[@"tile-data"];
        NSURL *book = [NSURL URLByResolvingBookmarkData:data[@"book"] options:
              NSURLBookmarkResolutionWithoutUI | NSURLBookmarkResolutionWithoutMounting
              relativeToURL:nil bookmarkDataIsStale:NULL error:&error];
        if (error || ![book.path isEqual:outer.path] ||
            ![[NSURL URLWithString:data[@"file-data"][@"_CFURLString"]].path isEqual:outer.path] ||
            ![new[@"GUID"] isEqual:tile[@"GUID"]] || ![data[@"file-label"] isEqual:@"Demo"] ||
            ![data[@"bundle-identifier"] isEqual:info[@"CFBundleIdentifier"]] ||
            ![tile[@"tile-data"][@"file-data"][@"_CFURLString"] isEqual:old] ||
            repairedDockTile(new, outer, inner, info, &error) ||
            repairedDockTile(tile, outer, child(inner, @"Unrelated"), info, &error)) return 1;
        puts("PASS: Dock URL and bookmark follow wrapper, unrelated pins unchanged, idempotent");
    }
}
