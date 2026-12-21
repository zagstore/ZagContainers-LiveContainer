@import Foundation;

@interface LCSharedUtils : NSObject
+ (NSString*) teamIdentifier;
+ (NSString *)appGroupID;
+ (NSURL*) appGroupPath;
+ (NSString *)certificatePassword;
+ (BOOL)isIntegratedZagStore;
/// Integrated Store only: initialises the host-side runtime state that
/// LiveContainerMain sets in a standalone host. Never runs guest code.
+ (BOOL)prepareIntegratedHostRuntime;

// MARK: Sealed guest bundles (integrated Zag Store)
/// LiveProcess only: true when the containing app is the integrated Store
/// (read from the containing app's signed Info.plist, never from a request).
+ (BOOL)isServingIntegratedZagStore;
/// Identity of this process captured at image load, before any guest bundle
/// replaces NSBundle.mainBundle. Use these, never the live main bundle, for
/// security decisions.
+ (BOOL)isExtensionProcess;
+ (NSString *)originalProcessBundleIdentifier;
/// `<runtime App Group>/LiveContainer/Applications`, or nil unless the
/// entitled Zag runtime group is available. Never falls back to another
/// group or to private storage.
+ (NSURL *)zagRuntimeGuestBundleRoot;
/// Store credential query scope for the signed main-profile compatibility lane.
+ (NSString * _Nullable)zagStoreCredentialScope;
+ (BOOL)zagMainProfileCredentialBoundaryReady;
+ (BOOL)zagDevelopmentSigningEnabled;
+ (BOOL)zagContainersHostAllowed;
+ (NSString * _Nonnull)zagMainProfileCredentialBoundaryDiagnostic;
+ (NSDictionary<NSString *, id> * _Nonnull)zagMainProfileMigrationPreview;
+ (NSString * _Nonnull)zagAuthorizeMainProfileMigration:(NSDictionary<NSString *, id> * _Nonnull)preview;

/// See ZagGuestBundleSeal.h. Nil with `reason` on any refusal.
+ (NSDictionary *)zagGuestBundleInventoryAtPath:(NSString *)path reason:(NSString **)reason;
+ (NSString *)zagGuestBundleDigestWithFiles:(NSDictionary<NSString *, NSString *> *)files directories:(NSArray<NSString *> *)directories;
+ (NSString *)zagGuestBundleRecordMismatchForFiles:(NSDictionary<NSString *, NSString *> *)files recorded:(NSDictionary<NSString *, NSString *> *)recorded;
/// Store process only: the verified digest for the next launch of `bundle`.
/// Kept in memory, consumed once, expires after 120 seconds.
+ (void)zagSetPreparedGuestDigest:(NSString *)digest forBundle:(NSString *)bundle;
+ (NSString *)zagTakePreparedGuestDigestForBundle:(NSString *)bundle;
/// Store process only: LiveProcess instances this Store started, kept in the
/// Store's private defaults (never the shared group). Dead ones are pruned.
+ (void)zagRegisterRunningGuestPID:(int)pid bundle:(NSString *)bundle;
+ (NSDictionary<NSString *, NSString *> *)zagRunningGuests;
// Zag Containers wording for the runtime's user-facing strings (lc.* keys and
// a few former hard-coded texts). Nil outside the integrated Zag Store and its
// LiveProcess, so standalone LiveContainer keeps its own strings.
+ (NSString *)zagRuntimeStringForKey:(NSString *)key;
// Store: translate the English wording through Zag Store's translation system.
+ (void)zagSetRuntimeStringTranslator:(NSString * (^)(NSString *english))translator;
// Store: publish the guest-visible strings, translated, for LiveProcess.
+ (BOOL)zagPublishRuntimeStrings;
+ (NSDictionary<NSString *, NSString *> *)zagRuntimeEnglishStrings;
+ (NSSet<NSString *> *)zagGuestVisibleRuntimeStringKeys;
// LiveProcess: validates a published table; exposed for tests.
+ (NSDictionary<NSString *, NSString *> *)zagValidatedRuntimeStrings:(id)published;
+ (BOOL)launchToGuestAppWithClassicMode:(NSUInteger)classicMode;
+ (BOOL)launchToGuestAppWithURL:(NSURL *)url;
+ (void)setWebPageUrlForNextLaunch:(NSString*)urlString;
+ (BOOL)isLCSchemeInUse:(NSString*)lc;
+ (NSString*)getContainerUsingLCSchemeWithFolderName:(NSString*)folderName;
+ (void)setContainerUsingByLC:(NSString*)lc folderName:(NSString*)folderName auditToken:(uint64_t)val57;
+ (void)moveSharedAppFolderBack;
+ (NSBundle*)findBundleWithBundleId:(NSString*)bundleId isSharedAppOut:(bool*)isSharedAppOut;
+ (void)dumpPreferenceToPath:(NSString*)plistLocationTo dataUUID:(NSString*)dataUUID;
+ (NSString*)findDefaultContainerWithBundleId:(NSString*)bundleId;
+ (NSArray<NSString*>*)lcUnorderedUrlSchemes;
+ (NSArray<NSString*>*)lcUrlSchemes;
@end

// MARK: Runtime launch checkpoints
// Every LiveProcess launch appends timestamped stage records to
// <runtime App Group>/LiveContainer/Diagnostics/lp-<pid>.log, one line each:
//   <UTC ISO 8601 ms>\t<pid>\t<stage>\t<detail>
// Records name stages and failing checks only: never credentials, file
// contents or guest data. The containing Store reads them for its launch
// report and treats them strictly as bounded display text.
#ifdef __cplusplus
extern "C" {
#endif
void LCRuntimeCheckpointC(const char *stage, const char *detail);
void LCRuntimeCheckpoint(NSString *stage, NSString *detail);
/// Starts the stall watchdog (LiveProcess main thread only, once).
void LCRuntimeCheckpointStartWatchdog(void);
/// Marks the launch complete: the watchdog stops sampling.
void LCRuntimeCheckpointLaunchCompleted(void);
NSURL *LCRuntimeCheckpointDirectory(void);
#ifdef __cplusplus
}
#endif
