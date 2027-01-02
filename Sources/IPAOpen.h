#pragma once
#import "Policy.h"
#import <CommonCrypto/CommonDigest.h>

// All decisions apply to the same private snapshot. Never edit the archive
// in Finder, follow a replacement symlink or trust a name or a bundle ID.
static NSString *snapshotIPA(NSURL *source, NSURL *copy, NSError **error) {
    if (!source.isFileURL || ![source.pathExtension.lowercaseString isEqual:@"ipa"]) {
        *error = problem(@"請選擇一個 .ipa 檔案。");
        return nil;
    }
    struct stat before, after;
    int in = open(source.fileSystemRepresentation, fileFlags);
    if (in < 0 || fstat(in, &before) || !S_ISREG(before.st_mode) || before.st_uid != getuid() ||
        (before.st_mode & 0022) || before.st_size <= 0 || before.st_size > 4LL * 1024 * 1024 * 1024) {
        if (in >= 0) close(in);
        *error = problem(@"無法讀取 IPA。請選用自己擁有、其他使用者不能寫入、大小在 4 GiB 以內的非空普通檔案。");
        return nil;
    }
    int out = open(copy.fileSystemRepresentation, O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW, 0600);
    if (out < 0) {
        close(in);
        *error = problem(@"無法建立私人暫存檔。");
        return nil;
    }
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    NSMutableData *buffer = [NSMutableData dataWithLength:256 * 1024];
    off_t left = before.st_size;
    while (left > 0) {
        ssize_t n = read(in, buffer.mutableBytes, (size_t)MIN(left, (off_t)buffer.length));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        ssize_t written = 0;
        while (written < n) {
            ssize_t count = write(out, (const char *)buffer.bytes + written, n - written);
            if (count < 0 && errno == EINTR) continue;
            if (count <= 0) break;
            written += count;
        }
        if (written != n) break;
        CC_SHA256_Update(&ctx, buffer.bytes, (CC_LONG)n);
        left -= n;
    }
    close(in);
    if (close(out) || left || lstat(source.fileSystemRepresentation, &after) || !sameFile(before, after)) {
        *error = problem(@"IPA 在讀取期間變更或暫存空間不足，請待下載完成後重試。");
        return nil;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    return hexData([NSData dataWithBytes:digest length:sizeof(digest)]);
}

static NSString *ipaDiagnostic(NSString *message) {
    if ([message containsString:@"File is not a zip file"] || [message containsString:@"Bad CRC"])
        return @"IPA 封存檔已損壞或下載未完成，請重新下載。";
    if ([message containsString:@"expected Payload/Name.app"] || [message containsString:@"single top-level app"] ||
        [message containsString:@"no app bundle"])
        return @"IPA 必須在 Payload 目錄內包含一個完整的 .app。";
    if ([message containsString:@"provisioning profile"] || [message containsString:@"sealed IPA"])
        return @"這個 IPA 含有描述檔、商店資料、受保護的擴充功能或保留項目。請使用未加密的開發版。";
    if ([message containsString:@"insufficient space"]) return @"磁碟空間不足，無法解壓 IPA。";
    NSString *shortText = [message stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return shortText.length ? [shortText substringToIndex:MIN(shortText.length, 1500u)] : @"安裝工具未能完成檢查。";
}

// Keep stdout (one machine-readable result) separate from diagnostics.
// Writing both streams to private files avoids blocking on a full pipe.
static NSDictionary *ipaCommand(NSURL *cli, NSString *action, NSURL *snapshot, NSError **error) {
    NSTask *task = [NSTask new];
    task.executableURL = cli;
    task.arguments = @[action, snapshot.path];
    task.environment = guestEnvironment();
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    NSURL *dir = snapshot.URLByDeletingLastPathComponent;
    NSURL *out = child(dir, @"result"), *log = child(dir, @"diagnostics");
    for (NSURL *file in @[out, log]) {
        if (![NSFileManager.defaultManager createFileAtPath:file.path contents:nil attributes:nil]) {
            *error = problem(@"無法寫入暫存目錄。");
            return nil;
        }
    }
    NSFileHandle *output = [NSFileHandle fileHandleForWritingToURL:out error:error];
    if (!output) return nil;
    NSFileHandle *diagnostics = [NSFileHandle fileHandleForWritingToURL:log error:error];
    if (!diagnostics) return nil;
    task.standardOutput = output;
    task.standardError = diagnostics;
    if (![task launchAndReturnError:error]) return nil;
    [task waitUntilExit];
    NSData *data = [NSData dataWithContentsOfURL:out];
    id result = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSDictionary *record = [result isKindOfClass:NSDictionary.class] ? result : nil;
    if (task.terminationReason != NSTaskTerminationReasonExit || task.terminationStatus || !record) {
        NSString *reason = record[@"reason"];
        if (!reason.length) reason = [NSString stringWithContentsOfURL:log encoding:NSUTF8StringEncoding error:nil];
        *error = problem(ipaDiagnostic(reason));
        return nil;
    }
    return record;
}
