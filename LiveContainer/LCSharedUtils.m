#import "LCSharedUtils.h"
#import "FoundationPrivate.h"
#import "UIKitPrivate.h"
#import "utils.h"
#import "Tweaks/ZagGuestBundleSeal.h"
#import "ZagMainProfileMigration.h"
#include <signal.h>
@import MachO;

extern NSUserDefaults *lcUserDefaults;
extern NSString *lcAppUrlScheme;
extern NSBundle *lcMainBundle;

NSString* FBSOpenApplicationOptionKeyActivateAsClassic = @"__ActivateAsClassic";
NSString* FBSOpenApplicationOptionKeyPayloadURL = @"__PayloadURL";

static NSString *ZagEntitledRuntimeGroup(void);

@implementation LCSharedUtils

+ (NSString*) teamIdentifier {
    static NSString* ans = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
#if !TARGET_OS_SIMULATOR
        void* taskSelf = SecTaskCreateFromSelf(NULL);
        CFErrorRef error = NULL;
        CFTypeRef cfans = SecTaskCopyValueForEntitlement(taskSelf, CFSTR("com.apple.developer.team-identifier"), &error);
        if(cfans && CFGetTypeID(cfans) == CFStringGetTypeID()) {
            ans = (__bridge NSString*)cfans;
        }
        CFRelease(taskSelf);
#endif
        if(!ans) {
            // the above seems not to work if the device is jailbroken by Palera1n, so we use the public api one as backup
            // https://stackoverflow.com/a/11841898
            NSString *tempAccountName = @"bundleSeedID";
            NSDictionary *query = @{
                (__bridge NSString *)kSecClass : (__bridge NSString *)kSecClassGenericPassword,
                (__bridge NSString *)kSecAttrAccount : tempAccountName,
                (__bridge NSString *)kSecAttrService : @"",
                (__bridge NSString *)kSecReturnAttributes: (__bridge NSNumber *)kCFBooleanTrue,
            };
            CFDictionaryRef result = nil;
            OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, (CFTypeRef *)&result);
            if (status == errSecItemNotFound)
                status = SecItemAdd((__bridge CFDictionaryRef)query, (CFTypeRef *)&result);
            if (status == errSecSuccess) {
                status = SecItemDelete((__bridge CFDictionaryRef)query); // remove temp item
                NSDictionary *dict = (__bridge_transfer NSDictionary *)result;
                NSString *accessGroup = dict[(__bridge NSString *)kSecAttrAccessGroup];
                NSArray *components = [accessGroup componentsSeparatedByString:@"."];
                NSString *bundleSeedID = [[components objectEnumerator] nextObject];
                ans = bundleSeedID;
            }
        }
    });
    return ans;
}

+ (NSString *)appGroupID {
    static dispatch_once_t once;
    static NSString *appGroupID = @"Unknown";
    dispatch_once(&once, ^{
        if (self.isIntegratedZagStore || self.isServingIntegratedZagStore) {
            // Integrated mode never consults upstream group guesses or writable defaults.
            appGroupID = ZagEntitledRuntimeGroup() ?: @"Unknown";
            return;
        }
        NSArray* possibleAppGroups = @[
            [@"group.com.SideStore.SideStore" stringByAppendingPathExtension:[self teamIdentifier]],
            [@"group.com.rileytestut.AltStore" stringByAppendingPathExtension:[self teamIdentifier]]
        ];
        
        // we prefer app groups with "Apps" in it, which indicate this app group is actually used by the store.
        for (NSString *group in possibleAppGroups) {
            NSURL *path = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group];
            if(!path) {
                continue;
            }
            NSURL *bundlePath = [path URLByAppendingPathComponent:@"Apps"];
            if ([NSFileManager.defaultManager fileExistsAtPath:bundlePath.path]) {
                // This will fail if LiveContainer is installed in both stores, but it should never be the case
                appGroupID = group;
                return;
            }
        }
        
        // if no "Apps" is found, we choose a valid group
        for (NSString *group in possibleAppGroups) {
            NSURL *path = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group];
            if(!path) {
                continue;
            }
            appGroupID = group;
            return;
        }
        
        // if no possibleAppGroup is found, we detect app group from entitlement file
        // Cache app group after importing cert so we don't have to analyze executable every launch
        NSString *cached = [lcUserDefaults objectForKey:@"LCAppGroupID"];
        if (cached && [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:cached]) {
            appGroupID = cached;
            return;
        }
        CFErrorRef error = NULL;
        void* taskSelf = SecTaskCreateFromSelf(NULL);
        CFTypeRef value = SecTaskCopyValueForEntitlement(taskSelf, CFSTR("com.apple.security.application-groups"), &error);
        CFRelease(taskSelf);
        
        if(!value) {
            return;
        }
        NSArray* appGroups = (__bridge NSArray *)value;
        if(appGroups.count > 0) {
            appGroupID = [appGroups firstObject];
        }
    });
    return appGroupID;
}

+ (NSURL*) appGroupPath {
    static NSURL *appGroupPath = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        appGroupPath = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
    });
    return appGroupPath;
}

// The process's own identity, captured when this image loads: before any guest
// bundle replaces NSBundle.mainBundle (overwriteMainNSBundle) or dyld's main
// executable path. Security decisions use only this, never the live main bundle.
static NSString *zagOriginalBundlePath;
static NSString *zagOriginalBundleIdentifier;
static NSDictionary *zagOriginalInfo;
static NSDictionary *zagContainingAppInfo;

__attribute__((constructor)) static void ZagCaptureOriginalProcessIdentity(void) {
    @autoreleasepool {
        NSBundle *main = NSBundle.mainBundle;
        zagOriginalBundlePath = [main.bundlePath copy];
        zagOriginalBundleIdentifier = [main.bundleIdentifier copy];
        zagOriginalInfo = [main.infoDictionary copy];
        if ([zagOriginalBundlePath hasSuffix:@".appex"]) {
            NSString *host = zagOriginalBundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
            if ([host hasSuffix:@".app"]) {
                zagContainingAppInfo = [NSDictionary dictionaryWithContentsOfFile:[host stringByAppendingPathComponent:@"Info.plist"]];
            }
        }
    }
}

static BOOL ZagInfoDeclaresIntegratedStore(NSDictionary *info) {
    NSString *identifier = info[@"CFBundleIdentifier"];
    if ([identifier isKindOfClass:NSString.class] && [identifier hasPrefix:@"app.zagstore.ios"]) return YES;
    // The original, signed Store marker identifies its role, not the group name.
    // A missing runtime or denied entitlement must never select classic mode.
    return info[@"ZagRuntimeAppGroup"] != nil;
}

+ (BOOL)isExtensionProcess {
    return [zagOriginalBundlePath hasSuffix:@".appex"];
}

+ (NSString *)originalProcessBundleIdentifier {
    return zagOriginalBundleIdentifier;
}

+ (NSString *)certificatePassword {
    // LiveProcess is a separately provisioned runtime principal. It must not
    // read the containing app's local signing material from shared defaults.
    if (self.isExtensionProcess || self.isIntegratedZagStore) return nil;
    return [NSUserDefaults.standardUserDefaults objectForKey:@"LCCertificatePassword"];
}

