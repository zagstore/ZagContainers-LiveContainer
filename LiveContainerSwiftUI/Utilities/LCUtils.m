#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
@import Darwin;
@import MachO;
@import UIKit;
@import UniformTypeIdentifiers;
@import Security;
#import <IOKit/IOKitLib.h>

#import "LCUtils.h"
#import "../../LiveContainer/LCSharedUtils.h"
#import "LCAppInfo.h"
#import "../MultitaskSupport/DecoratedAppSceneViewController.h"
#import "../codesign/CodeSigner.h"
#import "LiveContainerSwiftUI-Swift.h"

// make SFSafariView happy and open data: URLs
@implementation NSURL(hack)
- (BOOL)safari_isHTTPFamilyURL {
    // Screw it, Apple
    return YES;
}
@end

@implementation LCUtils
#pragma mark Certificate & password

+ (NSData *)certificateData {
    if (LCSharedUtils.isIntegratedZagStore) return nil;
    return [NSUserDefaults.standardUserDefaults objectForKey:@"LCCertificateData"];
}


+ (void)setCertificatePassword:(NSString *)certPassword {
    if (LCSharedUtils.isIntegratedZagStore) return;
    [NSUserDefaults.standardUserDefaults setObject:certPassword forKey:@"LCCertificatePassword"];
}


#pragma mark Multitasking
+ (NSString *)liveProcessBundleIdentifier {
    // first check if we have LiveProcess extension in our own bundle
    NSBundle *liveProcessBundle = [NSBundle bundleWithPath:[NSBundle.mainBundle.builtInPlugInsPath stringByAppendingPathComponent:@"LiveProcess.appex"]];
    if(liveProcessBundle) {
        return liveProcessBundle.bundleIdentifier;
    }
    
    // in LC2, attempt to guess LC1's LiveProcess extension
    NSString *bundleID = [[@"com.kdt.livecontainer" stringByAppendingPathExtension:LCSharedUtils.teamIdentifier]
                          stringByAppendingPathExtension:@"LiveProcess"];
    if([NSExtension extensionWithIdentifier:bundleID error:nil]) {
        return bundleID;
    }
    
    return nil;
}

+ (void)launchMultitaskGuestApp:(NSString *)displayName completionHandler:(void (^)(NSNumber *pid, NSError *error))completionHandler {
    if (LCSharedUtils.isIntegratedZagStore) {
        if (completionHandler) completionHandler(nil, [NSError errorWithDomain:@"LiveProcess" code:2
            userInfo:@{NSLocalizedDescriptionKey:@"An explicit guest launch selection is required."}]);
        return;
    }
    if(!self.liveProcessBundleIdentifier) {
        NSError *error = [NSError errorWithDomain:displayName code:2 userInfo:@{NSLocalizedDescriptionKey: [LCSharedUtils zagRuntimeStringForKey:@"zag.runtime.extensionMissing"] ?: @"LiveProcess extension not found. Please reinstall LiveContainer and select Keep Extensions"}];
        [LCLaunchDiagnostics record:@"launcher-failed" detail:@"LiveProcess extension not found"];
        if (completionHandler) completionHandler(nil, error);
        return;
    }
    
    NSUserDefaults *lcUserDefaults = NSUserDefaults.standardUserDefaults;
    NSString* bundleId = [lcUserDefaults stringForKey:@"selected"];
    NSString* dataUUID = [lcUserDefaults stringForKey:@"selectedContainer"];
    
    [lcUserDefaults removeObjectForKey:@"selected"];
    [lcUserDefaults removeObjectForKey:@"selectedContainer"];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        if (@available(iOS 16.1, *)) {
            if(UIApplication.sharedApplication.supportsMultipleScenes && [NSUserDefaults.lcSharedDefaults integerForKey:@"LCMultitaskMode"] == 1) {
                [LCLaunchDiagnostics record:@"launcher-window" detail:@"native multitask window"];
                [MultitaskWindowManager openAppWindowWithDisplayName:displayName dataUUID:dataUUID bundleId:bundleId pidCallback:completionHandler];
                MultitaskDockManager *dock = [MultitaskDockManager shared];
                [dock addRunningApp:displayName appUUID:dataUUID view:nil];
                return;
            }
        }
        
        UIViewController *rootVC = ((UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject).keyWindow.rootViewController;
        if (@available(iOS 16.0, *)) {
            // Integrated Zag Store: the root of the window that actually shows the Store.
            if (LCSharedUtils.isIntegratedZagStore) rootVC = [MultitaskDockManager activeKeyWindow].rootViewController ?: rootVC;
        }
        [LCLaunchDiagnostics record:@"launcher-window" detail:[NSString stringWithFormat:@"decorated window over %@; selected %@, container %@",
            rootVC ? NSStringFromClass(rootVC.class) : @"no root view controller", bundleId ?: @"none", dataUUID ?: @"none"]];
        DecoratedAppSceneViewController *launcherView = [[DecoratedAppSceneViewController alloc] initWindowName:displayName bundleId:bundleId dataUUID:dataUUID rootVC:rootVC];
        // Wire PID callback
        launcherView.pidAvailableHandler = completionHandler;
        launcherView.view.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin;
        launcherView.view.center = rootVC.view.center;
    });
}

