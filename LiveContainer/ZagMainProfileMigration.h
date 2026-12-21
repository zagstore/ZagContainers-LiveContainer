// Host-only migration of recognised, non-synchronizing generic-password items.
// No password/key bytes or persistent references are retrieved. Account metadata is transient.
// No delete, add, certificate enrollment or profile mutation in this module.
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>

static NSSet<NSString *> *ZagMigrationServices(void) {
    return [NSSet setWithArray:@[
        @"app.zagstore.self-update.continuity-probe.v1", @"app.zagstore.byoc-handoff",
        @"app.zagstore.ios.first-launch-report", @"app.zagstore.ios.update-metadata-v2.rollback",
        @"app.zagstore.ios.update-metadata-v2.production-beta", @"app.zagstore.ios.update-metadata-v2.production-stable",
        @"app.zagstore.ios.update-metadata-v2.production-nightly", @"app.zagstore.ios.update-metadata-v2.production-vpn",
        @"app.zagstore.ios.update-metadata-v2.test-beta-only",
        @"app.zagstore.free-account.v1", @"app.zagstore.free-account.simulation",
        @"app.zagstore.native-account", @"app.zagstore.native-apple-id.catalog", @"app.zagstore.developer-account",
        @"app.zagstore.anisette.appleauth.machineid.v1", @"app.zagstore.anisette.appleauth.v1",
        @"app.zagstore.anisette.appleauth.devtoken.v1", @"app.zagstore.anisette.appleauth.pendingcsr.v1",
        @"app.zagstore.anisette.appleauth.session.v1", @"ZagStore.anisette.bridge",
        @"ZagStore.accounts.live-test.runkey", @"ZagStore.accounts.live-test",
        @"ZagStore.live-test.registry", @"ZagStore.live-test.existing-approvals"
    ]];
}

static NSDictionary *ZagMigrationQuery(NSString *group, id kind) {
    return @{(__bridge id)kSecClass:kind, (__bridge id)kSecAttrAccessGroup:group,
             (__bridge id)kSecAttrSynchronizable:(__bridge id)kSecAttrSynchronizableAny};
}

// A journal contains only exact service names and digests of account
// identifiers, never raw identifiers or any secret values.
static NSString *ZagMigrationAccountDigest(NSString *account) {
    NSData *data = [account dataUsingEncoding:NSUTF8StringEncoding];
    if (!data || data.length > 8192) return nil;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    NSMutableString *out = [NSMutableString stringWithCapacity:64];
    for (NSUInteger i = 0; i < sizeof(hash); ++i) [out appendFormat:@"%02x", hash[i]];
    return out;
}

// Exact ownership allowlist, non-synchronizable generic passwords only.
// Other classes are deliberately NOT moved by this candidate.
static NSDictionary *ZagMigrationSnapshotWithAccounts(NSString *group, NSMutableDictionary *accounts, NSString **reason) {
    for (id kind in @[(__bridge id)kSecClassInternetPassword, (__bridge id)kSecClassKey, (__bridge id)kSecClassCertificate]) {
        OSStatus s = SecItemCopyMatching((__bridge CFDictionaryRef)ZagMigrationQuery(group, kind), NULL);
        if (s != errSecItemNotFound) {
            if (reason) *reason = s == errSecSuccess
                ? @"Migration paused: a key, certificate or internet-password item needs a separate validated migration."
                : [NSString stringWithFormat:@"Migration preflight: non-password class status %d.", (int)s];
            return nil;
        }
    }
    NSMutableDictionary *query = ZagMigrationQuery(group, (__bridge id)kSecClassGenericPassword).mutableCopy;
    query[(__bridge id)kSecReturnAttributes] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
    CFTypeRef raw = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &raw);
    id result = CFBridgingRelease(raw);
    if (status == errSecItemNotFound) return @{};
    if (status != errSecSuccess || ![result isKindOfClass:NSArray.class] || [result count] > 512) {
        if (reason) *reason = [NSString stringWithFormat:@"Migration inventory unavailable or oversized (status %d).", (int)status];
        return nil;
    }
    NSSet *allowed = ZagMigrationServices();
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
    for (id item in result) {
        if (![item isKindOfClass:NSDictionary.class]) return nil;
        id service = item[(__bridge id)kSecAttrService];
        id account = item[(__bridge id)kSecAttrAccount];
        id sync = item[(__bridge id)kSecAttrSynchronizable];
        if (![item[(__bridge id)kSecAttrAccessGroup] isEqual:group] ||
            ![service isKindOfClass:NSString.class] || ![allowed containsObject:service] ||
            ![account isKindOfClass:NSString.class] ||
            (sync && (![sync isKindOfClass:NSNumber.class] || [sync boolValue]))) {
            if (reason) *reason = @"Migration paused: an unrecognised or synchronised Keychain item exists. Nothing from that item is shown or moved.";
            return nil;
        }
        NSString *digest = ZagMigrationAccountDigest(account);
        if (!digest) return nil;
        NSMutableArray *arr = snapshot[service];
        if (!arr) { arr = [NSMutableArray array]; snapshot[service] = arr; }
        if ([arr containsObject:digest]) return nil;
        [arr addObject:digest];
        if (accounts) {
            NSMutableDictionary *byDigest = accounts[service];
            if (!byDigest) { byDigest = [NSMutableDictionary dictionary]; accounts[service] = byDigest; }
            byDigest[digest] = account;
        }
    }
    for (NSString *service in snapshot.allKeys) snapshot[service] = [snapshot[service] sortedArrayUsingSelector:@selector(compare:)];
    return snapshot.copy;
}

