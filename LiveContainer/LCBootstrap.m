#import <objc/message.h>
#import "FoundationPrivate.h"
#import "LCMachOUtils.h"
#import "LCSharedUtils.h"
#import "UIKitPrivate.h"
#import "utils.h"

#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/dyld_images.h>
#include <objc/runtime.h>

#include <dlfcn.h>
#include <execinfo.h>
#include <signal.h>
#include <sys/mman.h>
#include <stdlib.h>
#include "../litehook/src/litehook.h"
#import "Tweaks/Tweaks.h"
#import "Tweaks/ZagGuestBundleSeal.h"
#include <mach-o/ldsyms.h>

extern char **environ;
static int (*appMain)(int, char**, char**);
NSUserDefaults *lcUserDefaults;
NSUserDefaults *lcSharedDefaults;
NSString *lcAppGroupPath;
NSString* lcAppUrlScheme;
NSBundle* lcMainBundle;
NSDictionary* guestAppInfo;
NSDictionary* guestContainerInfo;
NSString* lcGuestAppId;
NSString* lcLaunchURL;
bool isLiveProcess = false;
bool isSharedBundle = false;
bool isSideStore = false;
bool sideStoreExist = false;

@implementation NSUserDefaults(LiveContainer)
+ (instancetype)lcUserDefaults {
    return lcUserDefaults;
}
// Integrated Zag Store: every guest can write the runtime App Group (guest code
// runs in LiveProcess, which is entitled to it), so the Store never reads its
// own LiveContainer preferences from there. The Store process gets a private
// suite instead; LiveProcess and standalone hosts keep the shared group.
static NSString *const LCZagStorePreferencesSuite = @"app.zagstore.runtime.store-preferences";
static NSUserDefaults *LCMakeSharedDefaults(void) {
    if (LCSharedUtils.isIntegratedZagStore) return [[NSUserDefaults alloc] initWithSuiteName:LCZagStorePreferencesSuite];
    return [[NSUserDefaults alloc] initWithSuiteName:[LCSharedUtils appGroupID]];
}

+ (instancetype)lcSharedDefaults {
    if(!lcSharedDefaults) {
        lcSharedDefaults = LCMakeSharedDefaults();
    }
    return lcSharedDefaults;
}
+ (NSString *)lcAppGroupPath {
    return lcAppGroupPath;
}
+ (NSString *)lcAppUrlScheme {
    return lcAppUrlScheme;
}
+ (NSBundle *)lcMainBundle {
    return lcMainBundle;
}
+ (NSDictionary *)guestAppInfo {
    return guestAppInfo;
}

+ (NSDictionary *)guestContainerInfo {
    return guestContainerInfo;
}

+ (bool)isLiveProcess {
    return isLiveProcess;
}
+ (bool)isSharedApp {
    return isSharedBundle;
}
+ (bool)isSideStore {
    return isSideStore;
}
+ (bool)sideStoreExist {
    return sideStoreExist;
}

+ (NSString*)lcGuestAppId {
    return lcGuestAppId;
}
+ (NSString*)lcLaunchURL {
    return lcLaunchURL;
}
@end

static BOOL checkJITEnabled() {
#if TARGET_OS_MACCATALYST || TARGET_OS_SIMULATOR
    return YES;
#else
    if([lcUserDefaults boolForKey:@"LCIgnoreJITOnLaunch"]) {
        return NO;
    }
    // check if jailbroken
    if (access("/usr/lib/systemhook.dylib", R_OK) == 0) {
        return YES;
    }
    
    // check csflags
    int flags;
    csops(getpid(), 0, &flags, sizeof(flags));
    return (flags & CS_DEBUGGED) != 0;
#endif
}

static uint64_t rnd64(uint64_t v, uint64_t r) {
    r--;
    return (v + r) & ~r;
}

void overwriteMainCFBundle(void) {
    // Overwrite CFBundleGetMainBundle
    uint32_t *pc = (uint32_t *)CFBundleGetMainBundle;
    void **mainBundleAddr = 0;
    
#if !TARGET_OS_SIMULATOR
    if(@available(iOS 27.0, *)) {
        // at least in iOS 27.0 db1, the logic is inversed and the __mainBundle is right after the first tbz instruction
        while (true) {
            bool isTbz = ((*pc) & 0x7F000000) == 0x36000000;
            if (isTbz) {
                // adrp <- pc-1
                // tbz <- pc
                // ldr  <- addr
                mainBundleAddr = (void **)aarch64_emulate_adrp_ldr(*(pc-1), *(uint32_t *)(pc+1), (uint64_t)(pc-1));
                break;
            }
            ++pc;
        }
    } else {
#endif
        while (true) {
            uint64_t addr = aarch64_get_tbnz_jump_address(*pc, (uint64_t)pc);
            if (addr) {
                // adrp <- pc-1
                // tbnz <- pc
                // ...
                // ldr  <- addr
                mainBundleAddr = (void **)aarch64_emulate_adrp_ldr(*(pc-1), *(uint32_t *)addr, (uint64_t)(pc-1));
                break;
            }
            ++pc;
        }
#if !TARGET_OS_SIMULATOR
    }
#endif
    assert(mainBundleAddr != NULL);
    *mainBundleAddr = (__bridge void *)NSBundle.mainBundle._cfBundle;
}

void overwriteMainNSBundle(NSBundle *newBundle) {
    // Overwrite NSBundle.mainBundle
    // iOS 16: x19 is _MergedGlobals
    // iOS 17: x19 is _MergedGlobals+4

    NSString *oldPath = NSBundle.mainBundle.executablePath;
    uint32_t *mainBundleImpl = (uint32_t *)method_getImplementation(class_getClassMethod(NSBundle.class, @selector(mainBundle)));
    for (int i = 0; i < 20; i++) {
        void **_MergedGlobals = (void **)aarch64_emulate_adrp_add(mainBundleImpl[i], mainBundleImpl[i+1], (uint64_t)&mainBundleImpl[i]);
        if (!_MergedGlobals) continue;

        // In iOS 17, adrp+add gives _MergedGlobals+4, so it uses ldur instruction instead of ldr
        if ((mainBundleImpl[i+4] & 0xFF000000) == 0xF8000000) {
            uint64_t ptr = (uint64_t)_MergedGlobals - 4;
            _MergedGlobals = (void **)ptr;
        }

        for (int mgIdx = 0; mgIdx < 20; mgIdx++) {
            if (_MergedGlobals[mgIdx] == (__bridge void *)NSBundle.mainBundle) {
                _MergedGlobals[mgIdx] = (__bridge void *)newBundle;
                break;
            }
        }
    }

    assert(![NSBundle.mainBundle.executablePath isEqualToString:oldPath]);
}

typedef struct {
    void *gap_0x0[2];                  // 0x00, 0x08
    char *mainExecutablePath_old;      // 0x10
    void *gap_0x18;                    // 0x18
    char *mainExecutablePath_18_4;     // 0x20
    size_t mainExecutablePathLen_27_0; // 0x28
} DyldConfig;
typedef struct {
    void *gap_0x0;
    DyldConfig *dyldConfig;
} DyldAPI;

