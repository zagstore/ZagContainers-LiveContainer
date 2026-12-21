// SPDX-License-Identifier: AGPL-3.0-or-later
// Integrity seal for guest bundles published to the runtime App Group.
// Shared by the Store (which publishes and verifies the launch copy) and
// LiveProcess (which re-verifies it immediately before loading the guest).
#import <Foundation/Foundation.h>

/// Settings file the Store owns inside each bundle. It is not part of the
/// signed package and is compared separately (it is included in the digest).
extern NSString *const ZagGuestSettingsFile;

/// Walks `root` without following links. Returns nil (and `reason`) if the
/// tree contains a symbolic link or special file, an unreadable entry, a file
/// that changed while it was read, an unsafe name or exceeds the size limits.
/// Keys: "files" (relative path -> lowercase SHA-256), "directories" (sorted
/// relative paths) and "digest" (canonical SHA-256 of both).
NSDictionary *ZagGuestBundleInventory(NSString *root, NSString **reason);

/// Canonical digest of a file map and directory list (format v1).
NSString *ZagGuestBundleDigest(NSDictionary<NSString *, NSString *> *files, NSArray<NSString *> *directories);

/// True for 64 lowercase hex characters.
BOOL ZagIsGuestBundleDigest(id value);

/// Compares an installed bundle's files with its private install record.
/// Every recorded file must be present with the recorded hash and no other
/// file may exist except ZagGuestSettingsFile. Returns nil or the reason.
NSString *ZagGuestBundleRecordMismatch(NSDictionary<NSString *, NSString *> *files, NSDictionary<NSString *, NSString *> *recorded);
