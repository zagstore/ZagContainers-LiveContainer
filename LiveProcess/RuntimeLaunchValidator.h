#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL LCValidateRuntimeLaunchInfo(id value);
/// The same checks as LCValidateRuntimeLaunchInfo; returns nil when the launch
/// info is valid, otherwise names the first failing field and rule. The reason
/// never includes field values.
NSString * _Nullable LCRuntimeLaunchInfoRejection(id value);
/// Names of the legacy signing keys present in the shared suite (never values).
NSArray<NSString *> *LCSharedSigningMaterialKeysPresent(NSUserDefaults * _Nullable sharedDefaults);

typedef NSURL * _Nullable (^LCRuntimeBookmarkResolver)(NSData *bookmark, NSError **error);
typedef BOOL (^LCRuntimeBookmarkAccessStarter)(NSURL *url);
typedef void (^LCRuntimeBookmarkAccessStopper)(NSURL *url);

/// Resolves and retains every launch bookmark. On failure it releases all
/// previously opened scopes and clears the output array.
BOOL LCResolveRuntimeBookmarks(NSArray *bookmarks,
                               NSMutableArray<NSURL *> *resolved,
                               LCRuntimeBookmarkResolver resolver,
                               LCRuntimeBookmarkAccessStarter startAccessing,
                               LCRuntimeBookmarkAccessStopper stopAccessing,
                               NSError **error);

/// Fail closed if legacy signing material remains in the runtime-shared suite.
BOOL LCSharedSigningMaterialIsAbsent(NSUserDefaults * _Nullable sharedDefaults);

NS_ASSUME_NONNULL_END
