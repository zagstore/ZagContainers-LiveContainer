#import "RuntimeLaunchValidator.h"

static BOOL LCIsSafeIdentifier(NSString *value, NSUInteger maximumLength) {
    if (![value isKindOfClass:NSString.class] || value.length == 0 || value.length > maximumLength) return NO;
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_')) return NO;
    }
    return YES;
}

NSString *LCRuntimeLaunchInfoRejection(id value) {
    if (![value isKindOfClass:NSDictionary.class]) return @"launch info is not a dictionary";
    NSDictionary *info = value;
    NSSet *allowedKeys = [NSSet setWithArray:@[@"hostUrlScheme", @"selected", @"selectedContainer",
                                               @"bookmarks", @"lcHomePath", @"launchAppUrlScheme",
                                               @"bundleDigest"]];
    for (id key in info) {
        if (![key isKindOfClass:NSString.class]) return @"launch info has a non-string key";
        // NSExtensionItem keeps its attachments inside userInfo, and the
        // extension transport delivers that envelope field even when the host
        // attached nothing. The launch contract sends no attachments, so only
        // an empty array is accepted. It is never part of the launch payload.
        if ([key isEqualToString:NSExtensionItemAttachmentsKey]) {
            id attachments = info[key];
            if (![attachments isKindOfClass:NSArray.class]) return @"NSExtensionItemAttachmentsKey is not an array";
            if ([attachments count] != 0) return @"the launch request carries attachments";
            continue;
        }
        if (![allowedKeys containsObject:key]) {
            NSString *name = [key length] <= 64 ? key : [key substringToIndex:64];
            return [NSString stringWithFormat:@"unexpected launch key '%@'", name];
        }
    }
    NSString *scheme = info[@"hostUrlScheme"];
    NSString *bundleID = info[@"selected"];
    NSString *container = info[@"selectedContainer"];
    NSString *home = info[@"lcHomePath"];
    NSArray *bookmarks = info[@"bookmarks"];
    if (!LCIsSafeIdentifier(scheme, 128)) return @"hostUrlScheme is missing or not a safe identifier";
    if (!LCIsSafeIdentifier(bundleID, 255)) return @"selected is missing or not a safe identifier";
    if (!LCIsSafeIdentifier(container, 128)) return @"selectedContainer is missing or not a safe identifier";
    if (![home isKindOfClass:NSString.class]) return @"lcHomePath is missing";
    if (!home.isAbsolutePath) return @"lcHomePath is not absolute";
    if (![bookmarks isKindOfClass:NSArray.class]) return @"bookmarks is missing";
    if (bookmarks.count > 8) return @"more than 8 bookmarks";
    if (![home.stringByStandardizingPath isEqualToString:home])
        return [NSString stringWithFormat:@"lcHomePath is not in standard form (%lu characters, standardizes to %lu)",
                (unsigned long)home.length, (unsigned long)home.stringByStandardizingPath.length];
    if ([home containsString:@"/../"] || [home hasSuffix:@"/.."]) return @"lcHomePath contains a parent reference";
    NSUInteger index = 0;
    for (id bookmark in bookmarks) {
        if (![bookmark isKindOfClass:NSData.class] || [bookmark length] == 0 || [bookmark length] > 4 * 1024 * 1024)
            return [NSString stringWithFormat:@"bookmark %lu is not valid data", (unsigned long)index];
        index++;
    }
    id launchScheme = info[@"launchAppUrlScheme"];
    if (launchScheme && !LCIsSafeIdentifier(launchScheme, 128)) return @"launchAppUrlScheme is not a safe identifier";
    id digest = info[@"bundleDigest"];
    if (digest) {
        // Seal of the published guest bundle: exactly 64 lowercase hex characters.
        if (![digest isKindOfClass:NSString.class] || [digest length] != 64) return @"bundleDigest is not a SHA-256 digest";
        NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"];
        if ([[digest stringByTrimmingCharactersInSet:hex] length] != 0) return @"bundleDigest is not a SHA-256 digest";
    }
    return nil;
}

BOOL LCValidateRuntimeLaunchInfo(id value) {
    return LCRuntimeLaunchInfoRejection(value) == nil;
}

BOOL LCResolveRuntimeBookmarks(NSArray *bookmarks,
                               NSMutableArray<NSURL *> *resolved,
                               LCRuntimeBookmarkResolver resolver,
                               LCRuntimeBookmarkAccessStarter startAccessing,
                               LCRuntimeBookmarkAccessStopper stopAccessing,
                               NSError **error) {
    [resolved removeAllObjects];
    if (![bookmarks isKindOfClass:NSArray.class] || bookmarks.count > 8 || !resolver || !startAccessing || !stopAccessing) {
        if (error) *error = [NSError errorWithDomain:@"LiveProcess.Bookmarks" code:1 userInfo:nil];
        return NO;
    }
    NSError *failure = nil;
    for (id bookmark in bookmarks) {
        if (![bookmark isKindOfClass:NSData.class] || [bookmark length] == 0 || [bookmark length] > 4 * 1024 * 1024) {
            failure = [NSError errorWithDomain:@"LiveProcess.Bookmarks" code:2 userInfo:nil];
            break;
        }
        NSError *resolveError = nil;
        NSURL *url = resolver(bookmark, &resolveError);
        if (!url || !startAccessing(url)) {
            failure = resolveError ?: [NSError errorWithDomain:@"LiveProcess.Bookmarks" code:3 userInfo:nil];
            break;
        }
        [resolved addObject:url];
    }
    if (!failure) return YES;
    for (NSURL *url in resolved.reverseObjectEnumerator) stopAccessing(url);
    [resolved removeAllObjects];
    if (error) *error = failure;
    return NO;
}

NSArray<NSString *> *LCSharedSigningMaterialKeysPresent(NSUserDefaults *sharedDefaults) {
    NSMutableArray *present = [NSMutableArray array];
    for (NSString *key in @[@"LCCertificateData", @"LCCertificatePassword", @"LCCertificateUpdateDate"]) {
        if ([sharedDefaults objectForKey:key] != nil) [present addObject:key];
    }
    return present;
}

BOOL LCSharedSigningMaterialIsAbsent(NSUserDefaults *sharedDefaults) {
    if (!sharedDefaults) return NO;
    for (NSString *key in @[@"LCCertificateData", @"LCCertificatePassword", @"LCCertificateUpdateDate"]) {
        if ([sharedDefaults objectForKey:key] != nil) return NO;
    }
    return YES;
}