int hook__NSGetExecutablePath_overwriteExecPath(DyldAPI* dyldApiInstancePtr, char* newPath, uint32_t* bufsize) {
    assert(dyldApiInstancePtr != 0);
    DyldConfig* dyldConfig = dyldApiInstancePtr->dyldConfig;
    assert(dyldConfig != 0);
    
    char** mainExecutablePathPtr = 0;
    // mainExecutablePath is at 0x10 for iOS 15~18.3.2, 0x20 for iOS 18.4+
    if(dyldConfig->mainExecutablePath_old != 0 && dyldConfig->mainExecutablePath_old[0] == '/') {
        mainExecutablePathPtr = &(dyldConfig->mainExecutablePath_old);
    } else if (dyldConfig->mainExecutablePath_18_4 != 0 && dyldConfig->mainExecutablePath_18_4[0] == '/') {
        mainExecutablePathPtr = &(dyldConfig->mainExecutablePath_18_4);
    } else {
        NSLog(@"[LCBootstrap] no supported dyld executable-path field was found");
        return -1;
    }

    kern_return_t ret = vm_protect(mach_task_self(), (mach_vm_address_t)dyldConfig, sizeof(*dyldConfig), false, PROT_READ | PROT_WRITE | VM_PROT_COPY);
    if(ret != KERN_SUCCESS) {
        NSLog(@"[LCBootstrap] vm_protect denied dyld configuration update: %d", ret);
        return -1;
    }
    *mainExecutablePathPtr = newPath;
    
    // in iOS 27, the length is also cached, it's at +0x28
    if(@available(iOS 27.0, *)) {
        dyldConfig->mainExecutablePathLen_27_0 = strlen(newPath);
    }
    
    ret = vm_protect(mach_task_self(), (mach_vm_address_t)dyldConfig, sizeof(*dyldConfig), false, PROT_READ);
    if(ret != KERN_SUCCESS) {
        NSLog(@"[LCBootstrap] failed to restore dyld configuration read-only protection: %d", ret);
        abort();
    }

    return 0;
}

BOOL overwriteExecPath(const char *newExecPath) {
    // dyld4 stores executable path in a different place (iOS 15.0 +)
    // https://github.com/apple-oss-distributions/dyld/blob/ce1cc2088ef390df1c48a1648075bbd51c5bbc6a/dyld/DyldAPIs.cpp#L802
    int (*orig__NSGetExecutablePath)(void* dyldPtr, char* buf, uint32_t* bufsize);
    if (!performHookDyldApi("_NSGetExecutablePath", 2, (void**)&orig__NSGetExecutablePath, hook__NSGetExecutablePath_overwriteExecPath)) return NO;
    int result = _NSGetExecutablePath((char*)newExecPath, NULL);
    // put the original function back
    BOOL restored = performHookDyldApi("_NSGetExecutablePath", 2, (void**)&orig__NSGetExecutablePath, orig__NSGetExecutablePath);
    return result == 0 && restored;
}

static void *getAppEntryPoint(void *handle) {
    uint32_t entryoff = 0;
    const struct mach_header_64 *header = (struct mach_header_64 *)getGuestAppHeader();
    uint8_t *imageHeaderPtr = (uint8_t*)header + sizeof(struct mach_header_64);
    struct load_command *command = (struct load_command *)imageHeaderPtr;
    for(int i = 0; i < header->ncmds; ++i) {
        if(command->cmd == LC_MAIN) {
            struct entry_point_command ucmd = *(struct entry_point_command *)imageHeaderPtr;
            entryoff = ucmd.entryoff;
            break;
        }
        imageHeaderPtr += command->cmdsize;
        command = (struct load_command *)imageHeaderPtr;
    }
    assert(entryoff > 0);
    return (void *)header + entryoff;
}

NSString *LCRunGuestExtension(NSDictionary *request, int argc, char *argv[], char *envp[], char *apple[]) {
    lcMainBundle = NSBundle.mainBundle;
    lcUserDefaults = NSUserDefaults.standardUserDefaults;
    [LCSharedUtils certificatePassword];
    isLiveProcess = true;
    lcAppUrlScheme = @"liveprocess";
    lcSharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:LCSharedUtils.appGroupID];
    lcAppGroupPath = [request[@"appGroupPath"] length] ? request[@"appGroupPath"] : nil;
    guestAppInfo = request[@"guestAppInfo"];
    guestContainerInfo = request[@"guestContainerInfo"];

    static NSMutableArray<NSURL *> *accessedURLs;
    accessedURLs = [NSMutableArray array];
    for (NSData *bookmark in request[@"bookmarks"]) {
        NSError *error = nil;
        BOOL stale = NO;
        NSURL *url = [NSURL URLByResolvingBookmarkData:bookmark options:0 relativeToURL:nil bookmarkDataIsStale:&stale error:&error];
        if (!url || ![url startAccessingSecurityScopedResource]) {
            return error.localizedDescription ?: @"Unable to access the guest extension or its container";
        }
        [accessedURLs addObject:url];
    }
    NSString *bundlePath = request[@"bundlePath"];
    NSString *homePath = request[@"containerPath"];
    NSString *lcHomePath = request[@"lcHomePath"];

    NSBundle *bundle = [NSBundle bundleWithPath:bundlePath];

    lcGuestAppId = bundle.bundleIdentifier;
    NSString *originalHome = NSHomeDirectory();
    setenv("LP_HOME_PATH", originalHome.fileSystemRepresentation, 1);
    setenv("LC_HOME_PATH", lcHomePath.fileSystemRepresentation, 1);
    setenv("HOME", homePath.fileSystemRepresentation, 1);
    setenv("CFFIXED_USER_HOME", homePath.fileSystemRepresentation, 1);
    setenv("TMPDIR", [[homePath stringByAppendingPathComponent:@"tmp"] stringByAppendingString:@"/"].fileSystemRepresentation, 1);
    overwriteMainNSBundle(bundle);
    overwriteMainCFBundle();
    const char *executablePath = strdup(bundle.executablePath.fileSystemRepresentation);
    *_CFGetProcessPath() = executablePath;
    if (!overwriteExecPath(executablePath)) return @"The OS denied the guest executable-path memory update.";
    NUDGuestHooksInit();
    NSFMGuestExtensionHooksInit(request[@"parentContainerPath"]);
    NSURLSCGuestHooksInit();
    GuestExtensionHooksInit();

    BOOL hasSignedGuestPackage = [guestAppInfo[@"ZagPresigned"] boolValue] && [guestAppInfo[@"dontSign"] boolValue];
    if (!LCSharedUtils.certificatePassword && !isSideStore && !hasSignedGuestPackage) {
        return @"Guest extensions require a package prepared and signed by Zag Store.";
    }
    DyldHooksInit(false, true, 0);
    appMainImageIndex = _dyld_image_count();
    __block void *handle = NULL;
    void (^load)(void) = ^{
        handle = dlopen_nolock(bundle.executablePath.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL | RTLD_FIRST);
    };
    NSDictionary *patchInfo = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"LCAppExtension.plist"]];
    if (@available(iOS 27.0, *)) {
        if ([patchInfo[@"segCountMismatch"] boolValue]) {
            return @"This guest executable has an unsupported Mach-O segment layout.";
        }
    }
    load();
    if (!handle) {
        const char *error = dlerror();
        return error ? @(error) : @"Unable to load the guest extension";
    }
    appExecutableHandle = handle;
    
    appMain = getAppEntryPoint(handle);
    if (!appMain) {
        return @"Could not find the main entry point";
    }
    appMain(argc, argv, envp);
    
    return nil;
}