static NSDictionary *ZagMigrationSnapshot(NSString *group, NSString **reason) {
    return ZagMigrationSnapshotWithAccounts(group, nil, reason);
}

static BOOL ZagMigrationPlanValid(id plan) {
    if (![plan isKindOfClass:NSDictionary.class] || [plan count] == 0 || [plan count] > ZagMigrationServices().count) return NO;
    NSUInteger total = 0;
    for (id service in plan) {
        if (![ZagMigrationServices() containsObject:service]) return NO;
        id ids = plan[service];
        if (![ids isKindOfClass:NSArray.class] || [ids count] == 0 || [ids count] > 512) return NO;
        for (id digest in ids) {
            if (![digest isKindOfClass:NSString.class] || [digest length] != 64 ||
                [digest rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location != NSNotFound)
                return NO;
        }
        if ([NSSet setWithArray:ids].count != [ids count] ||
            ![ids isEqual:[ids sortedArrayUsingSelector:@selector(compare:)]]) return NO;
        total += [ids count];
    }
    return total <= 512;
}

static BOOL ZagMigrationMatches(NSDictionary *left, NSDictionary *right, NSDictionary *plan) {
    if (!left || !right || !ZagMigrationPlanValid(plan)) return NO;
    NSMutableDictionary *unionPlan = [left mutableCopy];
    for (NSString *service in right) {
        NSArray *a = unionPlan[service] ?: @[];
        NSArray *b = right[service];
        NSArray *both = [a arrayByAddingObjectsFromArray:b];
        if ([NSSet setWithArray:both].count != both.count) return NO;
        unionPlan[service] = [both sortedArrayUsingSelector:@selector(compare:)];
    }
    return [unionPlan isEqual:plan];
}

// Only one approved service/account identity per Security update. Raw account
// names are used transiently as query selectors and never written or shown.
// An unexpected new record cannot be selected by a broader service query.
static BOOL ZagMigrationTransfer(NSString *from, NSString *to, NSDictionary *plan, NSString **reason) {
    if (!from.length || !to.length || [from isEqual:to] || !ZagMigrationPlanValid(plan)) return NO;
    for (NSString *service in [plan.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        for (NSString *digest in plan[service]) {
            NSMutableDictionary *accounts = [NSMutableDictionary dictionary];
            NSDictionary *source = ZagMigrationSnapshotWithAccounts(from, accounts, reason);
            NSDictionary *target = ZagMigrationSnapshot(to, reason);
            if (!ZagMigrationMatches(source, target, plan)) {
                if (reason) *reason = @"Migration inventory changed; no further items moved.";
                return NO;
            }
            if (![source[service] containsObject:digest]) continue;
            NSString *account = accounts[service][digest];
            if (!account || ![ZagMigrationAccountDigest(account) isEqual:digest]) return NO;
            NSDictionary *q = @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
                (__bridge id)kSecAttrAccessGroup:from, (__bridge id)kSecAttrService:service,
                (__bridge id)kSecAttrAccount:account, (__bridge id)kSecAttrSynchronizable:@NO};
            OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)q,
                  (__bridge CFDictionaryRef)@{(__bridge id)kSecAttrAccessGroup:to});
            if (status != errSecSuccess) {
                if (reason) *reason = [NSString stringWithFormat:@"Keychain transfer refused (OSStatus %d).", (int)status];
                return NO;
            }
        }
    }
    NSDictionary *source = ZagMigrationSnapshot(from, reason);
    NSDictionary *target = ZagMigrationSnapshot(to, reason);
    if (!source || source.count || ![target isEqual:plan]) {
        if (reason) *reason = @"Migration verification did not match the approved inventory.";
        return NO;
    }
    return YES;
}
