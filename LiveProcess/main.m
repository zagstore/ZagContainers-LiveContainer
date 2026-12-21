//
//  main.m
//  LiveProcess
//
//  Created by Duy Tran on 3/5/25.
//

#import <dlfcn.h>
#import <os/proc.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import "../LiveContainer/utils.h"
#import "../LiveContainer/Tweaks/Tweaks.h"
#import "../LiveContainer/LivePlugInSupport/LivePlugInServer.h"
#import "../LiveContainer/LivePlugInSupport/PrivateXPC.h"
#import "../LiveContainer/LCSharedUtils.h"
#import "RuntimeLaunchValidator.h"

#if defined(ZAG_RUNTIME_SECURITY_LAB)
#import <Security/Security.h>
#endif

@interface LiveProcessHandler : NSObject<NSExtensionRequestHandling>
+ (void)failLaunchWithCode:(NSInteger)code reason:(NSString *)reason __attribute__((noreturn));
@end
@implementation LiveProcessHandler

/// Terminal failure for a LiveProcess launch. libxpc starts this extension
/// through _xpc_objc_uimain, which must never return: every early exit ends
/// here. The reason is recorded for the host (App Group diagnostic, keyed by
/// pid), sent as the request cancellation, given time to be delivered, and the
/// process then exits. Reasons name the failing check, never secret values.
+ (void)failLaunchWithCode:(NSInteger)code reason:(NSString *)reason {
    NSString *message = reason.length <= 1024 ? reason : [reason substringToIndex:1024];
    NSLog(@"[ZagRuntime] LiveProcess launch failed (code %ld): %@", (long)code, message);
    LCRuntimeCheckpoint(@"launch-failed", [NSString stringWithFormat:@"code %ld: %@", (long)code, message]);
    NSURL *group = LCSharedUtils.appGroupPath;
    if (group) {
        NSURL *dir = [group URLByAppendingPathComponent:@"LiveContainer" isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSDictionary *record = @{@"pid": @(getpid()), @"code": @(code), @"reason": message, @"date": NSDate.date};
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:record format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
        [data writeToURL:[LCRuntimeCheckpointDirectory() URLByAppendingPathComponent:[NSString stringWithFormat:@"lp-%d-failure.plist", getpid()]] options:NSDataWritingAtomic error:nil];
        [data writeToURL:[dir URLByAppendingPathComponent:@"LiveProcessLaunchDiagnostic.plist"] options:NSDataWritingAtomic error:nil];
    }
    NSError *error = [NSError errorWithDomain:@"LiveProcess" code:code userInfo:@{NSLocalizedDescriptionKey: message}];
    [extensionContext cancelRequestWithError:error];
    // Let the cancellation reach the host before the process goes away.
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.0, false);
    exit(1);
}
static NSExtensionContext *extensionContext;
static NSDictionary *retrievedAppInfo;
+ (NSExtensionContext *)extensionContext {
    return extensionContext;
}

+ (NSDictionary *)retrievedAppInfo {
    return retrievedAppInfo;
}

- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
    if (extensionContext && LCSharedUtils.isServingIntegratedZagStore) {
        [context cancelRequestWithError:[NSError errorWithDomain:@"LiveProcess" code:6
            userInfo:@{NSLocalizedDescriptionKey:@"The system reused an active guest process. Close an app and try again."}]];
        return;
    }
    extensionContext = context;
    retrievedAppInfo = [context.inputItems.firstObject userInfo];
    LCRuntimeCheckpoint(@"request-received", [NSString stringWithFormat:@"%lu input items, %lu launch keys",
        (unsigned long)context.inputItems.count, (unsigned long)[retrievedAppInfo count]]);
    // Return control to LiveContainerMain
    CFRunLoopStop(CFRunLoopGetMain());
}
@end

