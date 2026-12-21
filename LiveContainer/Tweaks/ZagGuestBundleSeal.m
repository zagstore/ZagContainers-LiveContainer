// SPDX-License-Identifier: AGPL-3.0-or-later
#import "ZagGuestBundleSeal.h"
#include <CommonCrypto/CommonDigest.h>
#include <fcntl.h>
#include <errno.h>
#include <fts.h>
#include <sys/stat.h>
#include <unistd.h>

NSString *const ZagGuestSettingsFile = @"LCAppInfo.plist";
static const NSUInteger ZagSealMaximumEntries = 200000;
static const unsigned long long ZagSealMaximumBytes = 8ULL << 30;

static NSString *ZagHex(const unsigned char *bytes, size_t count) {
    static const char digits[] = "0123456789abcdef";
    if (count != CC_SHA256_DIGEST_LENGTH) return nil;
    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (size_t i = 0; i < count; i++) {
        hex[2*i] = digits[bytes[i] >> 4];
        hex[2*i+1] = digits[bytes[i] & 15];
    }
    hex[count * 2] = 0;
    return [NSString stringWithUTF8String:hex];
}

static BOOL ZagSealNameIsSafe(NSString *relative) {
    if (relative.length == 0 || relative.length > 1024) return NO;
    for (NSUInteger i = 0; i < relative.length; i++) {
        unichar c = [relative characterAtIndex:i];
        if (c < 0x20 || c == 0x7f) return NO;     // keeps the canonical form unambiguous
    }
    return YES;
}

BOOL ZagIsGuestBundleDigest(id value) {
    if (![value isKindOfClass:NSString.class] || [value length] != 64) return NO;
    NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"];
    return [[value stringByTrimmingCharactersInSet:hex] length] == 0;
}

NSString *ZagGuestBundleDigest(NSDictionary<NSString *, NSString *> *files, NSArray<NSString *> *directories) {
    NSMutableDictionary<NSString *, NSString *> *lines = [NSMutableDictionary dictionary];
    for (NSString *directory in directories) lines[directory] = [NSString stringWithFormat:@"d %@\n", directory];
    for (NSString *path in files) lines[path] = [NSString stringWithFormat:@"f %@ %@\n", path, files[path]];
    NSArray *order = [lines.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [a compare:b options:NSLiteralSearch];
    }];
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    const char *header = "zag-guest-bundle-seal-v1\n";
    CC_SHA256_Update(&context, header, (CC_LONG)strlen(header));
    for (NSString *key in order) {
        NSData *line = [lines[key] dataUsingEncoding:NSUTF8StringEncoding];
        CC_SHA256_Update(&context, line.bytes, (CC_LONG)line.length);
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    return ZagHex(digest, sizeof(digest));
}

static const size_t ZagHashChunk = 1 << 20;
static NSString *ZagHashFile(const char *path, const struct stat *expected, unsigned long long *total, unsigned char *buffer, NSString **reason) {
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) { *reason = @"could not be opened"; return nil; }
    struct stat now;
    if (fstat(fd, &now) != 0 || !S_ISREG(now.st_mode) || now.st_dev != expected->st_dev || now.st_ino != expected->st_ino) {
        close(fd); *reason = @"changed while it was being read"; return nil;
    }
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    ssize_t count;
    unsigned long long fileBytes = 0;
    while (YES) {
        count = read(fd, buffer, ZagHashChunk);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        fileBytes += (unsigned long long)count;
        *total += (unsigned long long)count;
        if (*total > ZagSealMaximumBytes) { close(fd); *reason = @"exceeds the size limit"; return nil; }
        CC_SHA256_Update(&context, buffer, (CC_LONG)count);
    }
    struct stat after;
    BOOL unchanged = fstat(fd, &after) == 0 &&
        after.st_dev == now.st_dev && after.st_ino == now.st_ino &&
        after.st_size == now.st_size && fileBytes == (unsigned long long)now.st_size &&
        after.st_mtimespec.tv_sec == now.st_mtimespec.tv_sec &&
        after.st_mtimespec.tv_nsec == now.st_mtimespec.tv_nsec &&
        after.st_ctimespec.tv_sec == now.st_ctimespec.tv_sec &&
        after.st_ctimespec.tv_nsec == now.st_ctimespec.tv_nsec;
    close(fd);
    if (count < 0) { *reason = @"could not be read"; return nil; }
    if (!unchanged) { *reason = @"changed while it was being read"; return nil; }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    return ZagHex(digest, sizeof(digest));
}