+ (BOOL)isIntegratedZagStore {
    // The Store containing app (any bundle identifier, including the isolated
    // Runtime Lab) declares the fixed runtime App Group request in Info.plist.
    // LiveProcess itself and standalone LiveContainer hosts never do.
    if (self.isExtensionProcess || !zagOriginalInfo) return NO;
    return ZagInfoDeclaresIntegratedStore(zagOriginalInfo);
}

+ (BOOL)isServingIntegratedZagStore {
    // LiveProcess only: decided by the containing app's signed Info.plist, read
    // at load time. Unaffected by the guest bundle replacing the main bundle.
    if (!self.isExtensionProcess || !zagContainingAppInfo) return NO;
    return ZagInfoDeclaresIntegratedStore(zagContainingAppInfo);
}

// Pure signed-entitlement policy (testable without iOS SecTask).
static NSString *ZagRuntimeGroupForEntitlements(id groupValue, id appID, id team, id keys, NSString *bundleID, BOOL isHost) {
    if (![team isKindOfClass:NSString.class] || ![appID isKindOfClass:NSString.class] ||
        ![appID isEqual:[NSString stringWithFormat:@"%@.%@", team, bundleID]]) return nil;
    // Exactly the process's own group (the OS token group may also be present
    // on the host). Wildcards, or the containing Store's group, fail closed.
    if (![keys isKindOfClass:NSArray.class] || ![keys containsObject:appID]) return nil;
    for (id key in keys) {
        if (![key isEqual:appID] &&
            !(isHost && [key isEqual:@"com.apple.token"])) return nil;
    }
    if (![groupValue isKindOfClass:NSArray.class] || [groupValue count] != 1) return nil;
    id group = [groupValue firstObject];
    if (![group isKindOfClass:NSString.class] || ![group hasPrefix:@"group."] ||
        [group length] <= 6 || [group containsString:@"*"]) return nil;
    return group;
}

// Reused main profile: the application identifier is shared implicitly.
// Only the explicit, distinct groups are private. The signed Store marker
// selects this policy; the independent-profile path remains unchanged.
static NSString *ZagMainProfileGroupForEntitlements(id groups, id appID, id team, id keys, NSString *hostID, BOOL isHost) {
    if (![team isKindOfClass:NSString.class] || ![hostID isKindOfClass:NSString.class] ||
        ![appID isEqual:[NSString stringWithFormat:@"%@.%@", team, hostID]]) return nil;
    NSString *wanted = [appID stringByAppendingString:isHost ? @".ZagCredentialVault" : @".ZagRuntimeProbe"];
    if (![keys isEqual:@[wanted]]) return nil;
    if (![groups isKindOfClass:NSArray.class] || [groups count] != 1) return nil;
    id group = [groups firstObject];
    if (![group isKindOfClass:NSString.class] || ![group hasPrefix:@"group."] ||
        [group length] <= 6 || [group containsString:@"*"] || [group isEqual:wanted]) return nil;
    return group;
}

static BOOL ZagUsesMainProfile(void) {
    NSDictionary *info = [LCSharedUtils isExtensionProcess] ? zagContainingAppInfo : zagOriginalInfo;
    return [info[@"ZagMainProfileReuse"] isEqual:@YES];
}

// Metadata/status only. Unknown errors (including a locked Keychain)
// are not treated as empty. Never enumerate or delete existing values.
// 0 = empty, 1 = an item exists, -1 = unknown. Only the latter two
// cases prevent activation; an unknown result never chooses a legacy scope.
static NSInteger ZagSharedKeychainStateWithReason(NSString *appID, NSString *group, NSString **reason) {
    if (reason) *reason = @"Shared Keychain check unavailable.";
    if (!appID.length || !group.length) return -1;
    for (NSString *accessGroup in @[appID, group]) {
        for (id kind in @[(__bridge id)kSecClassGenericPassword, (__bridge id)kSecClassInternetPassword,
                          (__bridge id)kSecClassKey, (__bridge id)kSecClassCertificate]) {
            NSDictionary *query = @{(__bridge id)kSecClass:kind,
                (__bridge id)kSecAttrAccessGroup:accessGroup,
                (__bridge id)kSecAttrSynchronizable:(__bridge id)kSecAttrSynchronizableAny,
                (__bridge id)kSecMatchLimit:(__bridge id)kSecMatchLimitOne};
            OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, NULL);
            // No credential values, account names or labels are logged.
            // Only a class index, group role and OSStatus; never item contents or names.
            NSString *role = [accessGroup isEqual:appID] ? @"common app-ID" : @"App Group";
            NSString *kindName = [kind isEqual:(__bridge id)kSecClassGenericPassword] ? @"generic password" :
                [kind isEqual:(__bridge id)kSecClassInternetPassword] ? @"internet password" :
                [kind isEqual:(__bridge id)kSecClassKey] ? @"key" : @"certificate";
            if (status == errSecSuccess) {
                if (reason) *reason = [NSString stringWithFormat:@"Existing item in %@ (%@). No item was read or removed.", role, kindName];
            }
            if (status == errSecSuccess) return 1;
            if (status == errSecItemNotFound) continue;
            // Some OS/profile combinations deny Keychain access to the App
            // Group itself. Both processes independently prove that denial.
            if ([accessGroup isEqual:group] && status == errSecMissingEntitlement) continue;
            if (reason) *reason = [NSString stringWithFormat:@"Shared Keychain check returned OSStatus %d in %@ (%@).", (int)status, role, kindName];
            NSLog(@"[ZagRuntime] Shared Keychain readiness status %d", (int)status);
            return -1;
        }
    }
    if (reason) *reason = @"Shared Keychain check clear.";
    return 0;
}

static NSInteger ZagSharedKeychainState(NSString *appID, NSString *group) {
    return ZagSharedKeychainStateWithReason(appID, group, NULL);
}
static NSString *zagScopeDiagnostic;

// Read this process's effective, OS-enforced entitlements, not the profile
// ceiling and not guest-writable preferences. A single-profile signing lane
// must not turn an invalidly signed extension into a guest execution principal.
static NSString *ZagEntitledRuntimeGroup(void) {
    if (!zagOriginalBundleIdentifier.length) return nil;
    if ([LCSharedUtils isIntegratedZagStore]) {
        NSString *path = [zagOriginalBundlePath stringByAppendingPathComponent:@"PlugIns/LiveProcess.appex/Info.plist"];
        NSDictionary *extensionInfo = [NSDictionary dictionaryWithContentsOfFile:path];
        if (![extensionInfo[@"CFBundleIdentifier"] isEqual:[zagOriginalBundleIdentifier stringByAppendingString:@".LiveProcess"]]) return nil;
    } else {
        id hostID = zagContainingAppInfo[@"CFBundleIdentifier"];
        if (![LCSharedUtils isServingIntegratedZagStore] || ![hostID isKindOfClass:NSString.class] ||
            ![zagOriginalBundleIdentifier isEqual:[hostID stringByAppendingString:@".LiveProcess"]]) return nil;
    }
    void *task = SecTaskCreateFromSelf(NULL);
    if (!task) return nil;
    id groupValue = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.security.application-groups"), NULL));
    id appID = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR("application-identifier"), NULL));
    id team = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.developer.team-identifier"), NULL));
    id keys = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR("keychain-access-groups"), NULL));
    CFRelease(task);
    BOOL host = [LCSharedUtils isIntegratedZagStore];
    NSString *group = ZagUsesMainProfile()
        ? ZagMainProfileGroupForEntitlements(groupValue, appID, team, keys,
              host ? zagOriginalBundleIdentifier : zagContainingAppInfo[@"CFBundleIdentifier"], host)
        : ZagRuntimeGroupForEntitlements(groupValue, appID, team, keys, zagOriginalBundleIdentifier, host);
    return group && [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group] ? group : nil;
}