extern int LiveContainerMain(int argc, char *argv[]);
extern void LCSetExpectedGuestBundleDigest(NSString *digest);
extern void LCSetIntegratedLaunchRequest(NSDictionary *request);
static char **_envp, **_apple = NULL;

int LiveProcessMain(int argc, char *argv[]) {
    LCRuntimeCheckpoint(@"extension-uimain-entered", @"waiting for the launch request");
    // Let NSExtensionContext initialize, once it's done it will call CFRunLoopStop
    CFRunLoopRun();
    // Ensure app info is delivered
    NSDictionary *appInfo = LiveProcessHandler.retrievedAppInfo;
    NSString *rejection = LCRuntimeLaunchInfoRejection(appInfo);
    if (rejection) {
        [LiveProcessHandler failLaunchWithCode:3 reason:[@"Rejected runtime launch configuration: " stringByAppendingString:rejection]];
    }

    LCRuntimeCheckpoint(@"launch-validated", appInfo[@"selected"]);
    // The integrated Store publishes sealed guest bundles to the runtime App
    // Group and sends the seal; without it there is nothing to verify.
    if (LCSharedUtils.isServingIntegratedZagStore) {
        if (![LCSharedUtils zagDevelopmentSigningEnabled]) {
            [LiveProcessHandler failLaunchWithCode:5 reason:@"Zag Containers is unavailable with this signing configuration."];
        }
        if (!LCSharedUtils.zagRuntimeGuestBundleRoot) {
            [LiveProcessHandler failLaunchWithCode:5 reason:@"The signed runtime identity, App Group or private Keychain group is unavailable."];
        }
        if (![LCSharedUtils zagMainProfileCredentialBoundaryReady]) {
            [LiveProcessHandler failLaunchWithCode:5 reason:@"The shared Keychain boundary is not ready. No guest was launched."];
        }
        if (!appInfo[@"bundleDigest"]) {
            [LiveProcessHandler failLaunchWithCode:3 reason:@"Rejected runtime launch configuration: the integrated Store sent no guest bundle seal"];
        }
        LCSetExpectedGuestBundleDigest(appInfo[@"bundleDigest"]);
        LCSetIntegratedLaunchRequest(appInfo);
    }
    NSUserDefaults *sharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:LCSharedUtils.appGroupID];
    if (!LCSharedSigningMaterialIsAbsent(sharedDefaults)) {
        NSArray *present = LCSharedSigningMaterialKeysPresent(sharedDefaults);
        NSString *detail = sharedDefaults ? [present componentsJoinedByString:@", "] : @"shared suite unavailable";
        [LiveProcessHandler failLaunchWithCode:5 reason:[NSString stringWithFormat:
            @"Runtime is locked because signing material remains in shared storage (%@; group %@)", detail, LCSharedUtils.appGroupID]];
    }
    
    NSLog(@"Validated runtime launch configuration for %@", appInfo[@"selected"]);
    LCRuntimeCheckpoint(@"signing-gate-passed", nil);

