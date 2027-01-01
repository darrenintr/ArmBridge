#pragma once
#import "Policy.h"

static int withZIP(NSURL *archive, NSURL *tools, int (^visit)(NSURL *, BOOL), NSError **error) {
    struct stat before, after;
    if (lstat(archive.fileSystemRepresentation, &before) || !S_ISREG(before.st_mode)) {
        *error = problem(@"請選擇普通 ZIP 或 IPA 檔案。");
        return EX_DATAERR;
    }
    BOOL quarantined = hasQuarantine(archive);
    if ([archive.pathExtension.lowercaseString isEqual:@"ipa"] &&
        (before.st_uid != getuid() || (before.st_mode & 0022) || quarantined)) {
        *error = problem(@"請使用本人擁有、其他用戶不可寫入且沒有下載隔離的本機開發版 IPA。");
        return EX_DATAERR;
    }
    NSURL *work = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtURL:work withIntermediateDirectories:NO
                       attributes:@{NSFilePosixPermissions:@0700} error:error]) return EX_CANTCREAT;
    int result = EX_DATAERR;
    @try {
        NSURL *helper = child(tools, @"unpack.py");
        *error = process(@"/usr/bin/python3", @[@"-I", @"-B", helper.path, archive.path, work.path], NO);
        if (*error) return result;
        NSArray *files = [fm contentsOfDirectoryAtURL:work includingPropertiesForKeys:nil options:0 error:error];
        NSURL *app = files.firstObject;
        if (files.count != 1 || ![app.pathExtension isEqual:@"app"] ||
            lstat(archive.fileSystemRepresentation, &after) || !sameFile(before, after)) {
            *error = problem(@"ZIP 內容已改變，或沒有唯一的應用程式。");
            return result;
        }
        // Keep the source's quarantine on the extracted bundle. Mounted
        // volumes may also impose quarantine without an extended attribute.
        const char *attr = "com.apple.quarantine";
        ssize_t n = getxattr(archive.fileSystemRepresentation, attr, NULL, 0, 0, XATTR_NOFOLLOW);
        if (n >= 0) {
            NSMutableData *data = [NSMutableData dataWithLength:n];
            if (getxattr(archive.fileSystemRepresentation, attr, data.mutableBytes, n, 0, XATTR_NOFOLLOW) != n ||
                setxattr(app.fileSystemRepresentation, attr, data.bytes, n, 0, XATTR_NOFOLLOW)) {
                *error = problem(@"無法保留 ZIP 的下載隔離屬性。");
                return result;
            }
        } else if (errno != ENOATTR && errno != ENOTSUP) {
            *error = problem(@"無法確認 ZIP 的下載隔離屬性。");
            return result;
        }
        result = visit(app, quarantined || n >= 0);
    } @finally {
        NSError *cleanup = nil;
        if (![fm removeItemAtURL:work error:&cleanup]) fprintf(stderr, "ArmBridge: %s\n", cleanup.localizedDescription.UTF8String);
    }
    return result;
}
