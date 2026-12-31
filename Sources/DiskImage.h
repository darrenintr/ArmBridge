#pragma once

#import "Inspect.h"
#import <sys/clonefile.h>
#import <sys/mount.h>
#import <stdlib.h>

static BOOL diskImageUtility(NSArray<NSString *> *arguments, NSError **error) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/hdiutil"];
    task.arguments = arguments;
    task.environment = guestEnvironment();
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:error]) return NO;
    [task waitUntilExit];
    return task.terminationReason == NSTaskTerminationReasonExit && task.terminationStatus == 0;
}

static NSArray<NSURL *> *diskImageMounts(NSURL *mountRoot) {
    // Match the kernel's mount table against our private directory. Even if
    // attach fails after mounting, cleanup can identify the mounts it made.
    struct statfs *entries = NULL;
    int count = getmntinfo_r_np(&entries, MNT_NOWAIT);
    if (count <= 0) {
        free(entries);
        return nil;
    }
    NSMutableArray<NSURL *> *mounts = [NSMutableArray array];
    for (int index = 0; index < count; index++) {
        NSURL *mount = [NSURL fileURLWithFileSystemRepresentation:entries[index].f_mntonname
                                                     isDirectory:YES
                                                   relativeToURL:nil];
        if ([mount.URLByDeletingLastPathComponent.path isEqualToString:mountRoot.path]) {
            [mounts addObject:mount];
        }
    }
    free(entries);
    return mounts;
}

static NSURL *applicationFromDiskImage(NSArray<NSURL *> *mounts, NSError **error) {
    if (!mounts.count) {
        *error = problem(@"找不到磁碟映像的私人掛載點。");
        return nil;
    }

    NSURL *application = nil;
    for (NSURL *mount in mounts) {
        struct statfs filesystem;
        if (statfs(mount.fileSystemRepresentation, &filesystem) != 0 || !(filesystem.f_flags & MNT_RDONLY)) {
            *error = problem(@"磁碟映像無法以唯讀模式使用。");
            return nil;
        }
        NSArray<NSURL *> *items = [NSFileManager.defaultManager contentsOfDirectoryAtURL:mount
                                                             includingPropertiesForKeys:nil
                                                                                options:0
                                                                                  error:error];
        if (!items) return nil;
        for (NSURL *item in items) {
            if (![item.pathExtension.lowercaseString isEqualToString:@"app"]) continue;
            struct stat status;
            if (lstat(item.fileSystemRepresentation, &status) != 0) {
                *error = problem(@"無法檢查磁碟映像的頂層應用程式。");
                return nil;
            }
            if (!S_ISDIR(status.st_mode)) continue;
            if (application) {
                *error = problem(@"磁碟映像有多個頂層 .app。請在 Finder 選擇要安裝的應用程式。");
                return nil;
            }
            application = item;
        }
    }
    if (!application) *error = problem(@"磁碟映像沒有可用的頂層 .app。");
    return application;
}

static NSError *cleanDiskImage(NSURL *temporary, NSURL *mountRoot) {
    NSArray<NSURL *> *mounts = diskImageMounts(mountRoot);
    if (!mounts) return problem(@"無法確認磁碟映像的掛載狀態。");

    while (mounts.count) {
        NSURL *mount = mounts.firstObject;
        if (!diskImageUtility(@[@"detach", mount.path], NULL)) {
            NSArray<NSURL *> *remaining = diskImageMounts(mountRoot);
            if ([remaining containsObject:mount]) {
                // This is our private, read-only mount. DiskImages may still
                // have it open briefly after the visitor has returned.
                diskImageUtility(@[@"detach", @"-force", mount.path], NULL);
            }
        }
        NSArray<NSURL *> *remaining = diskImageMounts(mountRoot);
        if (!remaining || remaining.count >= mounts.count) {
            return problem(@"無法退出 ArmBridge 暫時掛載的磁碟映像。");
        }
        mounts = remaining;
    }

    NSError *error = nil;
    if (![NSFileManager.defaultManager removeItemAtURL:temporary error:&error]) return error;
    return nil;
}