#include "ZagMigrationJournal.inc"

// nil: independent-profile path (unchanged). Empty string: fail closed.
// A reused-profile install with legacy records remains in Store-only mode;
// no credential migration, deletion, export or identity replacement occurs.
+ (NSString *)zagStoreCredentialScope {
    if (!ZagUsesMainProfile()) return nil;
    if (![self isIntegratedZagStore]) return @"";
    static NSString *scope;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        scope = @"";
        zagScopeDiagnostic = @"Effective runtime group or team identity unavailable.";
        NSString *group = ZagEntitledRuntimeGroup();
        NSString *team = [self teamIdentifier];
        if (!group || !team.length) return;
        NSString *appID = [NSString stringWithFormat:@"%@.%@", team, zagOriginalBundleIdentifier];
        NSString *vault = [appID stringByAppendingString:@".ZagCredentialVault"];
        // This sentinel is in the host-only Keychain group. Never fall back
        // to a guest-writable group after activation.
        NSDictionary *marker = @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrAccessGroup:vault,
            (__bridge id)kSecAttrService:@"app.zagstore.runtime.vault.v1",
            (__bridge id)kSecAttrAccount:@"activated"};
        OSStatus check = SecItemCopyMatching((__bridge CFDictionaryRef)marker, NULL);
        zagScopeDiagnostic = [NSString stringWithFormat:@"Private vault activation marker lookup: OSStatus %d.", (int)check];
        if (ZagMigrationJournalExists()) {
            NSString *migrationReason = @"Credential migration paused.";
            if (!ZagMigrationResume(appID, vault, group, check, &migrationReason)) {
                zagScopeDiagnostic = migrationReason;
                return;
            }
        }
        if (check == errSecSuccess) {
            [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"ZagMainProfileVaultActivated"];
            scope = vault; return;
        }
        if (check == errSecItemNotFound &&
            [NSUserDefaults.standardUserDefaults boolForKey:@"ZagMainProfileVaultActivated"])
            zagScopeDiagnostic = @"Previously activated private vault marker is missing.";
        if (check != errSecItemNotFound ||
            [NSUserDefaults.standardUserDefaults boolForKey:@"ZagMainProfileVaultActivated"]) return;
        NSString *legacyReason = nil;
        NSInteger legacy = ZagSharedKeychainStateWithReason(appID, group, &legacyReason);
        zagScopeDiagnostic = legacyReason;
        if (legacy == 1) {
            // Keep existing Store credentials available from the original
            // app-ID group. No guest can launch in this process or mode.
            scope = appID;
            return;
        }
        if (legacy != 0) return;
        NSMutableDictionary *add = marker.mutableCopy;
        add[(__bridge id)kSecValueData] = [@"activated" dataUsingEncoding:NSUTF8StringEncoding];
        add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
        OSStatus result = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
        // Same conditional verification as before, now with status-only reporting.
        OSStatus verify = (result == errSecSuccess || result == errSecDuplicateItem)
            ? SecItemCopyMatching((__bridge CFDictionaryRef)marker, NULL) : result;
        zagScopeDiagnostic = [NSString stringWithFormat:@"Private vault activation: add OSStatus %d; verification OSStatus %d.", (int)result, (int)verify];
        if ((result == errSecSuccess || result == errSecDuplicateItem) &&
            verify == errSecSuccess) {
            [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"ZagMainProfileVaultActivated"];
            scope = vault;
        }
    });
    return scope;
}

+ (BOOL)zagMainProfileCredentialBoundaryReady {
    if (!ZagUsesMainProfile()) return YES;
    NSString *group = ZagEntitledRuntimeGroup();
    NSString *team = [self teamIdentifier];
    if (!group || !team.length) return NO;
    BOOL host = [self isIntegratedZagStore];
    NSString *hostID = host ? zagOriginalBundleIdentifier : zagContainingAppInfo[@"CFBundleIdentifier"];
    NSString *appID = [NSString stringWithFormat:@"%@.%@", team, hostID];
    if (host && ![[self zagStoreCredentialScope] isEqual:[appID stringByAppendingString:@".ZagCredentialVault"]]) return NO;
    // Recheck immediately before a guest begins. No shared items are
    // adopted, and an ambiguous OS result refuses the launch.
    return ZagSharedKeychainState(appID, group) == 0;
}

+ (NSString *)zagMainProfileCredentialBoundaryDiagnostic {
    if (!ZagUsesMainProfile()) return @"Main-profile mode not active.";
    NSString *group = ZagEntitledRuntimeGroup();
    NSString *team = [self teamIdentifier];
    if (!group || !team.length) return @"Effective runtime group or team identity unavailable.";
    BOOL host = [self isIntegratedZagStore];
    NSString *hostID = host ? zagOriginalBundleIdentifier : zagContainingAppInfo[@"CFBundleIdentifier"];
    NSString *appID = [NSString stringWithFormat:@"%@.%@", team, hostID];
    if (host && ![[self zagStoreCredentialScope] isEqual:[appID stringByAppendingString:@".ZagCredentialVault"]])
        return zagScopeDiagnostic ?: @"Private credential scope unavailable.";
    NSString *reason = nil;
    NSInteger state = ZagSharedKeychainStateWithReason(appID, group, &reason);
    return state == 0 ? @"Readiness changed during diagnostic recheck; restart and retry." : (reason ?: @"Shared Keychain check unavailable.");
}