// Integrated launches carry an immutable selection through to the request.
+ (void)launchIntegratedGuest:(NSString *)displayName bundleId:(NSString *)bundleId dataUUID:(NSString *)dataUUID
                    launchURL:(NSString *)launchURL completionHandler:(void (^)(NSNumber *pid, NSError *error))completionHandler {
    if (!LCSharedUtils.isIntegratedZagStore || !self.liveProcessBundleIdentifier ||
        !bundleId.length || !dataUUID.length || ![[NSUUID alloc] initWithUUIDString:dataUUID]) {
        if (completionHandler) completionHandler(nil, [NSError errorWithDomain:@"LiveProcess" code:2
            userInfo:@{NSLocalizedDescriptionKey:@"The guest launch selection is unavailable."}]);
        return;
    }
    NSString *name = [displayName copy], *bundle = [bundleId copy], *profile = [dataUUID copy], *url = [launchURL copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (@available(iOS 16.0, *)) {
            UIViewController *rootVC = [MultitaskDockManager activeKeyWindow].rootViewController;
            if (!rootVC || !LCSharedUtils.zagContainersHostAllowed) {
                if (completionHandler) completionHandler(nil, [NSError errorWithDomain:@"LiveProcess" code:2
                    userInfo:@{NSLocalizedDescriptionKey:@"Containers is not ready to open this app."}]);
                return;
            }
            [LCLaunchDiagnostics record:@"launcher-window" detail:@"integrated decorated window"];
            DecoratedAppSceneViewController *launcher = [[DecoratedAppSceneViewController alloc]
                initWindowName:name bundleId:bundle dataUUID:profile rootVC:rootVC launchURL:url];
            if (!launcher) {
                if (completionHandler) completionHandler(nil, [NSError errorWithDomain:@"LiveProcess" code:2
                    userInfo:@{NSLocalizedDescriptionKey:@"The guest window could not be created."}]);
                return;
            }
            launcher.pidAvailableHandler = completionHandler;
            // Do not overwrite the safe-area geometry calculated by the window.
            launcher.view.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleLeftMargin |
                UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin;
        } else if (completionHandler) {
            completionHandler(nil, [NSError errorWithDomain:@"LiveProcess" code:2 userInfo:nil]);
        }
    });
}

#pragma mark Code signing


+ (NSURL *)storeBundlePath {
    if ([self store] == LCStoreKindSideStore) {
        return [LCSharedUtils.appGroupPath URLByAppendingPathComponent:@"Apps/com.SideStore.SideStore/App.app"];
    } else {
        return [LCSharedUtils.appGroupPath URLByAppendingPathComponent:@"Apps/com.rileytestut.AltStore/App.app"];
    }
}

+ (NSString *)storeInstallURLScheme {
    if ([self store] == LCStoreKindSideStore) {
        return @"sidestore://install?url=%@";
    } else {
        return @"altstore://install?url=%@";
    }
}

+ (NSProgress *)signAppBundleWithURL:(NSURL *)url completionHandler:(void (^)(BOOL success, NSError *error))completionHandler {
    return [SecuritySigner signWithAppURL:url key:self.certificateData pass:LCSharedUtils.certificatePassword completionHandler:completionHandler];
}

+ (NSProgress *)signFilesWithURLs:(NSArray<NSURL *> *)urls completionHandler:(void (^)(BOOL success, NSError *error))completionHandler {
    return [SecuritySigner signWithFileURLs:urls key:self.certificateData pass:LCSharedUtils.certificatePassword completionHandler:completionHandler];
}

+ (NSString *)getCertTeamIdWithKeyData:(NSData *)keyData password:(NSString *)password {
    return [LCCertWrapper certificateWithPKCS12Data:keyData password:password error:nil].organizationalUnit;
}

+ (void)validateCertificateWithCompletionHandler:(void (^)(int status, NSDate *expirationDate, NSString *organizationalUnitName, NSString *error))completionHandler {
    NSData *data = self.certificateData;
    NSString *password = LCSharedUtils.certificatePassword;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error;
        LCCertWrapper *certificate = [LCCertWrapper certificateWithPKCS12Data:data password:password error:&error];
        BOOL valid = certificate && [certificate checkValidityWithError:&error];
        int status = valid ? 0 : (error.code == errSecCertificateRevoked ? 1 : 2);
        NSDate *expirationDate = certificate.notValidAfter;
        NSString *teamId = certificate.organizationalUnit;
        dispatch_async(dispatch_get_main_queue(), ^{
            completionHandler(status, expirationDate, teamId, status == 2 ? error.localizedDescription : nil);
        });
    });
}

#pragma mark JIT

+ (BOOL)isTXMScriptRequired {
    if (@available(iOS 19.0, *)) {
        // https://github.com/opa334/Dopamine/commit/e8438b4a64ead3997d2c70a575431cb1b4070fb9
        io_registry_entry_t memory_map = IORegistryEntryFromPath(0, "IODeviceTree:/chosen/memory-map");
        if (memory_map == IO_OBJECT_NULL)
            return NO;
        NSArray *keys = (__bridge NSArray *)IORegistryEntryCreateCFProperty(memory_map, CFSTR(kIORegistryEntryPropertyKeysKey), 0, 0);
        IOObjectRelease(memory_map);
        return keys && [keys containsObject:@"TXM"];
    }
    return NO;
}

+ (NSString *)base64EncodedUniversalJITScript {
    static dispatch_once_t onceToken;
    static NSString *script;
    dispatch_once(&onceToken, ^{
        NSData *data = [NSData dataWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"universal" ofType:@"js"]];
        script = [data base64EncodedStringWithOptions:0];
    });
    return script;
}

#pragma mark Setup