#if defined(ZAG_RUNTIME_SECURITY_LAB)
    if ([appInfo[@"selected"] isEqualToString:
            @"ZagLab.synthetic-keychain-check"]) {

        // Restrict this fixture to the known isolated
        // Runtime Lab. Never use it in the credential-
        // holding Store.

        if (!LCSharedUtils.isServingIntegratedZagStore ||
            ![NSBundle.mainBundle.bundleIdentifier
                isEqualToString:
                @"com.cwd43.gu29.FTB8PRW638.LiveProcess"] ||
            [appInfo[@"bookmarks"] count] != 0) {

            [LiveProcessHandler failLaunchWithCode:92
                reason:@"Synthetic Keychain test unavailable"];
        }

        NSDictionary *control = @{
            (__bridge id)kSecClass:
                (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService:
                @"ZagLab.synthetic.extension-control",
            (__bridge id)kSecAttrAccount:
                NSUUID.UUID.UUIDString
        };

        NSMutableDictionary *item = control.mutableCopy;

        item[(__bridge id)kSecValueData] =
            [@"synthetic-control"
                dataUsingEncoding:NSUTF8StringEncoding];

        OSStatus added = SecItemAdd(
            (__bridge CFDictionaryRef)item, NULL);

        OSStatus read = SecItemCopyMatching(
            (__bridge CFDictionaryRef)control, NULL);

        OSStatus removed = SecItemDelete(
            (__bridge CFDictionaryRef)control);

        NSString *storeGroup =
            @"FTB8PRW638.com.cwd43.gu29.FTB8PRW638";

        // Query only for existence of the two fixed
        // synthetic fixtures. No attributes, password
        // data or key references are returned.

        NSDictionary *password = @{
            (__bridge id)kSecClass:
                (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService:
                @"ZagLab.synthetic.runtime-boundary",
            (__bridge id)kSecAttrAccessGroup:
                storeGroup
        };

        NSDictionary *key = @{
            (__bridge id)kSecClass:
                (__bridge id)kSecClassKey,
            (__bridge id)kSecAttrLabel:
                @"ZagLab synthetic signing key",
            (__bridge id)kSecAttrAccessGroup:
                storeGroup
        };

        OSStatus pwStatus = SecItemCopyMatching(
            (__bridge CFDictionaryRef)password, NULL);

        OSStatus keyStatus = SecItemCopyMatching(
            (__bridge CFDictionaryRef)key, NULL);

        // Return only statuses through the existing
        // extension cancellation channel.
        // Do not continue into LiveContainerMain.

        [LiveProcessHandler failLaunchWithCode:91
            reason:[NSString stringWithFormat:
                @"ZagLab-Keychain-v1 %d %d %d %d %d",
                (int)added, (int)read, (int)removed,
                (int)pwStatus, (int)keyStatus]];
    }
#endif


    // Set LiveContainer's home path
    setenv("LP_HOME_PATH", getenv("HOME"), 1);
    const char *overrideHomePath = [appInfo[@"lcHomePath"] fileSystemRepresentation];
    if(overrideHomePath) setenv("LC_HOME_PATH", overrideHomePath, 1);
    // Pass selected app info to user defaults
    NSUserDefaults *lcUserDefaults = NSUserDefaults.standardUserDefaults;
    if (!LCSharedUtils.isServingIntegratedZagStore) {
    [lcUserDefaults setObject:appInfo[@"hostUrlScheme"] forKey:@"hostUrlScheme"];
    if (appInfo[@"launchAppUrlScheme"]) [lcUserDefaults setObject:appInfo[@"launchAppUrlScheme"] forKey:@"launchAppUrlScheme"];
    else [lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
    [lcUserDefaults setObject:appInfo[@"selected"] forKey:@"selected"];
    [lcUserDefaults setObject:appInfo[@"selectedContainer"] forKey:@"selectedContainer"];
    }
    
    NSArray* bookmarks = appInfo[@"bookmarks"];
    NSMutableArray<NSURL *>* bookmarkedUrls = [NSMutableArray array];
    NSError *bookmarkError = nil;
    __block NSUInteger bookmarkedUrlsOpenedBeforeFailure = 0;
    BOOL bookmarksOpened = LCResolveRuntimeBookmarks(bookmarks, bookmarkedUrls,
        ^NSURL *(NSData *bookmark, NSError **error) {
            BOOL isStale = NO;
            return [NSURL URLByResolvingBookmarkData:bookmark options:0 relativeToURL:nil bookmarkDataIsStale:&isStale error:error];
        },
        ^BOOL(NSURL *url) { BOOL ok = [url startAccessingSecurityScopedResource]; if (ok) bookmarkedUrlsOpenedBeforeFailure++; return ok; },
        ^(NSURL *url) { [url stopAccessingSecurityScopedResource]; },
        &bookmarkError);
    if (!bookmarksOpened) {
        [LiveProcessHandler failLaunchWithCode:4 reason:[NSString stringWithFormat:
            @"A launch bookmark could not be opened (%lu of %lu opened before failure; %@ %ld: %@)",
            (unsigned long)bookmarkedUrlsOpenedBeforeFailure, (unsigned long)[bookmarks count],
            bookmarkError.domain ?: @"no error", (long)bookmarkError.code, bookmarkError.localizedDescription ?: @"start accessing returned NO"]];
    }

    
    LCRuntimeCheckpoint(@"bookmarks-opened", [NSString stringWithFormat:@"%lu", (unsigned long)bookmarkedUrls.count]);
    // Build 84: the memory iOS allows this process, measured before any guest
    // code runs. The host reads only this first record for the pid; anything a
    // guest appends later is ignored (Memory Management, launch diagnostics).
    LCRuntimeCheckpoint(@"memory", [NSString stringWithFormat:@"available=%llu",
                                    (unsigned long long)os_proc_available_memory()]);
    return LiveContainerMain(argc, argv);
}

// this is our fake UIApplicationMain called from _xpc_objc_uimain (xpc_main)
__attribute__((visibility("default")))
int UIApplicationMain(int argc, char * argv[], NSString * principalClassName, NSString * delegateClassName) {
    return LiveProcessMain(argc, argv);
}

// NSExtensionMain will load UIKit and call UIApplicationMain, so we need to redirect it to our fake one
static void* (*orig_dlopen)(void* dyldApiInstancePtr, const char* path, int mode);
static void* hook_dlopen(void* dyldApiInstancePtr, const char* path, int mode) {
    const char *UIKitFrameworkPath = "/System/Library/Frameworks/UIKit.framework/UIKit";
    if(path && !strncmp(path, UIKitFrameworkPath, strlen(UIKitFrameworkPath))) {
        // switch back to original dlopen
        performHookDyldApi("dlopen", 2, (void**)&orig_dlopen, orig_dlopen);
        // FIXME: may be incompatible with jailbreak tweaks?
        return RTLD_MAIN_ONLY;
    } else {
        __attribute__((musttail)) return orig_dlopen(dyldApiInstancePtr, path, mode);
    }
}

extern int LivePlugInMain(int argc, char *argv[], char *envp[], char *apple[]);
// Extension entry point
int NSExtensionMain(int argc, char *argv[], char *envp[], char *apple[]) {
    xpc_object_t properties = launch_copy_extension_properties_for_pid(getpid());
    pid_t expectedHostPID = (pid_t)xpc_dictionary_get_int64(properties, "XPCExtensionHostPID");

    NSString *appGroup = LCSharedUtils.appGroupID;
    LCRuntimeCheckpointStartWatchdog();
    LCRuntimeCheckpoint(@"extension-main", [NSString stringWithFormat:@"host pid %d, group %@", expectedHostPID, appGroup]);

    NSString *service = LCLivePlugInServiceName(appGroup, expectedHostPID);
    mach_port_t port = MACH_PORT_NULL;
    kern_return_t status = bootstrap_look_up(bootstrap_port, service.UTF8String, &port);
    if (status == KERN_SUCCESS && MACH_PORT_VALID(port)) {
        mach_port_deallocate(mach_task_self(), port);
        LCRuntimeCheckpoint(@"liveplugin-mode", @"guest app extension request");
        return LivePlugInMain(argc, argv, envp, apple);
    }
    
    // hook dlopen UIKit
    performHookDyldApi("dlopen", 2, (void**)&orig_dlopen, hook_dlopen);
    // call the real one
    _envp = envp;
    _apple = apple;
    int (*orig_NSExtensionMain)(int argc, char * argv[]) = dlsym(RTLD_NEXT, "NSExtensionMain");
    LCRuntimeCheckpoint(@"extension-runtime-starting", nil);
    return orig_NSExtensionMain(argc, argv);
}