// Only the original Store can inspect/authorize the private migration journal.
+ (NSDictionary<NSString *, id> *)zagMainProfileMigrationPreview {
    if (!ZagUsesMainProfile() || !self.isIntegratedZagStore || self.isExtensionProcess)
        return @{@"detail":@"Migration is unavailable in this process."};
    if (ZagMigrationJournalExists())
        return @{@"detail":@"A migration is already pending or needs recovery. Restart Zag Store; do not reinstall an older build."};
    NSString *group = ZagEntitledRuntimeGroup(), *team = self.teamIdentifier;
    if (!group.length || !team.length || self.zagRunningGuests.count)
        return @{@"detail":@"Close guests and verify the runtime identity first."};
    NSString *appID = [NSString stringWithFormat:@"%@.%@", team, zagOriginalBundleIdentifier];
    NSString *vault = [appID stringByAppendingString:@".ZagCredentialVault"];
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"ZagMainProfileVaultActivated"] ||
        ![[self zagStoreCredentialScope] isEqual:appID])
        return @{@"detail":@"Migration requires an inactive vault and the original Store credential scope."};
    NSString *reason = @"Migration inventory cannot be verified.";
    NSDictionary *source = ZagMigrationSnapshot(appID, &reason);
    if (!source || !ZagMigrationPlanValid(source)) return @{@"detail":reason ?: @"No recognised migratable items."};
    NSDictionary *target = ZagMigrationSnapshot(vault, &reason);
    if (!target || target.count) return @{@"detail":@"Private vault is not verified empty. No migration started."};
    if (ZagSharedKeychainState(group, group) != 0)
        return @{@"detail":@"Provider App Group Keychain is not verified empty. No entries there will be moved."};
    NSUInteger count = 0;
    for (NSArray *ids in source.allValues) count += ids.count;
    return @{@"plan":source, @"count":@(count),
        @"detail":[NSString stringWithFormat:@"%lu recognised, device-local Keychain items can be moved without exporting their values.", (unsigned long)count]};
}

+ (NSString *)zagAuthorizeMainProfileMigration:(NSDictionary<NSString *, id> *)preview {
    if (!ZagUsesMainProfile() || !self.isIntegratedZagStore || self.isExtensionProcess)
        return @"Migration unavailable.";
    NSDictionary *current = [self zagMainProfileMigrationPreview];
    if (!ZagMigrationPlanValid(current[@"plan"]) || ![current[@"plan"] isEqual:preview[@"plan"]])
        return @"Credential inventory changed or cannot be verified. No migration authorised.";
    NSString *team = self.teamIdentifier;
    NSString *appID = [NSString stringWithFormat:@"%@.%@",team,zagOriginalBundleIdentifier];
    NSString *vault = [appID stringByAppendingString:@".ZagCredentialVault"];
    if (!ZagMigrationSave(@{@"appID":appID, @"vault":vault, @"plan":current[@"plan"], @"phase":@"forward"}))
        return @"Migration approval could not be saved. No credentials moved.";
    return @"Migration approved. Close Zag Store completely from the app switcher, then reopen it. Migration runs before credential storage is opened. Do not install an older build while migration is pending.";
}

// Only the effective OS entitlement can authorize development execution.
+ (BOOL)zagDevelopmentSigningEnabled {
#if TARGET_OS_SIMULATOR
    return NO;
#else
    void *task = SecTaskCreateFromSelf(NULL);
    if (!task) return NO;
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, CFSTR("get-task-allow"), NULL);
    BOOL enabled = value && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)value);
    if (value) CFRelease(value);
    CFRelease(task);
    return enabled;
#endif
}

+ (BOOL)zagContainersHostAllowed {
    if (!self.isIntegratedZagStore) return YES; // standalone upstream unchanged
    if (!self.zagDevelopmentSigningEnabled || !self.zagRuntimeGuestBundleRoot) return NO;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    // Store-private preference; never read a guest-writable App Group value.
    return [defaults objectForKey:@"ZagStore.containersEnabled"] == nil ||
        [defaults boolForKey:@"ZagStore.containersEnabled"];
}

+ (NSURL *)zagRuntimeGuestBundleRoot {
    NSString *group = [self appGroupID];
    if (!(self.isIntegratedZagStore || self.isServingIntegratedZagStore) || [group isEqual:@"Unknown"]) return nil;
    NSURL *container = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group];
    return [container URLByAppendingPathComponent:@"LiveContainer/Applications" isDirectory:YES];
}

+ (NSDictionary *)zagGuestBundleInventoryAtPath:(NSString *)path reason:(NSString **)reason {
    return ZagGuestBundleInventory(path, reason);
}

+ (NSString *)zagGuestBundleDigestWithFiles:(NSDictionary<NSString *, NSString *> *)files directories:(NSArray<NSString *> *)directories {
    return ZagGuestBundleDigest(files, directories);
}

+ (NSString *)zagGuestBundleRecordMismatchForFiles:(NSDictionary<NSString *, NSString *> *)files recorded:(NSDictionary<NSString *, NSString *> *)recorded {
    return ZagGuestBundleRecordMismatch(files, recorded);
}

static NSMutableDictionary<NSString *, NSArray *> *zagPreparedDigests;

+ (void)zagSetPreparedGuestDigest:(NSString *)digest forBundle:(NSString *)bundle {
    @synchronized (self) {
        if (!zagPreparedDigests) zagPreparedDigests = [NSMutableDictionary dictionary];
        if (!bundle) return;
        if (ZagIsGuestBundleDigest(digest)) zagPreparedDigests[bundle] = @[digest, NSDate.date];
        else [zagPreparedDigests removeObjectForKey:bundle];
    }
}

+ (NSString *)zagTakePreparedGuestDigestForBundle:(NSString *)bundle {
    @synchronized (self) {
        if (!bundle) return nil;
        NSArray *entry = zagPreparedDigests[bundle];
        [zagPreparedDigests removeObjectForKey:bundle];
        if (!entry || -[(NSDate *)entry[1] timeIntervalSinceNow] > 120) return nil;
        return entry[0];
    }
}

static NSString *const ZagRunningGuestsKey = @"ZagRuntimeRunningGuests";

+ (void)zagRegisterRunningGuestPID:(int)pid bundle:(NSString *)bundle {
    if (pid <= 0 || !bundle) return;
    @synchronized (self) {
        NSMutableDictionary *running = [[self zagRunningGuests] mutableCopy];
        running[[NSString stringWithFormat:@"%d", pid]] = bundle;
        [NSUserDefaults.standardUserDefaults setObject:running forKey:ZagRunningGuestsKey];
    }
}

+ (NSDictionary<NSString *, NSString *> *)zagRunningGuests {
    @synchronized (self) {
        NSDictionary *stored = [NSUserDefaults.standardUserDefaults dictionaryForKey:ZagRunningGuestsKey];
        NSMutableDictionary *alive = [NSMutableDictionary dictionary];
        for (NSString *key in stored) {
            int pid = [key isKindOfClass:NSString.class] ? key.intValue : 0;
            if (pid <= 0 || ![stored[key] isKindOfClass:NSString.class]) continue;
            // ESRCH means the process is gone. Any other result (alive, or
            // not signalable from this sandbox) counts as running: fail closed.
            errno = 0;
            if (kill(pid, 0) == 0 || errno != ESRCH) alive[key] = stored[key];
        }
        if (![alive isEqualToDictionary:stored ?: @{}]) {
            [NSUserDefaults.standardUserDefaults setObject:alive forKey:ZagRunningGuestsKey];
        }
        return alive;
    }
}

// MARK: Zag Containers runtime wording

static NSString *const ZagRuntimeStringsFile = @"ZagRuntimeStrings.plist";
static NSString *(^zagRuntimeTranslator)(NSString *) = nil;