+ (LCStoreKind) store {
    static LCStoreKind ans;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // use uttype to accurately detect store
        if([UTType typeWithIdentifier:[NSString stringWithFormat:@"io.sidestore.Installed.%@", NSBundle.mainBundle.bundleIdentifier]]) {
            ans = LCStoreKindSideStore;
        } else if ([UTType typeWithIdentifier:[NSString stringWithFormat:@"io.altstore.Installed.%@", NSBundle.mainBundle.bundleIdentifier]]) {
            ans = LCStoreKindAltStore;
        } else {
            ans = LCStoreKindUnknown;
        }
        
        if(ans != LCStoreKindUnknown) {
            return;
        }
        
        if([[LCSharedUtils appGroupID] containsString:@"AltStore"] && ![[LCSharedUtils appGroupID] isEqualToString:@"group.com.rileytestut.AltStore"]) {
            ans = LCStoreKindAltStore;
        } else if ([[LCSharedUtils appGroupID] containsString:@"SideStore"] && ![[LCSharedUtils appGroupID] isEqualToString:@"group.com.SideStore.SideStore"]) {
            ans = LCStoreKindSideStore;
        } else if (![[LCSharedUtils appGroupID] containsString:@"Unknown"] ) {
            ans = LCStoreKindADP;
        } else {
            ans = LCStoreKindUnknown;
        }
    });
    return ans;
}

+ (NSString *)appUrlScheme {
    return NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"][0][@"CFBundleURLSchemes"][0];
}

+ (BOOL)isAppGroupAltStoreLike {
    return [LCSharedUtils.appGroupID containsString:@"SideStore"] || [LCSharedUtils.appGroupID containsString:@"AltStore"];
}

+ (void)changeMainExecutableTo:(NSString *)exec error:(NSError **)error {
    NSURL *infoPath = [LCSharedUtils.appGroupPath URLByAppendingPathComponent:@"Apps/com.kdt.livecontainer/App.app/Info.plist"];
    NSMutableDictionary *infoDict = [NSMutableDictionary dictionaryWithContentsOfURL:infoPath];
    if (!infoDict) return;

    infoDict[@"CFBundleExecutable"] = exec;
    [infoDict writeToURL:infoPath error:error];
}

