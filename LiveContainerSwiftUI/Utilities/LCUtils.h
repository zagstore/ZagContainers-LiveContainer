#import <Foundation/Foundation.h>
#import "../../LiveContainer/LCMachOUtils.h"
#import "../../LiveContainer/utils.h"
@import UIKit;

typedef NS_ENUM(NSInteger, LCStoreKind){
    LCStoreKindSideStore = 0,
    LCStoreKindAltStore = 1,
    LCStoreKindADP = 2,
    LCStoreKindUnknown = -1
};

int dyld_get_program_sdk_version(void);
uint32_t dyld_get_sdk_version(const struct mach_header* mh);

@interface PKZipArchiver : NSObject

- (NSData *)zippedDataForURL:(NSURL *)url;

@end

@interface UIDevice(private)
@property(readonly) NSString* buildVersion;
@end

@interface LCUtils : NSObject

+ (void)validateJITLessSetupWithCompletionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
+ (NSURL *)archiveIPAWithBundleName:(NSString*)newBundleName includingExtraInfoDict:(NSDictionary *)extraInfoDict error:(NSError **)error;
+ (NSData *)certificateData;
+ (void)launchMultitaskGuestApp:(NSString *)displayName completionHandler:(void (^)(NSNumber *pid, NSError *error))completionHandler API_AVAILABLE(ios(16.0));
+ (void)launchIntegratedGuest:(NSString *)displayName bundleId:(NSString *)bundleId dataUUID:(NSString *)dataUUID
                    launchURL:(nullable NSString *)launchURL completionHandler:(void (^)(NSNumber *pid, NSError *error))completionHandler
                    NS_SWIFT_NAME(launchIntegratedGuest(_:bundleID:profileID:launchURL:completionHandler:)) API_AVAILABLE(ios(16.0));


+ (NSProgress *)signAppBundleWithURL:(NSURL *)path completionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
+ (NSProgress *)signFilesWithURLs:(NSArray<NSURL*>*)urls completionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
+ (NSString*)getCertTeamIdWithKeyData:(NSData*)keyData password:(NSString*)password;
+ (void)validateCertificateWithCompletionHandler:(void(^)(int status, NSDate *expirationDate, NSString *organizationalUnitName, NSString *error))completionHandler;

+ (BOOL)isTXMScriptRequired;
+ (NSString *)base64EncodedUniversalJITScript;

+ (BOOL)isAppGroupAltStoreLike;
+ (LCStoreKind)store;
+ (NSString *)appUrlScheme;
+ (NSString *)storeInstallURLScheme;
+ (NSString *)getVersionInfo;
+ (NSString *)liveProcessBundleIdentifier;
+ (NSData*)bookmarkForURL:(NSURL*) url;
@end

@interface NSUserDefaults(LiveContainer)
+ (bool)sideStoreExist;
@end

typedef NS_ENUM(NSInteger, GeneratedIconStyle){
    Original = -1,
    Light = 0,
    Dark = 1
};

@interface UIImage(LiveContainer)
+ (instancetype)generateIconForBundleURL:(NSURL*)url style:(GeneratedIconStyle)style hasBorder:(BOOL)hasBorder;
@end
BOOL saveCGImage(CGImageRef image, NSURL *url);
CGImageRef loadCGImageFromURL(NSURL *url);
NSNumber *LCGetDefaultClassicMode(NSURL *appURL);

/// Launch attempt report for the integrated Store. Combines the Store's own
/// launch events with LiveProcess's checkpoint file for the attempt's pid,
/// decides the outcome, and keeps a copy in Documents/ZagRuntimeDiagnostics
/// (visible in the Files app). Report text never includes credentials.
@interface LCLaunchDiagnostics : NSObject
+ (void)beginAttemptForBundle:(NSString *)bundle container:(nullable NSString *)container;
+ (void)record:(NSString *)stage detail:(nullable NSString *)detail;
+ (void)setLiveProcessPID:(pid_t)pid;
+ (nullable NSUUID *)currentAttemptID;
+ (BOOL)isCurrentAttempt:(nullable NSUUID *)attempt;
+ (void)record:(NSString *)stage detail:(nullable NSString *)detail attempt:(nullable NSUUID *)attempt;
+ (void)finishWithOutcome:(NSString *)outcome attempt:(nullable NSUUID *)attempt;
+ (void)setLiveProcessPID:(pid_t)pid attempt:(nullable NSUUID *)attempt;
/// Text that came from LiveProcess (guest code runs there): non-strings give
/// nil; control, format and bidi characters become spaces; at most `limit`.
+ (nullable NSString *)cleanedGuestText:(nullable id)text limit:(NSUInteger)limit;
/// An error from LiveProcess, rebuilt with only a cleaned description.
+ (NSError *)cleanedGuestError:(nullable NSError *)error;
/// Every report (saved, shown or copied) passes through this: key and
/// certificate blocks, secret-named values, bearer and JSON web tokens, and
/// long encoded data runs are replaced. Reports never carry such material by
/// design; this also covers text that guest code wrote into its checkpoints.
+ (NSString *)redactedReportText:(NSString *)text;
/// "running", "ended" or "never started".
+ (NSString *)liveProcessState;
/// The newest LiveProcess stage name, or nil if it has recorded none.
+ (nullable NSString *)lastLiveProcessStage;
+ (BOOL)guestLaunchCompleted;
/// Bytes `os_proc_available_memory()` reported inside LiveProcess `pid`
/// before guest code ran (its first "memory" checkpoint), or -1 if none.
+ (long long)initialAvailableMemoryForPID:(pid_t)pid;
/// Records the final outcome once and saves the report. An "incomplete" or
/// "presented" outcome can still be replaced by a later result.
+ (void)finishWithOutcome:(NSString *)outcome;
/// Stage 3: the person looking at the screen confirms whether the guest is
/// visible and responds. Only this produces a functional success outcome.
+ (void)recordVisualConfirmation:(BOOL)visibleAndResponding;
+ (NSString *)currentReport;
+ (nullable NSURL *)reportsDirectory;
/// Laboratory builds (set by the Store, never in production): stage names and
/// pids in the launch status, the presentation-check alert, and reports in the
/// Files-visible Documents folder. Production: plain wording, no presentation
/// alert, reports in Library/Application Support.
+ (BOOL)laboratoryPresentation;
+ (void)setLaboratoryPresentation:(BOOL)laboratory;
@end