+ (NSDictionary<NSString *, NSString *> *)zagRuntimeEnglishStrings {
    static NSDictionary *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = @{
            @"lc.common.cancel": @"Cancel",
            @"lc.common.close": @"Close",
            @"lc.common.copy": @"Copy",
            @"lc.common.error": @"Error",
            @"lc.common.ok": @"OK",
            @"lc.container.inUse": @"This profile is already in use.",
            @"lc.guestTweak.appSwitchTip %@": @"Switch to %@? This app will close.",
            @"lc.guestTweak.openInLc %@": @"Open in %@",
            @"lc.guestTweak.openInCurrentApp": @"Open in This App",
            @"lc.guestTweak.error.bundleNotFound %@": @"%@ isn't installed in Zag Store.",
            @"lc.guestTweak.openWebPageTip": @"Open the web page and the app it belongs to? This app will close. If the app supports universal links, you can open the page in this app instead.",
            @"lc.guestTweak.restartToInstall": @"Open Zag Store to install apps.",
            @"lc.multitask.copyPid": @"Copy Process ID",
            @"lc.multitask.enablePip": @"Picture in Picture",
            @"lc.multitask.scale": @"Scale",
            @"lc.multitaskAppWindow.appTerminated": @"This app has closed.",
            @"lc.signer.latestCertificateInvalidErr": @"The app is signed with the current certificate, but its signature isn't valid. Reinstall it from its package.",
            @"lc.signer.noCertificateFoundErr": @"No signing certificate was found. Set up signing in Zag Store, then try again.",
            @"lc.utils.requireAuthentication": @"Authentication required.",
            @"zag.runtime.alertTitle": @"Zag Containers",
            @"zag.runtime.storeName": @"Zag Store",
            @"zag.runtime.extensionMissing": @"The Zag Containers runtime is missing from this installation of Zag Store. Reinstall Zag Store.",
            @"zag.runtime.starting %@": @"Starting %@…",
            @"zag.runtime.launchFailed %@": @"%@ couldn't open.",
            @"zag.runtime.launchEnded": @"The app closed while it was starting.",
            @"zag.runtime.launchNoStart": @"The app didn't start within 15 seconds.",
            @"zag.runtime.diagnosticsHint": @"For details, open Settings › Diagnostics › Container Diagnostics, then tap Copy Diagnostic.",
            @"zag.runtime.copyDiagnostic": @"Copy Diagnostic",
        };
    });
    return table;
}

// Shown inside guests (LiveProcess), so they are published for it.
+ (NSSet<NSString *> *)zagGuestVisibleRuntimeStringKeys {
    return [NSSet setWithArray:@[@"lc.common.cancel", @"lc.common.ok", @"lc.guestTweak.appSwitchTip %@",
        @"lc.guestTweak.openInLc %@", @"lc.guestTweak.openInCurrentApp", @"lc.guestTweak.openWebPageTip", @"lc.guestTweak.error.bundleNotFound %@",
        @"lc.guestTweak.restartToInstall", @"lc.utils.requireAuthentication", @"zag.runtime.alertTitle", @"zag.runtime.storeName"]];
}

+ (void)zagSetRuntimeStringTranslator:(NSString * (^)(NSString *))translator {
    @synchronized (self) { zagRuntimeTranslator = [translator copy]; }
}

static NSURL *ZagRuntimeStringsURL(void) {
    NSString *group = [LCSharedUtils appGroupID];
    if (!([LCSharedUtils isIntegratedZagStore] || [LCSharedUtils isServingIntegratedZagStore]) || [group isEqual:@"Unknown"]) return nil;
    return [[NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group] URLByAppendingPathComponent:ZagRuntimeStringsFile];
}

// Only %@ arguments, the same number as the English. Positional forms allowed.
static BOOL ZagFormatMatches(NSString *english, NSString *value) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"%(?:%|([0-9]+\\$)?([^%]*?)([@a-zA-Z]))" options:0 error:nil];
    NSUInteger (^count)(NSString *, BOOL *) = ^NSUInteger(NSString *text, BOOL *ok) {
        __block NSUInteger n = 0;
        [re enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) {
            if ([[text substringWithRange:m.range] isEqualToString:@"%%"]) return;
            NSRange conv = [m rangeAtIndex:3], mid = [m rangeAtIndex:2];
            if (conv.location == NSNotFound || ![[text substringWithRange:conv] isEqualToString:@"@"] || mid.length) { *ok = NO; *stop = YES; return; }
            n++;
        }];
        return n;
    };
    BOOL ok = YES;
    NSUInteger expected = count(english, &ok);
    NSUInteger actual = count(value, &ok);
    return ok && expected == actual && [value componentsSeparatedByString:@"%"].count - 1 <= 2 * expected + 8;
}

+ (NSDictionary<NSString *, NSString *> *)zagValidatedRuntimeStrings:(id)published {
    // Guest code can write the runtime App Group: every entry is checked, and
    // anything unexpected falls back to the built-in English.
    NSMutableDictionary *valid = [NSMutableDictionary dictionary];
    if (![published isKindOfClass:NSDictionary.class]) return valid;
    NSDictionary *english = [self zagRuntimeEnglishStrings];
    NSSet *allowed = [self zagGuestVisibleRuntimeStringKeys];
    for (id key in (NSDictionary *)published) {
        id value = published[key];
        if (![key isKindOfClass:NSString.class] || ![allowed containsObject:key] || ![value isKindOfClass:NSString.class]) continue;
        NSString *text = value;
        if (text.length == 0 || text.length > 400) continue;
        if ([text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) continue;
        if (!ZagFormatMatches(english[key], text)) continue;
        valid[key] = text;
    }
    return valid;
}

+ (NSString *)zagRuntimeStringForKey:(NSString *)key {
    if (![key isKindOfClass:NSString.class]) return nil;
    NSString *english = [self zagRuntimeEnglishStrings][key];
    if (!english) return nil;
    if (self.isExtensionProcess) {
        if (!self.isServingIntegratedZagStore) return nil;
        static NSDictionary *published;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSURL *url = ZagRuntimeStringsURL();
            NSDictionary *attrs = url ? [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:nil] : nil;
            id plist = nil;
            if ([attrs.fileType isEqualToString:NSFileTypeRegular] && attrs.fileSize <= 65536) {
                NSData *data = [NSData dataWithContentsOfURL:url];
                if (data) plist = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nil error:nil];
            }
            published = [self zagValidatedRuntimeStrings:plist];
        });
        return published[key] ?: english;
    }
    if (!self.isIntegratedZagStore) return nil;
    NSString *(^translate)(NSString *);
    @synchronized (self) { translate = zagRuntimeTranslator; }
    NSString *translated = translate ? translate(english) : nil;
    return ([translated isKindOfClass:NSString.class] && translated.length && ZagFormatMatches(english, translated)) ? translated : english;
}

+ (BOOL)zagPublishRuntimeStrings {
    if (!self.isIntegratedZagStore) return NO;
    NSMutableDictionary *table = [NSMutableDictionary dictionary];
    for (NSString *key in [self zagGuestVisibleRuntimeStringKeys]) table[key] = [self zagRuntimeStringForKey:key];
    NSURL *url = ZagRuntimeStringsURL();
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:table format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    return url && data && [data writeToURL:url options:NSDataWritingAtomic error:nil];
}