NSDictionary *ZagGuestBundleInventory(NSString *root, NSString **reason) {
    NSString *base = root.stringByStandardizingPath;
    struct stat rootInfo;
    if (base.length == 0 || lstat(base.fileSystemRepresentation, &rootInfo) != 0 || !S_ISDIR(rootInfo.st_mode)) {
        if (reason) *reason = @"the guest bundle is missing or is not a directory";
        return nil;
    }
    char *paths[] = { strdup(base.fileSystemRepresentation), NULL };
    size_t baseLength = strlen(paths[0]);
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!fts) { free(paths[0]); if (reason) *reason = @"the guest bundle could not be read"; return nil; }

    unsigned char *buffer = malloc(ZagHashChunk);
    if (!buffer) { fts_close(fts); free(paths[0]); if (reason) *reason = @"not enough memory to verify the guest"; return nil; }
    NSMutableDictionary<NSString *, NSString *> *files = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *directories = [NSMutableArray array];
    unsigned long long total = 0;
    NSString *failure = nil;
    FTSENT *entry;
    while (!failure) {
        errno = 0;
        entry = fts_read(fts);
        if (!entry) {
            // NULL with errno 0 is the end of the walk; anything else is an error.
            if (errno != 0) failure = @"the guest bundle could not be read completely";
            break;
        }
        if (entry->fts_level == 0) {
            if (entry->fts_info != FTS_D && entry->fts_info != FTS_DP) failure = @"the guest bundle is not a directory";
            continue;
        }
        if (entry->fts_info == FTS_DP) continue;
        NSString *relative = nil;
        if (entry->fts_pathlen > baseLength + 1 && entry->fts_path[baseLength] == '/')
            relative = [NSString stringWithUTF8String:entry->fts_path + baseLength + 1];
        if (!relative || !ZagSealNameIsSafe(relative)) { failure = @"the guest bundle contains an unsafe file name"; break; }
        if (files.count + directories.count >= ZagSealMaximumEntries) { failure = @"the guest bundle has too many files"; break; }
        switch (entry->fts_info) {
            case FTS_D:
                [directories addObject:relative];
                break;
            case FTS_F: {
                NSString *why = nil;
                NSString *hash = ZagHashFile(entry->fts_accpath, entry->fts_statp, &total, buffer, &why);
                if (!hash) failure = [NSString stringWithFormat:@"%@ %@", relative, why];
                else files[relative] = hash;
                break;
            }
            case FTS_SL: case FTS_SLNONE:
                failure = [NSString stringWithFormat:@"%@ is a symbolic link", relative];
                break;
            case FTS_DNR: case FTS_ERR: case FTS_NS:
                failure = [NSString stringWithFormat:@"%@ could not be read", relative];
                break;
            default:
                failure = [NSString stringWithFormat:@"%@ is not a regular file or directory", relative];
                break;
        }
    }
    fts_close(fts);
    free(buffer);
    free(paths[0]);
    if (failure) { if (reason) *reason = failure; return nil; }
    [directories sortUsingSelector:@selector(compare:)];
    return @{ @"files": files, @"directories": directories, @"digest": ZagGuestBundleDigest(files, directories) };
}

NSString *ZagGuestBundleRecordMismatch(NSDictionary<NSString *, NSString *> *files, NSDictionary<NSString *, NSString *> *recorded) {
    if (![recorded isKindOfClass:NSDictionary.class] || recorded.count == 0) return @"the install record is missing or empty";
    for (NSString *path in recorded) {
        if (![path isKindOfClass:NSString.class] || ![recorded[path] isKindOfClass:NSString.class]) return @"the install record is invalid";
        if ([path isEqualToString:ZagGuestSettingsFile]) return @"the install record lists the settings file";
        NSString *actual = files[path];
        if (!actual) return [NSString stringWithFormat:@"%@ is missing", path];
        if (![actual isEqualToString:[recorded[path] lowercaseString]]) return [NSString stringWithFormat:@"%@ was modified", path];
    }
    for (NSString *path in files) {
        if (!recorded[path] && ![path isEqualToString:ZagGuestSettingsFile]) return [NSString stringWithFormat:@"%@ was added", path];
    }
    return nil;
}