+ (void)validateJITLessSetupWithCompletionHandler:(void (^)(BOOL success, NSError *error))completionHandler {
    // Verify that the certificate is usable
    // Create a test app bundle
    NSString *path = NSTemporaryDirectory();
    [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *tmpLibPath = [path stringByAppendingPathComponent:@"TestJITLess.dylib"];
    [NSFileManager.defaultManager copyItemAtPath:[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/TestJITLess.dylib"] toPath:tmpLibPath error:nil];

    dispatch_semaphore_t sema = dispatch_semaphore_create(0);
    __block bool signSuccess = false;
    __block NSError* signError = nil;
    
    // Sign the test app bundle

    [LCUtils signFilesWithURLs:@[[NSURL fileURLWithPath:tmpLibPath]]
                  completionHandler:^(BOOL success, NSError *_Nullable error) {
        signSuccess = success;
        signError = error;
        dispatch_semaphore_signal(sema);
    }];

    dispatch_semaphore_wait(sema, DISPATCH_TIME_FOREVER);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        if(!signSuccess) {
            completionHandler(NO, signError);
        } else if (checkCodeSignature([tmpLibPath UTF8String])) {
            completionHandler(YES, signError);
        } else {
            completionHandler(NO, [NSError errorWithDomain:NSBundle.mainBundle.bundleIdentifier code:2 userInfo:@{NSLocalizedDescriptionKey: @"lc.signer.latestCertificateInvalidErr"}]);
        }
        [NSFileManager.defaultManager removeItemAtPath:tmpLibPath error:nil];
    });
}

+ (NSURL *)archiveIPAWithBundleName:(NSString*)newBundleName includingExtraInfoDict:(NSDictionary *)extraInfoDict error:(NSError **)error {
    if (*error) return nil;

    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *bundlePath = NSBundle.mainBundle.bundleURL;

    NSURL *tmpPath = manager.temporaryDirectory;

    NSURL *tmpPayloadPath = [tmpPath URLByAppendingPathComponent:@"LiveContainer2/Payload"];
    [manager removeItemAtURL:tmpPayloadPath error:nil];
    [manager createDirectoryAtURL:tmpPayloadPath withIntermediateDirectories:YES attributes:nil error:error];
    if (*error) return nil;
    
    NSURL *tmpIPAPath = [tmpPath URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.ipa", newBundleName]];
    

    [manager copyItemAtURL:bundlePath toURL:[tmpPayloadPath URLByAppendingPathComponent:@"App.app"] error:error];
    if (*error) return nil;
    
    NSURL *infoPath = [tmpPayloadPath URLByAppendingPathComponent:@"App.app/Info.plist"];
    NSMutableDictionary *infoDict = [NSMutableDictionary dictionaryWithContentsOfURL:infoPath];
    if (!infoDict) return nil;

    infoDict[@"CFBundleDisplayName"] = newBundleName;
    infoDict[@"CFBundleName"] = newBundleName;
    infoDict[@"CFBundleIdentifier"] = [NSString stringWithFormat:@"com.kdt.%@", newBundleName];
    infoDict[@"CFBundleURLTypes"][0][@"CFBundleURLSchemes"][0] = [newBundleName lowercaseString];
    while([infoDict[@"CFBundleURLTypes"] count] > 1) {
        [infoDict[@"CFBundleURLTypes"] removeLastObject];
    }
    [infoDict removeObjectForKey:@"UTExportedTypeDeclarations"];
    infoDict[@"CFBundleIconName"] = @"AppIconGrey";
    if (infoDict[@"CFBundleIcons"][@"CFBundlePrimaryIcon"][@"CFBundleIconName"]) {
        infoDict[@"CFBundleIcons"][@"CFBundlePrimaryIcon"][@"CFBundleIconName"] = @"AppIconGrey";
    }
    infoDict[@"CFBundleIcons"][@"CFBundlePrimaryIcon"][@"CFBundleIconFiles"][0] = @"AppIconGrey60x60";
    
    if (infoDict[@"CFBundleIcons~ipad"][@"CFBundlePrimaryIcon"][@"CFBundleIconName"]) {
        infoDict[@"CFBundleIcons~ipad"][@"CFBundlePrimaryIcon"][@"CFBundleIconName"] = @"AppIconGrey";
    }
    infoDict[@"CFBundleIcons~ipad"][@"CFBundlePrimaryIcon"][@"CFBundleIconFiles"][0] = @"AppIconGrey60x60";
    infoDict[@"CFBundleIcons~ipad"][@"CFBundlePrimaryIcon"][@"CFBundleIconFiles"][1] = @"AppIconGrey76x76";
    [infoDict addEntriesFromDictionary:extraInfoDict];
    
    // reset a executable name so they don't look the same on the log
    NSURL* appBundlePath = [tmpPayloadPath URLByAppendingPathComponent:@"App.app"];
    
    NSURL* execFromPath = [appBundlePath URLByAppendingPathComponent:infoDict[@"CFBundleExecutable"]];
    infoDict[@"CFBundleExecutable"] = newBundleName;
    NSURL* execToPath = [appBundlePath URLByAppendingPathComponent:infoDict[@"CFBundleExecutable"]];
    
    // MARK: patch main executable
    // we remove the teamId after app group id so it can be correctly signed by AltSign.
    NSString* entitlementXML = getExecutableEntitlementXML(NSBundle.mainBundle.executablePath);
    NSData *plistData = [entitlementXML dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableDictionary *dict = [NSPropertyListSerialization propertyListWithData:plistData
                                                                          options:NSPropertyListMutableContainers
                                                                           format:nil
                                                                            error:error];
    if(*error) {
        return nil;
    }
    
    NSString* teamId = dict[@"com.apple.developer.team-identifier"];
    if(![teamId isKindOfClass:NSString.class]) {
        *error = [NSError errorWithDomain:@"archiveIPAWithBundleName" code:-1 userInfo:@{NSLocalizedDescriptionKey:@"com.apple.developer.team-identifier is not a string!"}];
        return nil;
    }
    infoDict[@"PrimaryLiveContainerTeamId"] = teamId;
    NSArray* appGroupsToFind = @[
        @"group.com.SideStore.SideStore",
        @"group.com.rileytestut.AltStore",
    ];
    
    // remove the team id prefix in app group id added by SideStore/AltStore
    for(NSString* appGroup in appGroupsToFind) {
        NSUInteger appGroupCount = [dict[@"com.apple.security.application-groups"] count];
        for(int i = 0; i < appGroupCount; ++i) {
            NSString* targetAppGroup = [NSString stringWithFormat:@"%@.%@", appGroup, teamId];
            if([dict[@"com.apple.security.application-groups"][i] isEqualToString:targetAppGroup]) {
                dict[@"com.apple.security.application-groups"][i] = appGroup;
            }
        }
    }
    
    // set correct application-identifier
    dict[@"application-identifier"] = [NSString stringWithFormat:@"%@.%@", teamId, infoDict[@"CFBundleIdentifier"]];
    
    // For TrollStore
    NSString* containerId = dict[@"com.apple.private.security.container-required"];
    if(containerId) {
        dict[@"com.apple.private.security.container-required"] = infoDict[@"CFBundleIdentifier"];
    }
    
    
    // We have to change executable's UUID so iOS won't consider 2 executables the same
    NSString* errorChangeUUID = LCParseMachO([execFromPath.path UTF8String], false, ^(const char *path, struct mach_header_64 *header, int fd, void* filePtr, uint64_t size) {
        LCChangeMachOUUID(header);
    });
    if (errorChangeUUID) {
        NSMutableDictionary* details = [NSMutableDictionary dictionary];
        [details setValue:errorChangeUUID forKey:NSLocalizedDescriptionKey];
        // populate the error object with the details
        *error = [NSError errorWithDomain:@"world" code:200 userInfo:details];
        NSLog(@"[LC] %@", errorChangeUUID);
        return nil;
    }
    
    NSData* newEntitlementData = [NSPropertyListSerialization dataWithPropertyList:dict format:NSPropertyListXMLFormat_v1_0 options:0 error:error];
    if (!newEntitlementData) return nil;

    BOOL adhocSignSuccess = [SecuritySigner adhocSignMachOAtPath:execFromPath bundleId:infoDict[@"CFBundleIdentifier"] entitlementData:newEntitlementData];
    if (!adhocSignSuccess) {
        *error = [NSError errorWithDomain:@"archiveIPAWithBundleName" code:-1 userInfo:@{NSLocalizedDescriptionKey:@"Failed to adhoc sign main executable!"}];
        return nil;
    }
    
    // MARK: archive bundle
    
    [manager moveItemAtURL:execFromPath toURL:execToPath error:error];
    if (*error) {
        NSLog(@"[LC] %@", *error);
        return nil;
    }
    
    // we don't care about errors when removing unnecessary files. errors occur probably because the file does not exist
    // we remove the extension and all sidestore stuff
    [manager removeItemAtURL:[appBundlePath URLByAppendingPathComponent:@"PlugIns"] error:nil];
    [manager removeItemAtURL:[appBundlePath URLByAppendingPathComponent:@"Frameworks/SideStoreSupport.framework"] error:nil];
    [manager removeItemAtURL:[appBundlePath URLByAppendingPathComponent:@"Frameworks/SideStore.framework"] error:nil];
    [manager removeItemAtURL:[appBundlePath URLByAppendingPathComponent:@"Frameworks/SideStoreApp.framework"] error:nil];
    [manager removeItemAtURL:[appBundlePath URLByAppendingPathComponent:@"Intents.intentdefinition"] error:nil];
    [manager removeItemAtURL:[appBundlePath URLByAppendingPathComponent:@"ViewApp.intentdefinition"] error:nil];
    [manager removeItemAtURL:[appBundlePath URLByAppendingPathComponent:@"Metadata.appintents"] error:nil];
    [infoDict removeObjectForKey:@"INIntentsSupported"];
    [infoDict removeObjectForKey:@"NSUserActivityTypes"];
    
    [infoDict writeToURL:infoPath error:error];
    
    dlopen("/System/Library/PrivateFrameworks/PassKitCore.framework/PassKitCore", RTLD_GLOBAL);
    NSData *zipData = [[NSClassFromString(@"PKZipArchiver") new] zippedDataForURL:tmpPayloadPath.URLByDeletingLastPathComponent];
    if (!zipData) return nil;

    [manager removeItemAtURL:tmpPayloadPath error:error];
    if (*error) return nil;
    
    if([manager fileExistsAtPath:tmpIPAPath.path]) {
        [manager removeItemAtURL:tmpIPAPath error:error];
        if (*error) return nil;
    }

    [zipData writeToURL:tmpIPAPath options:0 error:error];
    if (*error) return nil;

    return tmpIPAPath;
}

+ (NSString *)getVersionInfo {
    return [NSString stringWithFormat:@"Version %@-%@",
            NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"],
            NSBundle.mainBundle.infoDictionary[@"LCVersionInfo"]];
}

+ (NSData*)bookmarkForURL:(NSURL*) url {
    return [url bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
}


@end

// MARK: - Launch diagnostics

@interface LCRBSHandleProbe : NSObject
+ (instancetype)handleForPredicate:(id)predicate error:(NSError **)error;
+ (instancetype)predicateMatchingIdentifier:(NSNumber *)identifier;
@end

static NSMutableArray<NSString *> *lcAttemptEvents;
static NSString *lcAttemptBundle, *lcAttemptContainer, *lcAttemptOutcome, *lcAttemptFileName;
static NSDate *lcAttemptStart;
static pid_t lcAttemptPID;
static NSUUID *lcAttemptID;

static NSString *LCDiagTimestamp(NSDate *date) {
    static NSISO8601DateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSISO8601DateFormatter new];
        formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    });
    return [formatter stringFromDate:date];
}

static NSString *LCDiagClean(NSString *text, NSUInteger limit) {
    if (![text isKindOfClass:NSString.class]) return @"";
    NSString *flat = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
    flat = [flat stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    return flat.length <= limit ? flat : [[flat substringToIndex:limit] stringByAppendingString:@"…"];
}

@implementation LCLaunchDiagnostics

+ (NSString *)cleanedGuestText:(id)text limit:(NSUInteger)limit {
    if (![text isKindOfClass:NSString.class]) return nil;
    NSString *input = text;
    if (input.length > 4 * limit + 64) input = [input substringToIndex:4 * limit + 64];
    NSMutableCharacterSet *unsafe = [NSCharacterSet.controlCharacterSet mutableCopy];   // Cc and Cf, incl. bidi controls
    [unsafe formUnionWithCharacterSet:NSCharacterSet.illegalCharacterSet];
    [unsafe formUnionWithCharacterSet:NSCharacterSet.newlineCharacterSet];
    NSArray *parts = [input componentsSeparatedByCharactersInSet:unsafe];
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *part in parts) {
        for (NSString *word in [part componentsSeparatedByString:@" "]) if (word.length) [words addObject:word];
    }
    NSString *flat = [words componentsJoinedByString:@" "];
    if (flat.length <= limit) return flat;
    NSRange keep = [flat rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, limit)];
    if (NSMaxRange(keep) > limit) keep = [flat rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, limit - 1)];
    return [[flat substringWithRange:NSMakeRange(0, MIN(keep.length, limit))] stringByAppendingString:@"…"];
}