+ (BOOL)prepareIntegratedHostRuntime {
    extern BOOL LCPrepareIntegratedHostRuntime(void);
    return LCPrepareIntegratedHostRuntime();
}

+ (BOOL)launchToGuestAppWithClassicMode:(NSUInteger)classicMode {
    // Classic mode relaunches the containing app with the guest selected, so
    // the guest would execute inside it. The integrated Store holds signing
    // credentials: guests run only in the separately signed LiveProcess.
    if (self.isIntegratedZagStore) {
        NSLog(@"[ZagRuntime] refused classic in-process guest launch in the integrated Store");
        return NO;
    }
    if (!NSUserDefaults.lcMainBundle.bundleIdentifier) return NO;
    void (^completionHandler)(BOOL) = ^(BOOL success) {
        // syscall(SYS_ptrace, PT_DENY_ATTACH, 0, 0, 0);
        __asm__ __volatile__ (
                              "mov x0, #31\n"
                              "mov x16, #26\n"
                              "svc #0x80"
                              );
        raise(SIGKILL);
    };
    
    if (!self.certificatePassword) {
        NSString *urlScheme = nil;
        NSString *tsPath = [NSString stringWithFormat:@"%@/../_TrollStore", NSBundle.mainBundle.bundlePath];
        if (!access(tsPath.UTF8String, F_OK)) {
            urlScheme = @"apple-magnifier://enable-jit?bundle-id=%@";
        }
        
        if(urlScheme) {
            NSURL *launchURL = [NSURL URLWithString:[NSString stringWithFormat:urlScheme, NSBundle.mainBundle.bundleIdentifier]];
            UIApplication *application = [NSClassFromString(@"UIApplication") sharedApplication];
            [application openURL:launchURL options:@{} completionHandler:completionHandler];
            return YES;
        }
    }

    int tries = 2;
    _LSOpenConfiguration *configuration = [[PrivClass(_LSOpenConfiguration) alloc] init];
    if(classicMode) {
        NSMutableDictionary* dict = [NSMutableDictionary new];
        dict[FBSOpenApplicationOptionKeyActivateAsClassic] = @(classicMode);
        configuration.frontBoardOptions = dict;
    }
    LSApplicationWorkspace* workspace = [PrivClass(LSApplicationWorkspace) defaultWorkspace];
    
    for (int i = 0; i < tries; i++) {
        [workspace openApplicationWithBundleIdentifier:NSUserDefaults.lcMainBundle.bundleIdentifier
                                         configuration:configuration
                                     completionHandler:^(BOOL success, NSError* error) {
            completionHandler(success);
        }];
    }
    return YES;
}

+ (BOOL)launchToGuestAppWithURL:(NSURL *)url {
    NSURLComponents* components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if(![components.host isEqualToString:@"livecontainer-launch"]) return NO;

    NSString* launchBundleId = nil;
    NSString* openUrl = nil;
    NSString* containerFolderName = nil;
    for (NSURLQueryItem* queryItem in components.queryItems) {
        if ([queryItem.name isEqualToString:@"bundle-name"]) {
            launchBundleId = queryItem.value;
        } else if ([queryItem.name isEqualToString:@"open-url"]){
            NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:queryItem.value options:0];
            openUrl = [[NSString alloc] initWithData:decodedData encoding:NSUTF8StringEncoding];
        } else if ([queryItem.name isEqualToString:@"container-folder-name"]) {
            containerFolderName = queryItem.value;
        }
    }
    if(launchBundleId) {
        if (openUrl) {
            [lcUserDefaults setObject:openUrl forKey:@"launchAppUrlScheme"];
        }
        
        // Attempt to restart LiveContainer with the selected guest app
        [lcUserDefaults setObject:launchBundleId forKey:@"selected"];
        [lcUserDefaults setObject:containerFolderName forKey:@"selectedContainer"];
        bool isSharedApp = false;
        NSBundle *appBundle = [self findBundleWithBundleId:launchBundleId isSharedAppOut:&isSharedApp];
        NSDictionary *appInfo = [NSDictionary dictionaryWithContentsOfFile:
            [appBundle.bundlePath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
        NSUInteger classicMode = [appInfo[@"classicMode"] boolValue]
            ? [appInfo[@"LCClassicModeCache"][@"defaultClassicMode"] unsignedIntegerValue]
            : 0;
        return [self launchToGuestAppWithClassicMode:classicMode];
    }
    
    return NO;
}

+ (void)setWebPageUrlForNextLaunch:(NSString*) urlString {
    [lcUserDefaults setObject:urlString forKey:@"webPageToOpen"];
}

+ (NSURL*)containerLockPath {
    static dispatch_once_t once;
    static NSURL *infoPath;
    
    dispatch_once(&once, ^{
        infoPath = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveContainer/containerLock.plist"];
    });
    return infoPath;
}

+ (BOOL)isLCSchemeInUse:(NSString*)lc {
    NSURL* infoPath = [self containerLockPath];
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath.path];
    if (!info) {
        return NO;
    }
    
    NSNumber* num57 = info[lc];
    if(![num57 isKindOfClass:NSNumber.class]) {
        return NO;
    }
    
    uint64_t val57 = [num57 longLongValue];
    audit_token_t token;
    token.val[5] = val57 >> 32;
    token.val[7] = val57 & 0xffffffff;
    
    errno = 0;
    csops_audittoken(token.val[5], 0, NULL, 0, &token);
    return errno != ESRCH;
}

+ (NSString*)getContainerUsingLCSchemeWithFolderName:(NSString*)folderName {
    NSURL* infoPath = [self containerLockPath];
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath.path];
    if (!info) {
        return nil;
    }
    
    NSDictionary* appUsageInfo = info[folderName];
    if (!appUsageInfo) {
        return nil;
    }
    uint64_t val57 = [appUsageInfo[@"auditToken57"] longLongValue];
    audit_token_t token;
    token.val[5] = val57 >> 32;
    token.val[7] = val57 & 0xffffffff;
    
    errno = 0;
    csops_audittoken(token.val[5], 0, NULL, 0, &token);
    return errno==ESRCH ? nil : appUsageInfo[@"runningLC"];
}

// lc can be something like livecontainer or livecontainer2.liveprocess, such that one LC can jump to another LC hosting the multitask app when user presses run while it's running
+ (void)setContainerUsingByLC:(NSString*)lc folderName:(NSString*)folderName auditToken:(uint64_t)val57 {
    NSURL* infoPath = [self containerLockPath];
    
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath.path];
    if (!info) {
        info = [NSMutableDictionary new];
    }
    
    if(val57 == 0) {
        audit_token_t token;
        mach_msg_type_number_t size = TASK_AUDIT_TOKEN_COUNT;
        
        kern_return_t kr = task_info(mach_task_self(), TASK_AUDIT_TOKEN, (task_info_t)&token, &size);
        if (kr != KERN_SUCCESS) {
            NSLog(@"Error getting task audit_token");
        }
        val57 = token.val[7] | ((uint64_t)token.val[5] << 32);
    }
    info[folderName] = @{
        @"runningLC": lc,
        @"auditToken57": @(val57)
    };
    
    info[lc] = @(val57);

    [info writeBinToFile:infoPath.path atomically:YES];
}

