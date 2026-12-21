// Included in the original Store process's LCSharedUtils implementation.
// The journal never lives in the guest-writable App Group.
static NSString *const ZagMigrationPendingKey = @"ZagMainProfileMigrationPendingV1";

static NSURL *ZagMigrationJournalURL(void) {
    NSURL *dir = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    return [dir URLByAppendingPathComponent:@"ZagCredentialMigration-v1.plist"];
}
static BOOL ZagMigrationJournalExists(void) {
    NSURL *url = ZagMigrationJournalURL();
    return [NSUserDefaults.standardUserDefaults boolForKey:ZagMigrationPendingKey] ||
        (url && [NSFileManager.defaultManager fileExistsAtPath:url.path]);
}
static NSDictionary *ZagMigrationLoad(void) {
    NSURL *url = ZagMigrationJournalURL();
    NSData *data = url ? [NSData dataWithContentsOfURL:url options:0 error:nil] : nil;
    if (!data || data.length > 131072) return nil;
    id obj = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil];
    return [obj isKindOfClass:NSDictionary.class] ? obj : nil;
}
static BOOL ZagMigrationSave(NSDictionary *journal) {
    NSURL *url = ZagMigrationJournalURL();
    if (!url || ![NSFileManager.defaultManager createDirectoryAtURL:url.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:journal format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!data || ![data writeToURL:url options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:nil] ||
        ![ZagMigrationLoad() isEqual:journal]) return NO;
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:ZagMigrationPendingKey];
    return YES;
}
static BOOL ZagMigrationClear(void) {
    NSURL *url = ZagMigrationJournalURL();
    if (!url) return NO;
    // Clear the flag first: the journal itself remains a gate until removal.
    [NSUserDefaults.standardUserDefaults removeObjectForKey:ZagMigrationPendingKey];
    if (![NSFileManager.defaultManager removeItemAtURL:url error:nil]) {
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:ZagMigrationPendingKey];
        return NO;
    }
    return !ZagMigrationJournalExists();
}
static BOOL ZagMigrationJournalValid(NSDictionary *j, NSString *appID, NSString *vault) {
    return [j[@"appID"] isEqual:appID] && [j[@"vault"] isEqual:vault] &&
        ZagMigrationPlanValid(j[@"plan"]) &&
        [@[@"forward", @"reverse", @"complete", @"reversed"] containsObject:j[@"phase"] ?: @""];
}

// Runs only inside Store scope's dispatch_once, before any wrapper can
// return a usable scope. A partial transaction never enables legacy fallback.
static BOOL ZagMigrationResume(NSString *appID, NSString *vault, NSString *group,
                                OSStatus markerStatus, NSString **reason) {
    NSDictionary *journal = ZagMigrationLoad();
    if (!ZagMigrationJournalValid(journal, appID, vault)) {
        *reason = @"Credential migration journal unavailable. Guest execution remains locked.";
        return NO;
    }
    NSString *phase = journal[@"phase"];
    if (markerStatus == errSecSuccess && [phase isEqual:@"complete"]) {
        // Completed migration; activation marker proves normal routing is safe.
        if (!ZagMigrationClear()) { *reason = @"Credential migration cleanup needs a restart."; return NO; }
        return YES;
    }
    if (markerStatus != errSecItemNotFound || [NSUserDefaults.standardUserDefaults boolForKey:@"ZagMainProfileVaultActivated"]) {
        *reason = @"Credential migration cannot proceed with ambiguous vault activation state.";
        return NO;
    }
    NSDictionary *plan = journal[@"plan"];
    NSMutableDictionary *next = journal.mutableCopy;
    if ([phase isEqual:@"reversed"]) {
        NSDictionary *source = ZagMigrationSnapshot(appID, reason), *dest = ZagMigrationSnapshot(vault, reason);
        if (![source isEqual:plan] || !dest || dest.count || !ZagMigrationClear()) return NO;
        *reason = @"Migration was reversed; restart Zag Store to use its original credentials.";
        return NO;
    }
    if ([phase isEqual:@"forward"] || [phase isEqual:@"complete"]) {
        NSDictionary *old = ZagMigrationSnapshot(appID, reason), *dest = ZagMigrationSnapshot(vault, reason);
        if ([phase isEqual:@"forward"] && dest && dest.count == 0 && ![old isEqual:plan]) {
            if (ZagMigrationClear()) *reason = @"Credential inventory changed before migration. Restart and approve the new inventory.";
            return NO;
        }
        // Never touch the provider App Group; if it is non-empty or unknown, stop.
        if (ZagSharedKeychainState(group, group) != 0) {
            *reason = @"Provider App Group Keychain is not verified empty; migration paused.";
            return NO;
        }
        if (ZagMigrationTransfer(appID, vault, plan, reason) &&
            ZagSharedKeychainState(appID, group) == 0) {
            next[@"phase"] = @"complete";
            if (ZagMigrationSave(next)) return YES; // existing activation marker then created, no gate override
            *reason = @"Migration journal completion could not be recorded. Restart to resume.";
            return NO;
        }
        // The original plan remains authoritative. Reverse only if inventories
        // still match it; otherwise preserve both groups and keep credentials locked.
        next[@"phase"] = @"reverse";
        NSString *forwardReason = *reason ?: @"Migration verification failed.";
        if (!ZagMigrationSave(next)) { *reason = @"Migration recovery journal could not be saved."; return NO; }
        *reason = forwardReason;
    }
    NSString *failure = *reason ?: @"Migration interrupted.";
    if (!ZagMigrationTransfer(vault, appID, plan, reason)) return NO;
    next[@"phase"] = @"reversed";
    if (!ZagMigrationSave(next) || !ZagMigrationClear()) {
        *reason = @"Original location restored; restart to finish recovery.";
        return NO;
    }
    *reason = [failure stringByAppendingString:@" Original location restored. Restart Zag Store."];
    return NO;
}