+ (NSError *)cleanedGuestError:(NSError *)error {
    if (![error isKindOfClass:NSError.class]) {
        return [NSError errorWithDomain:@"LiveProcess" code:13 userInfo:@{NSLocalizedDescriptionKey: @"The app process cancelled its launch without a reason."}];
    }
    NSString *domain = [self cleanedGuestText:error.domain limit:64] ?: @"LiveProcess";
    NSString *reason = [self cleanedGuestText:error.userInfo[NSLocalizedDescriptionKey] limit:500];
    if (!reason.length) reason = [NSString stringWithFormat:@"No reason was reported (%@ %ld).", domain, (long)error.code];
    return [NSError errorWithDomain:domain.length ? domain : @"LiveProcess" code:error.code userInfo:@{NSLocalizedDescriptionKey: reason}];
}

static BOOL lcLaboratoryPresentation = NO;
+ (BOOL)laboratoryPresentation { @synchronized (self) { return lcLaboratoryPresentation; } }
+ (void)setLaboratoryPresentation:(BOOL)laboratory { @synchronized (self) { lcLaboratoryPresentation = laboratory; } }

+ (NSURL *)reportsDirectory {
    // Production keeps reports out of the Files-visible Documents folder.
    NSSearchPathDirectory where = self.laboratoryPresentation ? NSDocumentDirectory : NSApplicationSupportDirectory;
    NSURL *base = [NSFileManager.defaultManager URLsForDirectory:where inDomains:NSUserDomainMask].lastObject;
    return [base URLByAppendingPathComponent:@"ZagRuntimeDiagnostics" isDirectory:YES];
}