// move app data to private folder to prevent 0xdead10cc https://forums.developer.apple.com/forums/thread/126438
// This method is here for backward compatability, 0xdead10cc is already resolved.
+ (void)moveSharedAppFolderBack {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *libraryPathUrl = [fm URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask]
        .lastObject;
    NSURL *docPathUrl = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask]
        .lastObject;
    NSURL *appGroupFolder = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveContainer"];
    
    NSError *error;
    NSString *sharedAppDataFolderPath = [libraryPathUrl.path stringByAppendingPathComponent:@"SharedDocuments"];
    if(![fm fileExistsAtPath:sharedAppDataFolderPath]){
        return;
    }
    // move all apps in shared folder back
    NSArray<NSString *> * sharedDataFoldersToMove = [fm contentsOfDirectoryAtPath:sharedAppDataFolderPath error:&error];
    
    // something went wrong with app group
    if(!appGroupFolder && sharedDataFoldersToMove.count > 0) {
        [lcUserDefaults setObject:@"Shared app data is unavailable. Keep the app installed and check the original app group before attempting recovery." forKey:@"error"];
        return;
    }
    
    for(int i = 0; i < [sharedDataFoldersToMove count]; ++i) {
        NSString* destPath = [appGroupFolder.path stringByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@", sharedDataFoldersToMove[i]]];
        if([fm fileExistsAtPath:destPath]) {
            [fm
             moveItemAtPath:[sharedAppDataFolderPath stringByAppendingPathComponent:sharedDataFoldersToMove[i]]
             toPath:[docPathUrl.path stringByAppendingPathComponent:[NSString stringWithFormat:@"FOLDER_EXISTS_AT_APP_GROUP_%@", sharedDataFoldersToMove[i]]]
             error:&error
            ];
            
        } else {
            [fm
             moveItemAtPath:[sharedAppDataFolderPath stringByAppendingPathComponent:sharedDataFoldersToMove[i]]
             toPath:destPath
             error:&error
            ];
        }
    }
    
}

+ (NSBundle*)findBundleWithBundleId:(NSString*)bundleId isSharedAppOut:(bool*)isSharedAppOut {
    NSString *docPath = [NSString stringWithFormat:@"%s/Documents", getenv("LC_HOME_PATH")];
    
    NSURL *appGroupFolder = nil;
    
    NSString *bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", docPath, bundleId];
    NSBundle *appBundle;
    if([NSFileManager.defaultManager fileExistsAtPath:bundlePath]) {
        appBundle = [[NSBundle alloc] initWithPath:bundlePath];
    }

    // not found locally, let's look for the app in shared folder
    if (!appBundle) {
        appGroupFolder = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveContainer"];
        
        bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", appGroupFolder.path, bundleId];
        if([NSFileManager.defaultManager fileExistsAtPath:bundlePath]) {
            appBundle = [[NSBundle alloc] initWithPath:bundlePath];
        }
        if(appBundle) {
            *isSharedAppOut = true;
        }
    } else {
        *isSharedAppOut = false;
    }
    return appBundle;
}