// Zag Containers: a guest that was patched and signed off-device by the same team as this
// host runs JIT-less without the host holding any certificate. dyld still enforces the
// guest's code signature and team, so an unsigned or foreign guest fails to load.
static BOOL ZagIsPresignedGuest(NSString *selectedApp) {
    if (selectedApp.length == 0 || [selectedApp containsString:@"/"] || [selectedApp hasPrefix:@"."]) return NO;
    NSString *path = [NSString stringWithFormat:@"%s/Documents/Applications/%@/LCAppInfo.plist", getenv("LC_HOME_PATH"), selectedApp];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:path];
    return [info[@"ZagPresigned"] boolValue] && [info[@"dontSign"] boolValue];
}

static inline void LCStage(NSString *stage, NSString *detail) { if (isLiveProcess) LCRuntimeCheckpoint(stage, detail); }

// Seal sent by the integrated Store for this launch (LiveProcess main sets it
// from the validated request; never persisted).
static NSString *lcExpectedGuestBundleDigest = nil;
static NSDictionary *zagIntegratedLaunchRequest;
void LCSetIntegratedLaunchRequest(NSDictionary *request) {
    zagIntegratedLaunchRequest = [request copy];
}
void LCSetExpectedGuestBundleDigest(NSString *digest) {
    lcExpectedGuestBundleDigest = ZagIsGuestBundleDigest(digest) ? [digest copy] : nil;
}

// Passive observers in the runtime (not the guest): record the guest's own
// lifecycle milestones so a launch that stalls after main() is still located.
static void LCObserveGuestLifecycle(void) {
    NSDictionary<NSString *, NSString *> *stages = @{
        @"UIApplicationDidFinishLaunchingNotification": @"app-did-finish-launching",
        @"UISceneWillConnectNotification": @"scene-will-connect",
        @"UISceneDidActivateNotification": @"scene-did-activate",
        @"UIWindowDidBecomeVisibleNotification": @"window-visible",
        @"UIApplicationDidBecomeActiveNotification": @"app-did-become-active",
        @"UISceneDidEnterBackgroundNotification": @"scene-did-enter-background",
        @"UISceneDidDisconnectNotification": @"scene-did-disconnect",
        @"UIApplicationWillTerminateNotification": @"app-will-terminate",
    };
    static NSMutableSet *seen; seen = [NSMutableSet set];
    for (NSString *name in stages) {
        NSString *stage = stages[name];
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            BOOL repeatable = [stage isEqualToString:@"scene-did-enter-background"] || [stage isEqualToString:@"scene-did-activate"];
            @synchronized (seen) {
                if (!repeatable && [seen containsObject:stage]) return;
                [seen addObject:stage];
            }
            LCRuntimeCheckpoint(stage, NSStringFromClass([note.object class]));
            if ([stage isEqualToString:@"window-visible"] && [seen containsObject:@"scene-did-activate"]) LCRuntimeCheckpointLaunchCompleted();
            if ([stage isEqualToString:@"scene-did-activate"] && [seen containsObject:@"window-visible"]) LCRuntimeCheckpointLaunchCompleted();
        }];
    }
}

// Runtime hooks are required, not best effort: a symbol pointer that could not
// be updated (for example a TPRO-protected page, which is never circumvented)
// leaves that image unhooked. Refuse the launch before guest code runs.
static NSString *LCRequiredHookFailure(NSString *phase) {
    uint32_t denied = litehook_denied_update_count();
    if (denied == 0) return nil;
    return [NSString stringWithFormat:@"A required runtime hook could not be installed %@ (%u symbol pointer update%@ denied, last in %s, result %d). The launch was stopped before any guest code ran.",
            phase, denied, denied == 1 ? @"" : @"s", litehook_last_denied_section(), litehook_last_denied_result()];
}

// After the guest's main() has started there is no safe way back: an image
// loaded later that cannot be hooked ends the process (fail closed), with the
// reason recorded first. Plain C only: this can run inside dyld's callback.
static void LCRequiredHookDeniedAfterLaunch(uint32_t count) {
    char detail[160];
    snprintf(detail, sizeof(detail), "symbol pointer update denied after guest start (%u total, last in %s, result %d)",
             count, litehook_last_denied_section(), litehook_last_denied_result());
    LCRuntimeCheckpointC("required-hook-denied", detail);
    abort();
}