+ (void)beginAttemptForBundle:(NSString *)bundle container:(NSString *)container {
    @synchronized (self) {
        lcAttemptEvents = [NSMutableArray array];
        lcAttemptID = NSUUID.UUID;
        lcAttemptBundle = LCDiagClean(bundle, 255);
        lcAttemptContainer = container ? LCDiagClean(container, 128) : nil;
        lcAttemptOutcome = nil;
        lcAttemptPID = 0;
        lcAttemptStart = NSDate.date;
        NSDateFormatter *f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
        f.dateFormat = @"yyyyMMdd-HHmmss";
        NSString *safeBundle = [[lcAttemptBundle componentsSeparatedByCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@"/:\\ "]] componentsJoinedByString:@"_"];
        lcAttemptFileName = [NSString stringWithFormat:@"launch-%@-%@-%@.txt", [f stringFromDate:lcAttemptStart], safeBundle, lcAttemptID.UUIDString];
    }
    [self pruneOldFiles];
    [self record:@"launch-requested" detail:[NSString stringWithFormat:@"%@ in container %@", bundle, container ?: @"(default)"]];
}

+ (void)record:(NSString *)stage detail:(NSString *)detail {
    @synchronized (self) {
        if (!lcAttemptEvents) return;
        [lcAttemptEvents addObject:[NSString stringWithFormat:@"%@\tstore\t%@\t%@", LCDiagTimestamp(NSDate.date),
                                    LCDiagClean(stage, 64), LCDiagClean(detail ?: @"", 700)]];
    }
    NSLog(@"[ZagRuntime] launch stage %@ %@", stage, detail ?: @"");
    [self save];
}

+ (void)setLiveProcessPID:(pid_t)pid {
    @synchronized (self) { lcAttemptPID = pid; }
}

+ (NSUUID *)currentAttemptID { @synchronized(self) { return lcAttemptID; } }
+ (BOOL)isCurrentAttempt:(NSUUID *)attempt {
    @synchronized(self) { return (!attempt && !lcAttemptID) || [attempt isEqual:lcAttemptID]; }
}
+ (void)record:(NSString *)stage detail:(NSString *)detail attempt:(NSUUID *)attempt {
    @synchronized(self) { if ([self isCurrentAttempt:attempt]) [self record:stage detail:detail]; }
}
+ (void)finishWithOutcome:(NSString *)outcome attempt:(NSUUID *)attempt {
    @synchronized(self) { if ([self isCurrentAttempt:attempt]) [self finishWithOutcome:outcome]; }
}
+ (void)setLiveProcessPID:(pid_t)pid attempt:(NSUUID *)attempt {
    @synchronized(self) { if ([self isCurrentAttempt:attempt]) [self setLiveProcessPID:pid]; }
}

+ (long long)initialAvailableMemoryForPID:(pid_t)pid {
    if (pid <= 0) return -1;
    NSURL *url = [LCRuntimeCheckpointDirectory() URLByAppendingPathComponent:[NSString stringWithFormat:@"lp-%d.log", pid]];
    if (!url) return -1;
    int fd = open(url.path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) { close(fd); return -1; }
    // The record is written before guest code runs, among the first few
    // checkpoints: read only the beginning and take the FIRST matching line.
    char buffer[8192];
    ssize_t count = read(fd, buffer, sizeof(buffer) - 1);
    close(fd);
    if (count <= 0) return -1;
    buffer[count] = 0;
    NSString *text = [[NSString alloc] initWithBytes:buffer length:(NSUInteger)count encoding:NSUTF8StringEncoding];
    NSString *prefix = [NSString stringWithFormat:@"\t%d\tmemory\tavailable=", pid];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSRange found = [line rangeOfString:prefix];
        if (found.location == NSNotFound) continue;
        NSString *digits = [line substringFromIndex:NSMaxRange(found)];
        if (digits.length == 0 || digits.length > 20 ||
            [digits rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) return -1;
        return digits.longLongValue;
    }
    return -1;
}