// This method is here for backward compatability, preferences is direcrly saved to app's preference folder.
+ (void)dumpPreferenceToPath:(NSString*)plistLocationTo dataUUID:(NSString*)dataUUID {
    NSFileManager* fm = [[NSFileManager alloc] init];
    NSError* error1;
    
    NSDictionary* preferences = [lcUserDefaults objectForKey:dataUUID];
    if(!preferences) {
        return;
    }
    
    [fm createDirectoryAtPath:plistLocationTo withIntermediateDirectories:YES attributes:@{} error:&error1];
    for(NSString* identifier in preferences) {
        NSDictionary* preference = preferences[identifier];
        NSString *itemPath = [plistLocationTo stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.plist", identifier]];
        if([preference count] == 0) {
            // Attempt to delete the file
            [fm removeItemAtPath:itemPath error:&error1];
            continue;
        }
        [preference writeToFile:itemPath atomically:YES];
    }
    [lcUserDefaults removeObjectForKey:dataUUID];
}

+ (NSString*)findDefaultContainerWithBundleId:(NSString*)bundleId {
    // find app's default container
    NSURL* appGroupFolder = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveContainer"];
    
    NSString* bundleInfoPath = [NSString stringWithFormat:@"%@/Applications/%@/LCAppInfo.plist", appGroupFolder.path, bundleId];
    NSDictionary* infoDict = [NSDictionary dictionaryWithContentsOfFile:bundleInfoPath];
    return infoDict[@"LCDataUUID"];
}

+ (NSArray<NSString*>*)lcUnorderedUrlSchemes {
    NSArray<NSString *> *defaultSchemes = @[@"livecontainer", @"livecontainer2", @"livecontainer3"];
    return defaultSchemes;
}

+ (NSArray<NSString*>*)lcUrlSchemes {
    NSArray<NSString *> *defaultSchemes = [self lcUnorderedUrlSchemes];
    NSSet<NSString *> *allowedSchemes = [NSSet setWithArray:defaultSchemes];
    NSMutableArray<NSString *> *result = [NSMutableArray array];

    id savedValue = [NSUserDefaults.lcSharedDefaults objectForKey:@"LCMultiLaunchPriority"];
    if([savedValue isKindOfClass:NSArray.class]) {
        for(id value in (NSArray *)savedValue) {
            if(![value isKindOfClass:NSString.class]) {
                continue;
            }

            NSString *scheme = [(NSString *)value lowercaseString];
            if(![allowedSchemes containsObject:scheme] || [result containsObject:scheme]) {
                continue;
            }

            [result addObject:scheme];
        }
    }

    for(NSString *scheme in defaultSchemes) {
        if(![result containsObject:scheme]) {
            [result addObject:scheme];
        }
    }

    return result;
}
@end

// MARK: - Runtime launch checkpoints

#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <time.h>
#include <ptrauth.h>
#include <mach/mach.h>

static char lcCheckpointPath[PATH_MAX];
static atomic_int lcCheckpointReady;           // 0 unknown, 1 ready, -1 unavailable
static atomic_llong lcLastCheckpointNanos;
static atomic_llong lcLastMainTickNanos;
static atomic_bool lcLaunchCompleted;
static char lcLastStage[64] = "none";
static mach_port_t lcMainThreadPort;
static pthread_t lcMainPthread;

static long long LCNowNanos(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

NSURL *LCRuntimeCheckpointDirectory(void) {
    NSURL *group = [LCSharedUtils appGroupPath];
    return group ? [group URLByAppendingPathComponent:@"LiveContainer/Diagnostics" isDirectory:YES] : nil;
}

static void LCCheckpointPrepare(void) {
    if (atomic_load(&lcCheckpointReady) != 0) return;
    NSURL *dir = LCRuntimeCheckpointDirectory();
    if (!dir) { atomic_store(&lcCheckpointReady, -1); return; }
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    snprintf(lcCheckpointPath, sizeof(lcCheckpointPath), "%s/lp-%d.log", dir.fileSystemRepresentation, getpid());
    atomic_store(&lcCheckpointReady, 1);
}

// Plain C, no locks and no allocation after preparation: safe to call while
// another thread holds dyld or Objective-C runtime locks, and the line is in
// the file even if the process crashes immediately afterwards.
void LCRuntimeCheckpointC(const char *stage, const char *detail) {
    if (atomic_load(&lcCheckpointReady) != 1) return;
    struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts);
    struct tm tm; gmtime_r(&ts.tv_sec, &tm);
    char line[1024];
    int n = snprintf(line, sizeof(line), "%04d-%02d-%02dT%02d:%02d:%02d.%03ldZ\t%d\t%.63s\t",
                     tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec,
                     ts.tv_nsec / 1000000, getpid(), stage ?: "?");
    if (n < 0) return;
    for (const char *p = detail ?: ""; *p && n < (int)sizeof(line) - 2; p++) {
        line[n++] = (*p == '\n' || *p == '\t' || *p == '\r') ? ' ' : *p;
    }
    line[n++] = '\n';
    int fd = open(lcCheckpointPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    if (fd < 0) return;
    write(fd, line, (size_t)n);
    close(fd);
    if (stage && strcmp(stage, "watchdog-stall") != 0 && strcmp(stage, "main-thread-symbols") != 0) {
        strlcpy(lcLastStage, stage, sizeof(lcLastStage));
        atomic_store(&lcLastCheckpointNanos, LCNowNanos());
    }
}

void LCRuntimeCheckpoint(NSString *stage, NSString *detail) {
    LCCheckpointPrepare();
    LCRuntimeCheckpointC(stage.UTF8String, detail.UTF8String);
}

void LCRuntimeCheckpointLaunchCompleted(void) { atomic_store(&lcLaunchCompleted, true); }

static void *LCSymbolicateSample(void *arg) {
    // May block if the sampled thread holds the dyld lock; the raw sample is
    // already recorded, and this detached thread never holds up anything.
    uintptr_t *frames = arg;
    char out[960]; size_t used = 0; out[0] = 0;
    for (int i = 1; i <= (int)frames[0] && used < sizeof(out) - 80; i++) {
        Dl_info info;
        if (dladdr((void *)frames[i], &info) && info.dli_fname) {
            const char *image = strrchr(info.dli_fname, '/'); image = image ? image + 1 : info.dli_fname;
            used += snprintf(out + used, sizeof(out) - used, "%s%s+0x%lx(%s)", i > 1 ? " < " : "", image,
                             (unsigned long)(frames[i] - (uintptr_t)info.dli_fbase), info.dli_sname ?: "?");
        }
    }
    LCRuntimeCheckpointC("main-thread-symbols", out);
    free(frames);
    return NULL;
}

static void LCSampleMainThread(long long stalledMillis) {
    if (!MACH_PORT_VALID(lcMainThreadPort)) return;
    uintptr_t *frames = calloc(26, sizeof(uintptr_t));
    if (!frames) return;
    pthread_t main = lcMainPthread;
    uintptr_t stackHigh = (uintptr_t)pthread_get_stackaddr_np(main);
    uintptr_t stackLow = stackHigh - pthread_get_stacksize_np(main);
    if (thread_suspend(lcMainThreadPort) != KERN_SUCCESS) { free(frames); return; }
    arm_thread_state64_t state; mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
    int depth = 0;
    if (thread_get_state(lcMainThreadPort, ARM_THREAD_STATE64, (thread_state_t)&state, &count) == KERN_SUCCESS) {
        frames[++depth] = (uintptr_t)ptrauth_strip((void *)arm_thread_state64_get_pc(state), ptrauth_key_function_pointer);
        frames[++depth] = (uintptr_t)ptrauth_strip((void *)arm_thread_state64_get_lr(state), ptrauth_key_return_address);
        uintptr_t fp = (uintptr_t)arm_thread_state64_get_fp(state);
        while (depth < 25 && fp >= stackLow && fp + 16 <= stackHigh && (fp & 0xf) == 0) {
            uintptr_t *frame = (uintptr_t *)fp;
            uintptr_t ret = (uintptr_t)ptrauth_strip((void *)frame[1], ptrauth_key_return_address);
            if (!ret) break;
            frames[++depth] = ret;
            if (frame[0] <= fp) break;
            fp = frame[0];
        }
    }
    thread_resume(lcMainThreadPort);
    frames[0] = (uintptr_t)depth;
    char raw[900]; size_t used = snprintf(raw, sizeof(raw), "no stage completed for %lldms after %s; main thread pcs:",
                                          stalledMillis, lcLastStage);
    for (int i = 1; i <= depth && used < sizeof(raw) - 20; i++) used += snprintf(raw + used, sizeof(raw) - used, " 0x%lx", (unsigned long)frames[i]);
    LCRuntimeCheckpointC("watchdog-stall", raw);
    pthread_t symbolicator;
    if (pthread_create(&symbolicator, NULL, LCSymbolicateSample, frames) == 0) pthread_detach(symbolicator);
    else free(frames);
}

static void *LCCheckpointWatchdog(void *unused) {
    int samples = 0;
    long long nextSampleAfter = 5000;  // ms of stall before the first sample
    long long sampledAtCheckpoint = -1;
    // Bounded: at most 4 samples, and never beyond the first two minutes.
    for (int second = 0; second < 120 && !atomic_load(&lcLaunchCompleted) && samples < 4; second++) {
        sleep(1);
        dispatch_async(dispatch_get_main_queue(), ^{ atomic_store(&lcLastMainTickNanos, LCNowNanos()); });
        long long now = LCNowNanos();
        long long lastStage = atomic_load(&lcLastCheckpointNanos);
        long long lastTick = atomic_load(&lcLastMainTickNanos);
        long long stalled = (now - (lastStage > lastTick ? lastStage : lastTick)) / 1000000;
        if (lastStage != sampledAtCheckpoint) { nextSampleAfter = 5000; }
        if (stalled >= nextSampleAfter) {
            LCSampleMainThread(stalled);
            samples++;
            sampledAtCheckpoint = lastStage;
            nextSampleAfter *= 2;
        }
    }
    return NULL;
}

static void LCCheckpointAtExit(void) { LCRuntimeCheckpointC("process-exit", lcLastStage); }

void LCRuntimeCheckpointStartWatchdog(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LCCheckpointPrepare();
        if (!pthread_main_np()) return;
        lcMainThreadPort = mach_thread_self();
        lcMainPthread = pthread_self();
        atomic_store(&lcLastCheckpointNanos, LCNowNanos());
        atomic_store(&lcLastMainTickNanos, LCNowNanos());
        atexit(LCCheckpointAtExit);
        pthread_t watchdog;
        if (pthread_create(&watchdog, NULL, LCCheckpointWatchdog, NULL) == 0) pthread_detach(watchdog);
    });
}