static NSString* invokeAppMain(NSString *selectedApp, NSString *selectedContainer, int argc, char *argv[]) {
    NSString *appError = nil;
    LCStage(@"guest-preparing", selectedApp);
    if([[lcUserDefaults objectForKey:@"LCWaitForDebugger"] boolValue]) {
        sleep(100);
    }
    // Integrated Zag Store: the guest exists only as the sealed launch copy in
    // the runtime App Group; the private copy is not reachable from here. Its
    // presigned flags are checked after the seal is verified (below).
    BOOL zagSealedBundle = isLiveProcess && !isSideStore && LCSharedUtils.isServingIntegratedZagStore;
    if (!zagSealedBundle && !LCSharedUtils.certificatePassword && !isSideStore && !ZagIsPresignedGuest(selectedApp)) {
#if !TARGET_OS_SIMULATOR
        if(@available(iOS 26.0 ,*))  {
            return @"This app needs a signed update. Prepare it again in Zag Store using the host signing identity. Keep the existing app and profiles.";
        }
#endif
        // First of all, let's check if we have JIT
        for (int i = 0; i < 10 && !checkJITEnabled(); i++) {
            usleep(1000*100);
        }
        if (!checkJITEnabled()) {
            appError = @"This app needs a signed update. Prepare it again in Zag Store using the host signing identity. Keep the existing app and profiles.";
            return appError;
        }
    }

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *docPath = [NSString stringWithFormat:@"%s/Documents", getenv("LC_HOME_PATH")];
    
    NSURL *appGroupFolder = nil;
    
    NSString *bundlePath = 0;
    // Integrated Zag Store: the guest bundle exists only as the sealed launch
    // copy in the runtime App Group (an entitled location dyld may map from);
    // its data stays in the Store's private container (scoped bookmark).
    if (zagSealedBundle) {
        NSURL *root = LCSharedUtils.zagRuntimeGuestBundleRoot;
        if (!root) return @"The runtime App Group is unavailable, so the guest cannot be loaded.";
        if (![selectedApp isKindOfClass:NSString.class] || [selectedApp containsString:@"/"] || [selectedApp hasPrefix:@"."]) {
            return @"The requested guest name is not valid.";
        }
        if (!lcExpectedGuestBundleDigest) return @"The launch carried no guest bundle seal.";
        appGroupFolder = root.URLByDeletingLastPathComponent;
        bundlePath = [root URLByAppendingPathComponent:selectedApp].path;
        isSharedBundle = true;
        NSString *sealFailure = nil;
        NSDictionary *seal = ZagGuestBundleInventory(bundlePath, &sealFailure);
        if (!seal) {
            LCStage(@"guest-bundle-rejected", sealFailure);
            return [NSString stringWithFormat:@"The guest's launch copy could not be verified (%@). Launch it again from Zag Store.", sealFailure];
        }
        if (![seal[@"digest"] isEqualToString:lcExpectedGuestBundleDigest]) {
            LCStage(@"guest-bundle-rejected", [NSString stringWithFormat:@"seal %@ expected %@",
                [seal[@"digest"] substringToIndex:12], [lcExpectedGuestBundleDigest substringToIndex:12]]);
            return @"The guest's launch copy changed after Zag Store verified it. Nothing was loaded; launch it again from Zag Store.";
        }
        LCStage(@"guest-bundle-verified", [NSString stringWithFormat:@"app group copy, seal %@, %lu files",
            [lcExpectedGuestBundleDigest substringToIndex:12], (unsigned long)[seal[@"files"] count]]);
        guestAppInfo = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:ZagGuestSettingsFile]];
        // Store-prepared guests only, read from the settings the seal just
        // verified. These flags only select the presigned route: the seal and
        // the system's code-signature enforcement at load stay mandatory.
        if (![guestAppInfo[@"ZagPresigned"] boolValue] || ![guestAppInfo[@"dontSign"] boolValue]) {
            LCStage(@"guest-bundle-rejected", @"verified settings do not mark a Store-signed guest");
            return @"This app needs a signed update. Prepare it again in Zag Store using the host signing identity. Keep the existing app and profiles.";
        }
    } else if(!isSideStore) {
        bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", docPath, selectedApp];
    } else if (isLiveProcess) {
        bundlePath = [[NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"Frameworks/SideStoreApp.framework"] path];
    } else {
        bundlePath = [[NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Frameworks/SideStoreApp.framework"] path];
    }
    

    if (!zagSealedBundle) guestAppInfo = [NSDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/LCAppInfo.plist", bundlePath]];

    // not found locally, let's look for the app in shared folder
    if(!guestAppInfo && !zagSealedBundle) {
        NSURL *appGroupPath = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
        appGroupFolder = [appGroupPath URLByAppendingPathComponent:@"LiveContainer"];
        bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", appGroupFolder.path, selectedApp];
        guestAppInfo = [NSDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/LCAppInfo.plist", bundlePath]];
        isSharedBundle = true;
    }
    
    if(!guestAppInfo) {
        return @"App bundle not found! Unable to read LCAppInfo.plist.";
    }
    
    if (zagSealedBundle && [guestAppInfo[@"doUseLCBundleId"] boolValue]) {
        // That option rewrites Info.plist inside the sealed bundle.
        return @"This app is set to use Zag Store's bundle identifier, which isn't supported for sealed apps.";
    }
    if([guestAppInfo[@"doUseLCBundleId"] boolValue] ) {
        NSMutableDictionary* infoPlist = [NSMutableDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/Info.plist", bundlePath]];
        CFErrorRef error = NULL;
        void* taskSelf = SecTaskCreateFromSelf(NULL);
        CFTypeRef value = SecTaskCopyValueForEntitlement(taskSelf, CFSTR("application-identifier"), &error);
        CFRelease(taskSelf);
        if (value) {
            NSString *entStr = (__bridge NSString *)value;
            CFRelease(value);
            NSRange dotRange = [entStr rangeOfString:@"."];
            if (dotRange.location != NSNotFound) {
                NSString *expectedBundleId = [entStr substringFromIndex:dotRange.location + 1];
                if(![infoPlist[@"CFBundleIdentifier"] isEqualToString:expectedBundleId]) {
                    infoPlist[@"CFBundleIdentifier"] = expectedBundleId;
                    [infoPlist writeBinToFile:[NSString stringWithFormat:@"%@/Info.plist", bundlePath] atomically:YES];
                }
            }
        }
    }
    
    NSBundle *appBundle = [[NSBundle alloc] initWithPathForMainBundle:bundlePath];
    
    if(!appBundle) {
        return @"App not found";
    }
    
    // find container in Info.plist
    NSString* dataUUID = selectedContainer;
    if (zagSealedBundle && (![dataUUID isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:dataUUID])) {
        // The data folder comes only from the Store's request, never from the
        // settings file in the shared bundle.
        return @"The launch did not name a valid data profile.";
    }
    if(!dataUUID) {
        dataUUID = guestAppInfo[@"LCDataUUID"];
    }

    if(dataUUID == nil) {
        return @"Container not found!";
    }
    
    if(isLiveProcess && !isSideStore) {
        if (LCSharedUtils.isServingIntegratedZagStore) {
            lcAppUrlScheme = zagIntegratedLaunchRequest[@"hostUrlScheme"];
        } else {
            lcAppUrlScheme = [lcUserDefaults stringForKey:@"hostUrlScheme"];
            [lcUserDefaults removeObjectForKey:@"hostUrlScheme"];
        }
    }
    
    NSError *error;

    // Setup tweak loader
    NSString *tweakFolder = nil;
    if (isSharedBundle) {
        tweakFolder = [appGroupFolder.path  stringByAppendingPathComponent:@"Tweaks"];
    } else {
        tweakFolder = [docPath stringByAppendingPathComponent:@"Tweaks"];
    }
    setenv("LC_GLOBAL_TWEAKS_FOLDER", tweakFolder.UTF8String, 1);

    // Update TweakLoader symlink
    NSString *tweakLoaderPath = [tweakFolder stringByAppendingPathComponent:@"TweakLoader.dylib"];
    if (![fm fileExistsAtPath:tweakLoaderPath]) {
        remove(tweakLoaderPath.UTF8String);
        NSString *bundlePath = NSBundle.mainBundle.bundlePath;
        if([bundlePath hasSuffix:@"PlugIns/LiveProcess.appex"]) {
            // traverse back to LiveContainer.app
            bundlePath = bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        }
        NSString *target = [bundlePath stringByAppendingPathComponent:@"Frameworks/TweakLoader.dylib"];
        symlink(target.UTF8String, tweakLoaderPath.UTF8String);
    }

    // Never bypass dyld library validation. Managed guests are prepared and
    // signed by the containing Store before they reach this runtime process.
    bool isJitEnabled = checkJITEnabled();

    // Locate dyld image name address
    const char **path = _CFGetProcessPath();
    const char *oldPath = *path;
    
    // Overwrite @executable_path
    const char *appExecPath = appBundle.executablePath.fileSystemRepresentation;
    *path = appExecPath;
    if (!overwriteExecPath(appExecPath)) {
        *path = oldPath;
        return @"The OS denied the guest executable-path memory update.";
    }
    
    // Overwrite NSUserDefaults
    if([guestAppInfo[@"doUseLCBundleId"] boolValue]) {
        lcGuestAppId = guestAppInfo[@"LCOrignalBundleIdentifier"];
    } else {
        lcGuestAppId = appBundle.bundleIdentifier;
        
    }

    // Overwrite home and tmp path
    NSString *newHomePath = nil;
    NSArray<NSDictionary*>* containers = guestAppInfo[@"LCContainers"];
    NSURL* bookmarkURL = nil;

    // see if the container contains a bookmark. if so, resolve it and report error upon failure.
    if(containers && [containers isKindOfClass:NSArray.class]) {
        for(NSDictionary* container in containers){
            if(![container isKindOfClass:NSDictionary.class]) {
                continue;
            }
            if([container[@"folderName"] isEqualToString:dataUUID]) {
                NSData* bookmarkData = container[@"bookmarkData"];
                if (zagSealedBundle && bookmarkData) {
                    // External data storage is not used by the integrated Store; a
                    // bookmark here could redirect this guest's data elsewhere.
                    return @"This guest's settings name an external data location, which sealed guests do not use. Its data was not opened.";
                }
                if(bookmarkData && [bookmarkData isKindOfClass:NSData.class]) {
                    // we will be killed by watchdog before timedout, so we set this error beforehand.
                    [lcUserDefaults setObject:@"Bookmark resolution timed out. Is the data storage offline?" forKey:@"error"];
                    NSError* err = nil;
                    BOOL isStale = false;
                    bookmarkURL = [NSURL URLByResolvingBookmarkData:bookmarkData options:0 relativeToURL:nil bookmarkDataIsStale:&isStale error:&err];
                    bool access = [bookmarkURL startAccessingSecurityScopedResource];
                    if(!bookmarkURL || !access) {
                        return [@"Bookmark resolution failed or unable to access the container. You might need to readd the data storage. %@" stringByAppendingString:err.localizedDescription];
                    }
                    [lcUserDefaults removeObjectForKey:@"error"];
                }
                break;
            }
        }
    }
    
    if(isSideStore) {
        if(isLiveProcess) {
            newHomePath = [lcUserDefaults stringForKey:@"specifiedSideStoreContainerPath"];;
            [lcUserDefaults removeObjectForKey:@"specifiedSideStoreContainerPath"];
        } else {
            newHomePath = [docPath stringByAppendingPathComponent:@"SideStore"];
        }
    } else if (zagSealedBundle) {
        // Private data in the Store's container, reached through the scoped
        // bookmark the Store sent. Never the App Group.
        newHomePath = [NSString stringWithFormat:@"%@/Data/Application/%@", docPath, dataUUID];
    } else if (bookmarkURL) {
        newHomePath = bookmarkURL.path;
    } else if(isSharedBundle) {
        newHomePath = [NSString stringWithFormat:@"%@/Data/Application/%@", appGroupFolder.path, dataUUID];
        
    } else {
        newHomePath = [NSString stringWithFormat:@"%@/Data/Application/%@", docPath, dataUUID];
    }
    
    
    NSString *newTmpPath = [newHomePath stringByAppendingPathComponent:@"tmp"];
    remove(newTmpPath.UTF8String);
    symlink(getenv("TMPDIR"), newTmpPath.UTF8String);
    
    if([guestAppInfo[@"doSymlinkInbox"] boolValue]) {
        NSString* inboxSymlinkPath = [NSString stringWithFormat:@"%s/%@-Inbox", getenv("TMPDIR"), [appBundle bundleIdentifier]];
        NSString* inboxPath = [newHomePath stringByAppendingPathComponent:@"Inbox"];
        
        if (![fm fileExistsAtPath:inboxPath]) {
            [fm createDirectoryAtPath:inboxPath withIntermediateDirectories:YES attributes:nil error:&error];
        }
        if([fm fileExistsAtPath:inboxSymlinkPath]) {
            NSString* fileType = [fm attributesOfItemAtPath:inboxSymlinkPath error:&error][NSFileType];
            if(fileType == NSFileTypeDirectory) {
                NSArray* contents = [fm contentsOfDirectoryAtPath:inboxSymlinkPath error:&error];
                for(NSString* content in contents) {
                    [fm moveItemAtPath:[inboxSymlinkPath stringByAppendingPathComponent:content] toPath:[inboxPath stringByAppendingPathComponent:content] error:&error];
                }
                [fm removeItemAtPath:inboxSymlinkPath error:&error];
            }
        }
        

        symlink(inboxPath.UTF8String, inboxSymlinkPath.UTF8String);
    } else {
        NSString* inboxSymlinkPath = [NSString stringWithFormat:@"%s/%@-Inbox", getenv("TMPDIR"), [appBundle bundleIdentifier]];
        NSDictionary* targetAttribute = [fm attributesOfItemAtPath:inboxSymlinkPath error:&error];
        if(targetAttribute) {
            if(targetAttribute[NSFileType] == NSFileTypeSymbolicLink) {
                [fm removeItemAtPath:inboxSymlinkPath error:&error];
            }
        }

    }
    
    setenv("CFFIXED_USER_HOME", newHomePath.UTF8String, 1);
    setenv("HOME", newHomePath.UTF8String, 1);
    // we don't change TMP's env in case some apps clear cache by directly deleting the tmp folder,
    // which if symlinked, the new tmp cannot be recreated (#1040, #1125) or the app may camplain about the tmp folder being a symlimk (#884)

    // Setup directories
    NSArray *dirList = @[@"Library/Caches", @"Library/Cookies", @"Documents", @"SystemData"];
    for (NSString *dir in dirList) {
        NSString *dirPath = [newHomePath stringByAppendingPathComponent:dir];
        [fm createDirectoryAtPath:dirPath withIntermediateDirectories:YES attributes:nil error:nil];
    }
    
    NSString* containerInfoPath = [newHomePath stringByAppendingPathComponent:@"LCContainerInfo.plist"];
    guestContainerInfo = [NSDictionary dictionaryWithContentsOfFile:containerInfoPath];
    
    [LCSharedUtils setContainerUsingByLC:lcAppUrlScheme folderName:dataUUID auditToken:0];

    // Overwrite NSBundle
    overwriteMainNSBundle(appBundle);

    // Overwrite CFBundle
    overwriteMainCFBundle();

    // Overwrite executable info
    if(!appBundle.executablePath) {
        return @"App's executable path not found. Please try force re-signing or reinstalling this app.";
    }

    NSMutableArray<NSString *> *objcArgv = NSProcessInfo.processInfo.arguments.mutableCopy;
    objcArgv[0] = appBundle.executablePath;
    [NSProcessInfo.processInfo performSelector:@selector(setArguments:) withObject:objcArgv];
    NSProcessInfo.processInfo.processName = appBundle.infoDictionary[@"CFBundleExecutable"];
    *_CFGetProgname() = NSProcessInfo.processInfo.processName.UTF8String;
    Class swiftNSProcessInfo = NSClassFromString(@"_NSSwiftProcessInfo");
    if(swiftNSProcessInfo) {
        // Swizzle the arguments method to return the ObjC arguments
        SEL selector = @selector(arguments);
        method_setImplementation(class_getInstanceMethod(swiftNSProcessInfo, selector), class_getMethodImplementation(NSProcessInfo.class, selector));
    }
    
    // hook NSUserDefault before running libraries' initializers
    NUDGuestHooksInit();
    if ([guestAppInfo[@"helperProcessesSupport"] boolValue]) {
        NSExtensionGuestHooksInit(appBundle.bundleURL, [NSURL fileURLWithPath:newHomePath isDirectory:YES]);
    }
    if(!isSideStore) {
        SecItemGuestHooksInit();
        NSFMGuestHooksInit();
        initDead10ccFix();
        extern BOOL isolateAppGroup;
        LCStage(@"guest-app-group-data", isolateAppGroup ? @"redirected into the guest's private data folder"
                                                        : @"shared runtime App Group location");
    }
    if(isLiveProcess) {
        NSURLSCGuestHooksInit();
    }
    // ignore setting handler from guest app
    litehook_rebind_symbol(LITEHOOK_REBIND_GLOBAL, NSSetUncaughtExceptionHandler, hook_do_nothing, nil);
    
    BOOL hookDlopen = !isSideStore && !isSharedBundle && LCSharedUtils.certificatePassword && isLiveProcess;
    DyldHooksInit([guestAppInfo[@"hideLiveContainer"] boolValue], hookDlopen, [guestAppInfo[@"spoofSDKVersion"] unsignedIntValue]);
    LCStage(@"dyld-hooks-installed", [NSString stringWithFormat:@"%@; %u symbol pointer updates denied",
        hookDlopen ? @"sandbox mmap workaround active" : @"sandbox mmap workaround inactive", litehook_denied_update_count()]);
    
    if([guestContainerInfo[@"spoofIdentifierForVendor"] boolValue]) {
        NSString* idForVendorStr = guestContainerInfo[@"spoofedIdentifierForVendor"];
        if([idForVendorStr isKindOfClass:NSString.class]) {
            NSUUID* idForVendorUUID = [[NSUUID UUID] initWithUUIDString:idForVendorStr];
            if(idForVendorUUID) {
                IDFVHookInit(idForVendorUUID);
            }
        }
    }
    
    bool is32bit = [guestAppInfo[@"is32bit"] boolValue];
    if(is32bit) {
        [lcUserDefaults removeObjectForKey:@"LC32BitTranslationLayerLogFile"];
        if (!isJitEnabled) {
            return @"JIT is required to run 32-bit apps.";
        }
        
        NSString *selected32BitLayer = guestAppInfo[@"selected32BitEmulator"] ?: [lcSharedDefaults stringForKey:@"LCSelected32BitEmulator"];
        if(selected32BitLayer.length == 0) {
            appError = @"No 32-bit emulator selected";
            NSLog(@"[LCBootstrap] %@", appError);
            *path = oldPath;
            return appError;
        }
        NSBundle *selected32bitLayerBundle = [NSBundle bundleWithPath:[NSString stringWithFormat:@"%@/Applications/%@", docPath, selected32BitLayer]];
        if(!selected32bitLayerBundle) {
            selected32bitLayerBundle = [NSBundle bundleWithPath:[NSString stringWithFormat:@"%@/Applications/%@", appGroupFolder.path, selected32BitLayer]];
        }
        if(!selected32bitLayerBundle) {
            appError = @"The specified 32-bit emulator app is not found";
            NSLog(@"[LCBootstrap] %@", appError);
            *path = oldPath;
            return appError;
        }
        // maybe need to save selected32bitLayerBundle to static variable?
        appExecPath = strdup(selected32bitLayerBundle.executablePath.UTF8String);
        if (!overwriteExecPath(appExecPath)) {
            appError = @"The OS denied the guest executable-path memory update.";
            *path = oldPath;
            return appError;
        }
    }
    if(![guestAppInfo[@"dontInjectTweakLoader"] boolValue]) {
        tweakLoaderLoaded = true;
    }
    
    // Preload executable to bypass RT_NOLOAD
    appMainImageIndex = _dyld_image_count();
    __block void *appHandle = 0;
    void (^dlopenBlock)(void) = ^{
        appHandle = dlopen_nolock(appExecPath, RTLD_LAZY|RTLD_GLOBAL|RTLD_FIRST);
    };
    
    BOOL is27up = false;
    if(@available(iOS 27, *)) { is27up = true; }
    if(is27up && [guestAppInfo[@"segCountMismatch"] boolValue]) {
        appError = @"This guest executable has an unsupported Mach-O segment layout.";
        *path = oldPath;
        return appError;
    }
    NSString *hookFailure = LCRequiredHookFailure(@"while preparing the runtime");
    if (hookFailure) {
        LCStage(@"required-hook-denied", hookFailure);
        *path = oldPath;
        return hookFailure;
    }
    LCStage(@"guest-executable-loading", nil);
    dlopenBlock();

    appExecutableHandle = appHandle;
    const char *dlerr = dlerror();
    LCStage(appHandle ? @"guest-executable-loaded" : @"guest-executable-load-failed", dlerr ? @(dlerr) : nil);
    
    if (!appHandle || (uint64_t)appHandle > 0xf00000000000) {
        if (dlerr) {
            appError = @(dlerr);
        } else {
            appError = @"dlopen: an unknown error occurred";
        }
        NSLog(@"[LCBootstrap] %@", appError);
        *path = oldPath;
        return appError;
    }
    
    if([guestAppInfo[@"dontInjectTweakLoader"] boolValue] && ![guestAppInfo[@"dontLoadTweakLoader"] boolValue]) {
        tweakLoaderLoaded = true;
        if([guestAppInfo[@"hideLiveContainer"] boolValue]) {
            dlopen([lcMainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/TweakLoader.dylib"].UTF8String, RTLD_LAZY|RTLD_GLOBAL);
        } else {
            dlopen("@loader_path/../TweakLoader.dylib", RTLD_LAZY|RTLD_GLOBAL);
        }
    }
    
    if(isSideStore) {
        tweakLoaderLoaded = true;
        dlopen([lcMainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/TweakLoader.dylib"].UTF8String, RTLD_LAZY|RTLD_GLOBAL);
    }
    
    if(sideStoreExist) {
        if (!isLiveProcess && (isSideStore || ![guestAppInfo[@"dontInjectTweakLoader"] boolValue])) {
            dlopen([lcMainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/SideStoreSupport.framework/SideStoreSupport"].UTF8String, RTLD_LAZY);
        } else if (isLiveProcess && isSideStore) {
            dlopen([lcMainBundle.bundlePath stringByAppendingPathComponent:@"../../Frameworks/SideStoreSupport.framework/SideStoreSupport"].UTF8String, RTLD_LAZY);
        }
    }
    
    // Fix dynamic properties of some apps
    [NSUserDefaults performSelector:@selector(initialize)];

    // Attempt to load the bundle. 32-bit bundle will always fail because of 32-bit main executable, so ignore it
    if (!is32bit && ![appBundle loadAndReturnError:&error]) {
        appError = error.localizedDescription;
        NSLog(@"[LCBootstrap] loading bundle failed: %@", error);
        *path = oldPath;
        return appError;
    }
    NSLog(@"[LCBootstrap] loaded bundle");
    LCStage(@"guest-bundle-loaded", nil);

    // Find main()
    appMain = getAppEntryPoint(appHandle);
    if (!appMain) {
        appError = @"Could not find the main entry point";
        NSLog(@"[LCBootstrap] %@", appError);
        *path = oldPath;
        return appError;
    }

    // Go!
    NSLog(@"[LCBootstrap] jumping to main %p", appMain);
    if (isLiveProcess) LCObserveGuestLifecycle();
    // Global rebinds were applied to the guest executable and its libraries as
    // they loaded; all of them must have succeeded.
    NSString *guestHookFailure = LCRequiredHookFailure(@"in the guest's images");
    if (guestHookFailure) {
        LCStage(@"required-hook-denied", guestHookFailure);
        *path = oldPath;
        return guestHookFailure;
    }
    if (isLiveProcess) litehook_set_denied_update_handler(LCRequiredHookDeniedAfterLaunch);
    LCStage(@"guest-main-called", nil);
    int ret;
    if(!is32bit) {
        argv[0] = (char *)appExecPath;
        ret = appMain(argc, argv, environ);
    } else {
        char *argv32[] = {(char*)appExecPath, (char*)*path, NULL};
        ret = appMain(sizeof(argv32)/sizeof(*argv32) - 1, argv32, environ);
    }
    return [NSString stringWithFormat:@"App returned from its main function with code %d.", ret];
}

static void exceptionHandler(NSException *exception) {
    NSString *error = [NSString stringWithFormat:@"%@\nCall stack: %@", exception.reason, exception.callStackSymbols];
    LCStage(@"uncaught-exception", [NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]);
    if(isLiveProcess) {
        NSExtensionContext *context = [NSClassFromString(@"LiveProcessHandler") extensionContext];
        [context cancelRequestWithError:[NSError errorWithDomain:@"LiveProcess" code:1 userInfo:@{NSLocalizedDescriptionKey: error}]];
    } else {
        [lcUserDefaults setObject:error forKey:@"error"];
    }
}

// LiveProcess only: hand a launch failure to LiveProcess's terminal path, which
// reports it to the host and exits. Never returns into libxpc's _xpc_objc_uimain.
static void LCFailLiveProcessLaunch(NSInteger code, NSString *reason) {
    Class handler = NSClassFromString(@"LiveProcessHandler");
    SEL fail = NSSelectorFromString(@"failLaunchWithCode:reason:");
    if ([handler respondsToSelector:fail]) {
        ((void (*)(id, SEL, NSInteger, NSString *))objc_msgSend)(handler, fail, code, reason);
    }
    exit(1);
}

// Integrated Store: the Store's own main() runs instead of LiveContainerMain,
// so the host-side globals the LiveProcess launcher reads are set here. This
// initialises state only; it never selects or executes a guest in this process.
BOOL LCPrepareIntegratedHostRuntime(void) {
    if (![LCSharedUtils isIntegratedZagStore] || ![LCSharedUtils zagRuntimeGuestBundleRoot]) return NO;
    static BOOL prepared = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *scheme = nil;
        for (NSDictionary *type in NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"]) {
            if (![type isKindOfClass:NSDictionary.class]) continue;
            for (NSString *candidate in type[@"CFBundleURLSchemes"]) {
                // The install-specific reply scheme, never the shared "feather"/"zagstore".
                if ([candidate isKindOfClass:NSString.class] && [candidate hasPrefix:@"zagstore-"]) { scheme = candidate; break; }
            }
            if (scheme) break;
        }
        if (!scheme || !NSBundle.mainBundle.bundleIdentifier) return;
        lcMainBundle = NSBundle.mainBundle;
        lcUserDefaults = NSUserDefaults.standardUserDefaults;
        lcSharedDefaults = LCMakeSharedDefaults();   // Store-private: see LCMakeSharedDefaults
        lcAppGroupPath = [[NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]] path];
        lcAppUrlScheme = scheme;
        isLiveProcess = false;
        setenv("LC_HOME_PATH", getenv("HOME"), 0);
        prepared = YES;
    });
    return prepared;
}

int LiveContainerMain(int argc, char *argv[]) {
    lcMainBundle = [NSBundle mainBundle];
    lcUserDefaults = NSUserDefaults.standardUserDefaults;
    
    lcSharedDefaults = [[NSUserDefaults alloc] initWithSuiteName: [LCSharedUtils appGroupID]];
    lcAppUrlScheme = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"][0][@"CFBundleURLSchemes"][0];
    lcAppGroupPath = [[NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[NSClassFromString(@"LCSharedUtils") appGroupID]] path];
    isLiveProcess = [lcAppUrlScheme isEqualToString:@"liveprocess"];
    setenv("LC_HOME_PATH", getenv("HOME"), 0);

    BOOL zagIntegratedRequest = LCSharedUtils.isServingIntegratedZagStore;
    NSString *selectedApp = zagIntegratedRequest ? zagIntegratedLaunchRequest[@"selected"] : [lcUserDefaults stringForKey:@"selected"];
    NSString *selectedContainer = zagIntegratedRequest ? zagIntegratedLaunchRequest[@"selectedContainer"] : [lcUserDefaults stringForKey:@"selectedContainer"];
    NSString *launchUrl = zagIntegratedRequest ? zagIntegratedLaunchRequest[@"launchAppUrlScheme"] : nil;
    if (!zagIntegratedRequest) do {
        if(selectedApp) {
            launchUrl = [lcUserDefaults stringForKey:@"launchAppUrlScheme"];
            break;
        }
        // check launch task in shared defaults
        NSString* scheemFromLaunchExtension = [lcSharedDefaults stringForKey:@"LCLaunchExtensionScheme"];
        if(![scheemFromLaunchExtension isEqualToString:lcAppUrlScheme]) break;
        NSString* selectedAppFromLaunchExtension = [lcSharedDefaults stringForKey:@"LCLaunchExtensionBundleID"];
        if(!selectedAppFromLaunchExtension) break;
        NSDate* launchDate = [lcSharedDefaults objectForKey:@"LCLaunchExtensionLaunchDate"];
        NSTimeInterval secondsSinceDate = [launchDate timeIntervalSinceNow];
        if (secondsSinceDate >= 0 || secondsSinceDate < -3.0) break;
        
        selectedApp = selectedAppFromLaunchExtension;
        selectedContainer = [lcSharedDefaults stringForKey:@"LCLaunchExtensionContainerName"];
        launchUrl = [lcSharedDefaults stringForKey:@"LCLaunchExtensionLaunchURL"];
        
        [lcSharedDefaults removeObjectForKey:@"LCLaunchExtensionBundleID"];
        if (selectedContainer) [lcSharedDefaults removeObjectForKey:@"LCLaunchExtensionContainerName"];
        if (launchUrl) [lcSharedDefaults removeObjectForKey:@"LCLaunchExtensionLaunchURL"];
    } while (0);
    
    NSString* lastLaunchDataUUID;
    if(!isLiveProcess) {
        lastLaunchDataUUID = [lcUserDefaults objectForKey:@"lastLaunchDataUUID"];
    } else {
        lastLaunchDataUUID = selectedContainer;
    }
    
    // we put all files in app group after fixing 0xdead10cc. This call is here in case user upgraded lc with app's data in private Library/SharedDocuments
    if (!zagIntegratedRequest) [LCSharedUtils moveSharedAppFolderBack];
    
    if(lastLaunchDataUUID && !zagIntegratedRequest) {
        NSString* lastLaunchType = [lcUserDefaults objectForKey:@"lastLaunchType"];
        NSString* preferencesTo;
        if([lastLaunchType isEqualToString:@"Shared"]) {
            preferencesTo = [LCSharedUtils.appGroupPath.path stringByAppendingPathComponent:[NSString stringWithFormat:@"LiveContainer/Data/Application/%@/Library/Preferences", lastLaunchDataUUID]];
        } else {
            NSString *docPath = [NSString stringWithFormat:@"%s/Documents", getenv("LC_HOME_PATH")];
            preferencesTo = [docPath stringByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@/Library/Preferences", lastLaunchDataUUID]];
        }
        // recover preferences
        // this is not needed anymore, it's here for backward competability
        [LCSharedUtils dumpPreferenceToPath:preferencesTo dataUUID:lastLaunchDataUUID];
        if(!isLiveProcess) {
            [lcUserDefaults removeObjectForKey:@"lastLaunchDataUUID"];
            [lcUserDefaults removeObjectForKey:@"lastLaunchType"];
        }
    }
    // in case some weird apps remove the tmp folder
    [NSFileManager.defaultManager createDirectoryAtPath:@(getenv("TMPDIR")) withIntermediateDirectories:YES attributes:nil error:nil];
    
    if([selectedApp isEqualToString:@"ui"]) {
        selectedApp = nil;
        [lcUserDefaults removeObjectForKey:@"selected"];
        [lcUserDefaults removeObjectForKey:@"selectedContainer"];
    }
    
    if(isLiveProcess) {
        sideStoreExist = [NSFileManager.defaultManager fileExistsAtPath:[lcMainBundle.bundlePath stringByAppendingPathComponent:@"../../Frameworks/SideStoreApp.framework"]];
    } else {
        sideStoreExist = [NSFileManager.defaultManager fileExistsAtPath:[lcMainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/SideStoreApp.framework"]];
    }

    if(!zagIntegratedRequest && ([lcUserDefaults boolForKey:@"LCOpenSideStore"] || [selectedApp isEqualToString:@"builtinSideStore"])) {
        if(sideStoreExist) {
            isSideStore = true;
        } else {
            [lcUserDefaults setBool:NO forKey:@"LCOpenSideStore"];
        }
    }
    
    if(selectedApp && !isSideStore && !selectedContainer) {
        selectedContainer = [LCSharedUtils findDefaultContainerWithBundleId:selectedApp];
    }
    // Integrated requests are authorized by the Store's private registry.
    // The upstream shared lock file is guest-controlled and not authoritative.
    NSString* runningLC = zagIntegratedRequest ? nil : [LCSharedUtils getContainerUsingLCSchemeWithFolderName:selectedContainer];
    // if another instance is running, we just switch to that one, these should be called after uiapplication initialized
    // however if the running lc is liveprocess and current lc is livecontainer1 we just continue
    if(selectedApp && runningLC) {
        [lcUserDefaults removeObjectForKey:@"selected"];
        [lcUserDefaults removeObjectForKey:@"selectedContainer"];
        
        if([runningLC hasSuffix:@"liveprocess"]) {
            runningLC = runningLC.stringByDeletingPathExtension;
        }
        
        NSString* selectedAppBackUp = selectedApp;
        selectedApp = nil;
        dispatch_time_t delay = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC));
        dispatch_after(delay, dispatch_get_main_queue(), ^{
            // Base64 encode the data
            NSString* urlStr;
            if(selectedContainer) {
                urlStr = [NSString stringWithFormat:@"%@://livecontainer-launch?bundle-name=%@&container-folder-name=%@", runningLC, selectedAppBackUp, selectedContainer];
            } else {
                urlStr = [NSString stringWithFormat:@"%@://livecontainer-launch?bundle-name=%@", runningLC, selectedAppBackUp];
            }
            
            NSURL* url = [NSURL URLWithString:urlStr];
            if([[NSClassFromString(@"UIApplication") sharedApplication] canOpenURL:url]){
                [[NSClassFromString(@"UIApplication") sharedApplication] openURL:url options:@{} completionHandler:nil];
                
                NSString *launchUrl = [lcUserDefaults stringForKey:@"launchAppUrlScheme"];
                // also pass url scheme to another lc
                if(launchUrl) {
                    [lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];

                    // Base64 encode the data
                    NSData *data = [launchUrl dataUsingEncoding:NSUTF8StringEncoding];
                    NSString *encodedUrl = [data base64EncodedStringWithOptions:0];
                    
                    NSString* finalUrl = [NSString stringWithFormat:@"%@://open-url?url=%@", runningLC, encodedUrl];
                    NSURL* url = [NSURL URLWithString: finalUrl];
                    
                    [[NSClassFromString(@"UIApplication") sharedApplication] openURL:url options:@{} completionHandler:nil];

                }
            }
        });

    }
    NSSetUncaughtExceptionHandler(&exceptionHandler);
    if (selectedApp || isSideStore) {
        [lcUserDefaults removeObjectForKey:@"selected"];
        [lcUserDefaults removeObjectForKey:@"selectedContainer"];
        if(launchUrl) {
            lcLaunchURL = launchUrl;
            [lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
        }
        LCStage(@"runtime-selection", [NSString stringWithFormat:@"%@ in container %@", selectedApp, selectedContainer]);
        NSString *appError = invokeAppMain(selectedApp, selectedContainer, argc, argv);
        if (appError) {
            if(isLiveProcess) {
                // Guest initialisation failed (bundle, signature, dlopen, entry point).
                LCFailLiveProcessLaunch(1, [@"Guest initialisation failed: " stringByAppendingString:appError]);
            } else {
                [lcUserDefaults setObject:appError forKey:@"error"];
                // potentially unrecovable state, exit now
                return 1;
            }
        }
    }
    
    if(isLiveProcess) {
        NSLog(@"LiveProcess should not launch lcui!");
        LCFailLiveProcessLaunch(6, runningLC
            ? [NSString stringWithFormat:@"The guest container is already in use by %@", runningLC]
            : @"LiveProcess received no runnable guest selection");
    }
    
    // put back cookies
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *libraryURL = [fm URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject;;
    NSURL *cookies2URL = [libraryURL URLByAppendingPathComponent:@"Cookies2"];
    
    BOOL isDir = NO;
    if ([fm fileExistsAtPath:cookies2URL.path isDirectory:&isDir] && isDir) {
        NSError *error = nil;
        NSURL *cookiesURL  = [libraryURL URLByAppendingPathComponent:@"Cookies"];
        // Remove old Caches folder if exists
        if ([fm fileExistsAtPath:cookiesURL.path]) {
            if ([fm removeItemAtURL:cookiesURL error:&error]) {
                [fm moveItemAtURL:cookies2URL toURL:cookiesURL error:&error];
            } else{
                NSLog(@"Failed to remove old Cookies folder: %@", error);
            }
        }
    }
    
    void *LiveContainerSwiftUIHandle = dlopen("@executable_path/Frameworks/LiveContainerSwiftUI.framework/LiveContainerSwiftUI", RTLD_LAZY);
    NSCAssert(LiveContainerSwiftUIHandle, @"%s", dlerror());
    
    if(sideStoreExist) {
        void* sideStoreHandle = dlopen("@executable_path/Frameworks/SideStoreSupport.framework/SideStoreSupport", RTLD_LAZY);
    }

    if ([lcUserDefaults boolForKey:@"LCLoadTweaksToSelf"]) {
        NSString *tweakFolder = nil;
        if (isSharedBundle) {
            NSURL *appGroupPath = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
            tweakFolder = [appGroupPath.path stringByAppendingPathComponent:@"LiveContainer/Tweaks"];
        } else {
            NSString *docPath = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject.path;
            tweakFolder = [docPath stringByAppendingPathComponent:@"Tweaks"];
        }
        setenv("LC_GLOBAL_TWEAKS_FOLDER", tweakFolder.UTF8String, 1);
#if TARGET_OS_MACCATALYST || TARGET_OS_SIMULATOR
        extern void DyldHookLoadableIntoProcess(void);
        DyldHookLoadableIntoProcess();
#endif
        dlopen("@executable_path/Frameworks/TweakLoader.dylib", RTLD_LAZY);
    }

    int (*LiveContainerSwiftUIMain)(void) = dlsym(LiveContainerSwiftUIHandle, "main");
    return LiveContainerSwiftUIMain();

}