// LiveProcess's own checkpoint lines for this attempt's pid, bounded.
+ (NSArray<NSString *> *)liveProcessLines {
    pid_t pid;
    @synchronized (self) { pid = lcAttemptPID; }

    if (pid <= 0) return @[];

    NSString *pidText = [NSString stringWithFormat:@"%d", pid];

    NSURL *url = [LCRuntimeCheckpointDirectory()
        URLByAppendingPathComponent:
        [NSString stringWithFormat:@"lp-%d.log", pid]];

    if (!url) return @[];

    int fd = open(url.path.fileSystemRepresentation,
                  O_RDONLY | O_NOFOLLOW | O_NONBLOCK);

    if (fd < 0) return @[];

    struct stat st;

    if (fstat(fd, &st) != 0 ||
        !S_ISREG(st.st_mode) ||
        st.st_size <= 0) {
        close(fd);
        return @[];
    }

    // Read at most 64 KiB total.
    // Preserve both initial checkpoints and recent events.

    const off_t budget = 65536;
    const off_t half = budget / 2;
    const off_t size = st.st_size;

    NSUInteger windows = size > budget ? 2 : 1;

    NSMutableArray<NSString *> *lines =
        [NSMutableArray array];

    for (NSUInteger window = 0;
         window < windows && lines.count < 400;
         window++) {

        off_t offset = window == 0 ? 0 : size - half;

        NSUInteger length = (NSUInteger)(
            windows == 1 ? size : half
        );

        NSMutableData *data =
            [NSMutableData dataWithLength:length];

        ssize_t count = pread(
            fd, data.mutableBytes, length, offset
        );

        if (count <= 0) continue;

        const uint8_t *bytes = data.bytes;

        // Discard any incomplete record at the
        // beginning of the suffix.

        NSUInteger begin =
            offset == 0 ? 0 : NSNotFound;

        for (NSUInteger i = 0;
             i < (NSUInteger)count &&
             lines.count < 400;
             i++) {

            if (bytes[i] != '\n') continue;

            NSUInteger prior = begin;
            begin = i + 1;

            if (prior == NSNotFound ||
                i <= prior ||
                i - prior > 4096) continue;

            NSString *line = [[NSString alloc]
                initWithBytes:bytes + prior
                length:i - prior
                encoding:NSUTF8StringEncoding];

            if (!line) continue;

            NSArray *fields =
                [line componentsSeparatedByString:@"\t"];

            if (fields.count < 4 ||
                ![fields[1] isEqualToString:pidText])
                continue;

            [lines addObject:
                [NSString stringWithFormat:
                    @"%@\tliveprocess\t%@\t%@",
                    [self cleanedGuestText:fields[0]
                        limit:40] ?: @"",
                    [self cleanedGuestText:fields[2]
                        limit:64] ?: @"",
                    [self cleanedGuestText:
                        [[fields subarrayWithRange:
                            NSMakeRange(3, fields.count - 3)]
                            componentsJoinedByString:@" "]
                        limit:1000] ?: @""]];
        }
    }

    close(fd);
    return lines;
}

+ (NSString *)lastLiveProcessStage {
    for (NSString *line in [self liveProcessLines].reverseObjectEnumerator) {
        NSString *stage = [line componentsSeparatedByString:@"\t"][2];
        if (![stage isEqualToString:@"main-thread-symbols"] && ![stage isEqualToString:@"watchdog-stall"]) return stage;
    }
    return nil;
}

+ (BOOL)guestLaunchCompleted {
    BOOL scene = NO, window = NO;
    for (NSString *line in [self liveProcessLines]) {
        NSString *stage = [line componentsSeparatedByString:@"\t"][2];
        scene |= [stage isEqualToString:@"scene-did-activate"];
        window |= [stage isEqualToString:@"window-visible"];
    }
    return scene && window;
}

+ (NSString *)liveProcessState {
    pid_t pid; @synchronized (self) { pid = lcAttemptPID; }
    if (pid <= 0) return @"never started";
    Class predicateClass = NSClassFromString(@"RBSProcessPredicate"), handleClass = NSClassFromString(@"RBSProcessHandle");
    id predicate = [predicateClass predicateMatchingIdentifier:@(pid)];
    if (predicate && [handleClass handleForPredicate:predicate error:nil]) return @"running";
    errno = 0;
    if (kill(pid, 0) == 0 || errno == EPERM) return @"running";
    return @"ended";
}

+ (void)finishWithOutcome:(NSString *)outcome {
    @synchronized (self) {
        // Final once; an "incomplete" timeout may still be followed by the real result.
        if (!lcAttemptEvents || (lcAttemptOutcome && ![lcAttemptOutcome hasPrefix:@"incomplete"] && ![lcAttemptOutcome hasPrefix:@"presented"])) return;
        lcAttemptOutcome = LCDiagClean(outcome, 600);
    }
    [self save];
}

+ (void)recordVisualConfirmation:(BOOL)visibleAndResponding {
    NSString *presented = [self latestStoreDetailForStage:@"host-presentation-verified"];
    [self record:@"visual-confirmation" detail:visibleAndResponding ? @"visible and responding" : @"not visible or not responding"];
    @synchronized (self) {
        if (!lcAttemptEvents) return;
        if (visibleAndResponding && presented) {
            lcAttemptOutcome = @"confirmed: guest visible and responding (initialised, presented by Zag Store, confirmed by the user)";
        } else if (visibleAndResponding) {
            lcAttemptOutcome = @"inconsistent: confirmed visible by the user, but Zag Store did not verify its presentation";
        } else {
            lcAttemptOutcome = [NSString stringWithFormat:@"failed: reported not visible or not responding by the user%@",
                presented ? @" although Zag Store verified its presentation" : @""];
        }
    }
    [self save];
}

+ (NSString *)latestStoreDetailForStage:(NSString *)stage {
    NSArray *events; @synchronized (self) { events = [lcAttemptEvents copy]; }
    for (NSString *line in events.reverseObjectEnumerator) {
        NSArray *parts = [line componentsSeparatedByString:@"\t"];
        if (parts.count > 2 && [parts[2] isEqualToString:stage]) return parts.count > 3 ? parts[3] : @"";
    }
    return nil;
}