static int withDiskImage(NSURL *image, int (^visit)(NSURL *app, BOOL quarantined), NSError **error) {
    struct stat status;
    const char *imagePath = image.isFileURL ? image.fileSystemRepresentation : NULL;
    if (!imagePath || ![image.pathExtension.lowercaseString isEqualToString:@"dmg"] ||
        lstat(imagePath, &status) != 0 || !S_ISREG(status.st_mode) || status.st_size <= 0) {
        if (error) *error = problem(@"請選擇可讀取的 .dmg 磁碟映像檔案。");
        return 1;
    }

    BOOL quarantined = hasQuarantine(image);
    NSURL *tempRoot = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    NSURL *template = [tempRoot URLByAppendingPathComponent:@"ArmBridgeImage.XXXXXXXX" isDirectory:YES];
    char *directory = strdup(template.fileSystemRepresentation);
    if (!directory || !mkdtemp(directory)) {
        free(directory);
        if (error) *error = problem(@"無法建立暫時的磁碟映像目錄。");
        return 1;
    }
    // Darwin's mount table uses the absolute on-disk path, including /private.
    char resolved[PATH_MAX];
    if (!realpath(directory, resolved)) {
        rmdir(directory);
        free(directory);
        if (error) *error = problem(@"無法解析暫時的磁碟映像目錄。");
        return 1;
    }
    NSURL *temporary = [NSURL fileURLWithFileSystemRepresentation:resolved isDirectory:YES relativeToURL:nil];
    free(directory);

    NSURL *mountRoot = [temporary URLByAppendingPathComponent:@"Volumes" isDirectory:YES];
    NSURL *stagedImage = [temporary URLByAppendingPathComponent:@"Image.dmg" isDirectory:NO];
    NSError *issue = nil;
    int result = 1;
    @try {
        NSFileManager *files = NSFileManager.defaultManager;
        BOOL createdMountRoot = [files createDirectoryAtURL:mountRoot
                                  withIntermediateDirectories:NO
                                                   attributes:@{NSFilePosixPermissions: @0700}
                                                        error:&issue];
        if (createdMountRoot) {
            // A separate inode lets hdiutil attach another copy of an already
            // mounted image and keeps its metadata writes off the user's file.
            BOOL staged = clonefile(imagePath, stagedImage.fileSystemRepresentation,
                                    CLONE_NOFOLLOW | CLONE_NOOWNERCOPY) == 0;
            if (!staged) staged = [files copyItemAtURL:image toURL:stagedImage error:&issue];
            if (staged && (lstat(stagedImage.fileSystemRepresentation, &status) != 0 ||
                           !S_ISREG(status.st_mode) || status.st_size <= 0)) {
                issue = problem(@"無法建立有效的磁碟映像暫存檔案。");
                staged = NO;
            }
            if (staged) {
                quarantined = quarantined || hasQuarantine(stagedImage);
                NSArray<NSString *> *attach = @[@"attach", @"-readonly", @"-nobrowse", @"-noautoopen",
                                               @"-noautofsck", @"-stdinpass", @"-mountrandom",
                                               mountRoot.path, stagedImage.path];
                NSError *launchError = nil;
                if (!diskImageUtility(attach, &launchError)) {
                    issue = launchError ?: problem(@"無法掛載磁碟映像。請確認映像完整，或先在 Finder 處理密碼或授權條款。");
                } else {
                    NSURL *app = applicationFromDiskImage(diskImageMounts(mountRoot), &issue);
                    if (app) result = visit(app, quarantined);
                }
            }
        }
    } @finally {
        NSError *cleanupError = cleanDiskImage(temporary, mountRoot);
        if (cleanupError) {
            issue = cleanupError;
            if (result == 0) result = 1;
        }
    }
    if (error && issue) *error = issue;
    return result;
}