+ (NSString *)currentReport {
    NSArray *events; NSString *bundle, *container, *outcome; NSDate *start; pid_t pid;
    @synchronized (self) {
        events = [lcAttemptEvents copy] ?: @[]; bundle = lcAttemptBundle; container = lcAttemptContainer;
        outcome = lcAttemptOutcome; start = lcAttemptStart; pid = lcAttemptPID;
    }
    if (!start) return @"No launch attempt has been recorded in this session.";
    NSArray *merged = [[events arrayByAddingObjectsFromArray:[self liveProcessLines]] sortedArrayUsingSelector:@selector(compare:)];
    NSString *lastStore = [events.lastObject componentsSeparatedByString:@"\t"].count > 2 ? [events.lastObject componentsSeparatedByString:@"\t"][2] : @"none";
    NSMutableString *report = [NSMutableString string];
    [report appendString:@"Zag Containers launch report\n"];
    [report appendFormat:@"Guest: %@\nContainer: %@\nStarted: %@ (%.1fs ago)\n", bundle, container ?: @"(default)",
        LCDiagTimestamp(start), -start.timeIntervalSinceNow];
    [report appendFormat:@"Outcome: %@\n", outcome ?: @"in progress"];
    [report appendFormat:@"Last Store stage: %@\nLast LiveProcess stage: %@\n", lastStore, [self lastLiveProcessStage] ?: @"none recorded"];
    [report appendFormat:@"LiveProcess: %@%@\n", [self liveProcessState], pid > 0 ? [NSString stringWithFormat:@" (pid %d)", pid] : @""];
    // Three separate stages; lifecycle callbacks alone never mean success.
    NSString *verified = [self latestStoreDetailForStage:@"host-presentation-verified"];
    NSString *failed = [self latestStoreDetailForStage:@"host-presentation-failed"];
    NSString *visual = [self latestStoreDetailForStage:@"visual-confirmation"];
    [report appendFormat:@"1. Guest initialised (LiveProcess lifecycle): %@\n", [self guestLaunchCompleted] ? @"yes" : @"no"];
    [report appendFormat:@"2. Presented by Zag Store (on screen, not covered): %@\n",
        verified ? @"yes" : failed ? [@"no — " stringByAppendingString:failed] : @"not verified"];
    [report appendFormat:@"3. Visually confirmed interactive: %@\n", visual ?: @"not confirmed"];
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    [report appendFormat:@"Store build: %@ (%@), iOS %@\n\nTimeline (UTC):\n", info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"],
        UIDevice.currentDevice.systemVersion];
    for (NSString *line in merged) [report appendFormat:@"%@\n", line];
    return [self redactedReportText:report];
}

+ (NSString *)redactedReportText:(NSString *)text {
    static NSArray<NSArray *> *rules;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *specs = @[
            @[@"-----BEGIN [A-Z0-9 ]{1,40}-----[\\s\\S]*?(?:-----END [A-Z0-9 ]{1,40}-----|$)", @"[redacted key or certificate]"],
            @[@"\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}", @"[redacted token]"],
            @[@"(?i)\\b(bearer|basic)\\s+[A-Za-z0-9._~+/=-]{8,}", @"$1 [redacted]"],
            @[@"(?i)\\b([A-Za-z0-9_.-]*(?:password|passwd|passphrase|secret|token|authorization|cookie|apikey|api_key|privatekey|private_key|LCCertificate[A-Za-z]*))(\\s*[=:]\\s*)(\"[^\"]*\"|[^\\s;,)]+)", @"$1$2[redacted]"],
            @[@"[A-Za-z0-9+=_-]{80,}", @"[redacted data]"],
        ];
        NSMutableArray *built = [NSMutableArray array];
        for (NSArray *spec in specs) {
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:spec[0] options:0 error:nil];
            if (re) [built addObject:@[re, spec[1]]];
        }
        rules = built;
    });
    if (![text isKindOfClass:NSString.class]) return @"";
    NSString *result = text;
    for (NSArray *rule in rules) {
        result = [rule[0] stringByReplacingMatchesInString:result options:0 range:NSMakeRange(0, result.length) withTemplate:rule[1]];
    }
    return result;
}

+ (void)save {
    NSString *name; @synchronized (self) { name = lcAttemptFileName; }
    NSURL *dir = [self reportsDirectory];
    if (!name || !dir) return;
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *data = [[self currentReport] dataUsingEncoding:NSUTF8StringEncoding];
    [data writeToURL:[dir URLByAppendingPathComponent:name] options:NSDataWritingAtomic error:nil];
    [data writeToURL:[dir URLByAppendingPathComponent:@"latest.txt"] options:NSDataWritingAtomic error:nil];
}

+ (void)pruneOldFiles {
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSURL *dir in @[[self reportsDirectory] ?: (id)NSNull.null, LCRuntimeCheckpointDirectory() ?: (id)NSNull.null]) {
        if (![dir isKindOfClass:NSURL.class]) continue;
        NSArray<NSURL *> *files = [fm contentsOfDirectoryAtURL:dir includingPropertiesForKeys:@[NSURLContentModificationDateKey] options:0 error:nil];
        files = [files filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSURL *url, id _) {
            return ([url.lastPathComponent hasPrefix:@"launch-"] || [url.lastPathComponent hasPrefix:@"lp-"]); }]];
        files = [files sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
            NSDate *da, *db; [a getResourceValue:&da forKey:NSURLContentModificationDateKey error:nil]; [b getResourceValue:&db forKey:NSURLContentModificationDateKey error:nil];
            return [db compare:da]; }];
        for (NSUInteger i = 30; i < files.count; i++) [fm removeItemAtURL:files[i] error:nil];
    }
}

@end
