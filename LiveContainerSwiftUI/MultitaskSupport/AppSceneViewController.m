//
//  AppSceneView.m
//  LiveContainer
//
//  Created by s s on 2025/5/17.
//
#import "AppSceneViewController.h"
#import "DecoratedAppSceneViewController.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "../../LiveContainerSwiftUI/Utilities/LCUtils.h"
#import "PiPManager.h"
#import "Localization.h"
#import "LCSharedUtils.h"
#import "utils.h"
#import "UIKitPrivate+MultitaskSupport.h"

@interface AppSceneViewController()
@property int resizeDebounceToken;
@property CFTimeInterval lastResizeRequestTime;
@property CGPoint normalizedOrigin;
@property bool isNativeWindow;
@property NSUUID* identifier;
@end

@interface AppSceneViewController()
@property(nonatomic) UIWindowScene *hostScene;
@property(nonatomic) NSString *sceneID;
@property(nonatomic) NSExtension* extension;
@property(nonatomic) bool isAppTerminationCleanUpCalled;
@property(nonatomic) bool launchFailureReported;
@property(nonatomic) NSTimeInterval guestInitialisedAt;   // 0 until LiveProcess reports the guest initialised
@property(nonatomic) NSTimer *launchMonitor;
@property(nonatomic) NSDate *launchStarted;
@property(nonatomic) bool zagCloseRequested;
@property(nonatomic) bool zagRequestPending;
@property(nonatomic) BOOL zagPresentationVerified;
@property(nonatomic) NSUUID *zagAttemptID;
@property(nonatomic) NSString *zagSavedReport;
@property(nonatomic) BOOL zagOwnsProcess;
@property(nonatomic) bool launchTimeoutReported;
@property(nonatomic) UIView *launchStatusView;
@property(nonatomic) UILabel *launchStatusLabel;
@end

// LiveProcess records why it refused or failed a launch (see LiveProcess
// failLaunchWithCode:reason:). Accepted only for the exact pid, size-bounded,
// and used solely as display text.
static NSString *LCLiveProcessLaunchDiagnostic(pid_t pid) {
    NSURL *url = [[LCSharedUtils appGroupPath] URLByAppendingPathComponent:@"LiveContainer/LiveProcessLaunchDiagnostic.plist"];
    NSURL *specific = [LCRuntimeCheckpointDirectory() URLByAppendingPathComponent:[NSString stringWithFormat:@"lp-%d-failure.plist", pid]];
    NSData *data = specific ? [NSData dataWithContentsOfURL:specific options:0 error:nil] : nil;
    if (!data) data = url ? [NSData dataWithContentsOfURL:url options:0 error:nil] : nil;
    if (!data || data.length > 16384) return nil;
    NSDictionary *record = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nil error:nil];
    if (![record isKindOfClass:NSDictionary.class]) return nil;
    NSNumber *recordPid = record[@"pid"], *code = record[@"code"];
    NSString *reason = record[@"reason"];
    if (![recordPid isKindOfClass:NSNumber.class] || recordPid.intValue != pid ||
        ![code isKindOfClass:NSNumber.class] || ![reason isKindOfClass:NSString.class]) return nil;
    if (reason.length > 1024) reason = [reason substringToIndex:1024];
    return [NSString stringWithFormat:@"LiveProcess code %ld: %@", (long)code.integerValue, reason];
}

static NSString *ZagText(NSString *key, NSString *english);
static NSHashTable<AppSceneViewController *> *ZagSceneControllers(void);

@implementation AppSceneViewController


- (instancetype)initWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate {
    return [self initWithBundleId:bundleId dataUUID:dataUUID delegate:delegate launchURL:nil];
}
- (instancetype)initWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate launchURL:(NSString*)launchURL {
    self = [super initWithNibName:nil bundle:nil];
    self.delegate = delegate;
    self.zagAttemptID = LCLaunchDiagnostics.currentAttemptID;
    self.dataUUID = dataUUID;
    self.bundleId = bundleId;
    self.scaleRatio = 1.0;
    self.isAppTerminationCleanUpCalled = false;
    self.isNativeWindow = !LCSharedUtils.isIntegratedZagStore && [NSUserDefaults.lcSharedDefaults integerForKey:@"LCMultitaskMode" ] == 1;
    if (LCSharedUtils.isIntegratedZagStore) [ZagSceneControllers() addObject:self];
    
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIKitFixesInit();
    });
    
    // init extension
    NSError* error = nil;
    _extension = [NSExtension extensionWithIdentifier:LCUtils.liveProcessBundleIdentifier error:&error];
    if(error) {
        [delegate appSceneVC:self didInitializeWithError:error];
        return nil;
    }
    _extension.preferredLanguages = @[];
    
    if (!NSUserDefaults.lcAppUrlScheme || !bundleId || !dataUUID) {
        [delegate appSceneVC:self didInitializeWithError:[NSError errorWithDomain:@"LiveProcess" code:10
            userInfo:@{NSLocalizedDescriptionKey: @"The Containers runtime is not initialised for this launch."}]];
        return nil;
    }
    NSExtensionItem *item = [NSExtensionItem new];
    NSMutableArray* bookmarks = [NSMutableArray array];
    NSMutableDictionary *userInfo = @{
        @"hostUrlScheme": NSUserDefaults.lcAppUrlScheme,
        @"selected": _bundleId,
        @"selectedContainer": _dataUUID,
        @"bookmarks": bookmarks,
        @"lcHomePath": NSHomeDirectory(),
    }.mutableCopy;
    
    NSString* launchAppUrlScheme = LCSharedUtils.isIntegratedZagStore ? launchURL : [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"];
    if (!LCSharedUtils.isIntegratedZagStore) [NSUserDefaults.lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
    if(launchAppUrlScheme) {
        [userInfo setValue:launchAppUrlScheme forKey:@"launchAppUrlScheme"];
    }
    
    NSURL *docURL = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
    if (LCSharedUtils.isIntegratedZagStore) {
        // Integrated Zag Store. LCSharePrivateDataWithLiveProcess is refused
        // permanently: it would expose this app's Documents (including signing
        // material) to guest code. The guest bundle is the sealed launch copy
        // in the runtime App Group; only its own data folder is bookmarked.
        if ([NSUserDefaults.standardUserDefaults objectForKey:@"LCSharePrivateDataWithLiveProcess"]) {
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"LCSharePrivateDataWithLiveProcess"];
            [self zagRecord:@"share-private-data-refused" detail:@"setting removed; never honoured in the integrated Store"];
        }
        NSString *digest = [LCSharedUtils zagTakePreparedGuestDigestForBundle:bundleId];
        if (!digest) {
            [delegate appSceneVC:self didInitializeWithError:[NSError errorWithDomain:@"LiveProcess" code:12
                userInfo:@{NSLocalizedDescriptionKey: @"The guest was not verified for this launch. Launch it again from Zag Store."}]];
            return nil;
        }
        NSURL *dataURL = [docURL URLByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@", dataUUID]];
        NSData *containerBookmark = [dataURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
        if (!containerBookmark) {
            [delegate appSceneVC:self didInitializeWithError:[NSError errorWithDomain:@"LiveProcess" code:13
                userInfo:@{NSLocalizedDescriptionKey: @"The guest's data profile could not be opened for this launch."}]];
            return nil;
        }
        [bookmarks addObject:containerBookmark];
        userInfo[@"bundleDigest"] = digest;
        [self zagRecord:@"launch-scope" detail:[NSString stringWithFormat:@"sealed app group bundle %@; 1 private data bookmark",
            [digest substringToIndex:12]]];
    } else if ([NSUserDefaults.standardUserDefaults boolForKey:@"LCSharePrivateDataWithLiveProcess"]) {
        NSData* bookmarkData = [docURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
        [bookmarks addObject:bookmarkData];
    } else {
        bool isSharedApp = false;
        NSBundle* bundle = [LCSharedUtils findBundleWithBundleId:bundleId isSharedAppOut:&isSharedApp];
        if (!bundle) {
            [delegate appSceneVC:self didInitializeWithError:[NSError errorWithDomain:@"LiveProcess" code:11
                userInfo:@{NSLocalizedDescriptionKey: @"The guest app bundle could not be found."}]];
            return nil;
        }
        // when mutlitask with private app, we can restrict its sandbox to only its own container
        if (!isSharedApp) {
            NSURL *dataURL = [docURL URLByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@", dataUUID]];
            NSURL *tweaksURL = [docURL URLByAppendingPathComponent:@"Tweaks"];
            [bookmarks addObject:[bundle.bundleURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0]];
            NSData* containerBookmark = [dataURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
            if(containerBookmark) {
                [bookmarks addObject:containerBookmark];
            }
            [bookmarks addObject:[tweaksURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0]];
        }
    }
    item.userInfo = userInfo;
    
    __weak typeof(self) weakSelf = self;
    [_extension setRequestCancellationBlock:^(NSUUID *uuid, NSError *error) {
        // The cancellation error comes from LiveProcess, where guest code runs.
        NSError *clean = [LCLaunchDiagnostics cleanedGuestError:error];
        [weakSelf zagRecord:@"liveprocess-cancelled" detail:clean.localizedDescription];
        [weakSelf reportLaunchFailure:clean];
    }];
    [_extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf zagRecord:@"liveprocess-interrupted" detail:@"connection to LiveProcess ended"];
        [weakSelf appTerminationCleanUp];
    }];
    [self zagRecord:@"extension-request-sent" detail:LCUtils.liveProcessBundleIdentifier];
    [self startLaunchMonitor];
    self.zagRequestPending = true;
    [_extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *identifier) {
        dispatch_async(dispatch_get_main_queue(), ^{
        self.zagRequestPending = false;
        if(identifier) {
            self.identifier = identifier;
            pid_t candidate = [self.extension pidForRequestIdentifier:self.identifier];
            BOOL reused = candidate <= 0;
            if (LCSharedUtils.isIntegratedZagStore) {
                for (AppSceneViewController *other in ZagSceneControllers().allObjects) {
                    if (other != self && other.pid == candidate && other.isAppRunning) reused = YES;
                }
                if ([LCSharedUtils zagRunningGuests][[NSString stringWithFormat:@"%d", candidate]]) reused = YES;
                if (reused) {
                    [self reportLaunchFailure:[NSError errorWithDomain:@"LiveProcess" code:6
                        userInfo:@{NSLocalizedDescriptionKey:@"The system did not provide an independent guest process. Close another app and try again."}]];
                    return;
                }
            }
            self.pid = candidate;
            self.zagOwnsProcess = YES;
            [MultitaskManager registerMultitaskContainerWithContainer:self.dataUUID];
            [LCLaunchDiagnostics setLiveProcessPID:self.pid attempt:self.zagAttemptID];
            if (LCSharedUtils.isIntegratedZagStore) [LCSharedUtils zagRegisterRunningGuestPID:self.pid bundle:self.bundleId];
            if (self.zagCloseRequested) {
                // Closed while starting (another app was opened): end it, don't show it.
                // The pid stays registered until the process is gone.
                [self zagRecord:@"closed-while-starting" detail:[NSString stringWithFormat:@"LiveProcess pid %d ended", self.pid]];
                [self.extension _kill:SIGKILL];
                [self appTerminationCleanUp];
                return;
            }
            [self zagRecord:@"extension-request-began" detail:[NSString stringWithFormat:@"LiveProcess pid %d", self.pid]];
            [delegate appSceneVC:self didInitializeWithError:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setUpAppPresenter];
            });
        } else {
            NSError* error = [NSError errorWithDomain:@"LiveProcess" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Failed to start app. Child process has unexpectedly crashed"}];
            [self zagRecord:@"extension-request-failed" detail:@"no request identifier"];
            [self zagFinish:@"failed: LiveProcess did not start (no request identifier)"];
            [delegate appSceneVC:self didInitializeWithError:error];
        }
        });
    }];
    
    return self;
}

- (void)setUpAppPresenter {
    if (LCSharedUtils.isIntegratedZagStore && (self.zagCloseRequested || self.isAppTerminationCleanUpCalled || !self.zagOwnsProcess)) return;
    RBSProcessPredicate* predicate = [PrivClass(RBSProcessPredicate) predicateMatchingIdentifier:@(self.pid)];
    FBProcessManager *manager = [PrivClass(FBProcessManager) sharedInstance];
    // At this point, the process is spawned and we're ready to create a scene to render in our app
    NSError *handleError = nil;
    RBSProcessHandle* processHandle = self.pid > 0 ? [PrivClass(RBSProcessHandle) handleForPredicate:predicate error:&handleError] : nil;
    if (!processHandle || !processHandle.identity) {
        [self zagRecord:@"presenter-process-gone" detail:[NSString stringWithFormat:@"pid %d; %@", self.pid, handleError.localizedDescription ?: @"no handle"]];
        // LiveProcess exits as soon as it rejects a launch (validation, signing
        // gate, bookmarks) or the guest fails to start. Its process identity
        // is then gone, and FrontBoard requires a live one to host a scene.
        // Report the failure; the cancellation block delivers LiveProcess's own
        // reason when it arrives.
        // Give LiveProcess's own cancellation a moment to arrive first.
        pid_t pid = self.pid;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1500 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            NSString *reported = LCLiveProcessLaunchDiagnostic(pid);
            NSString *message = [NSString stringWithFormat:@"The app process (pid %d) ended before its window could be shown. %@", pid,
                reported ?: @"It reported no reason, so it crashed or was terminated by the system; check for a LiveProcess crash report."];
            NSMutableDictionary *details = [@{NSLocalizedDescriptionKey: message} mutableCopy];
            if (handleError) details[NSUnderlyingErrorKey] = handleError;
            [self reportLaunchFailure:[NSError errorWithDomain:@"LiveProcess" code:12 userInfo:details]];
        });
        return;
    }
    [self zagRecord:@"presenter-process-alive" detail:[NSString stringWithFormat:@"pid %d", self.pid]];
    [manager registerProcessForAuditToken:processHandle.auditToken];
    UIApplicationSceneSpecification *specification = [UIApplicationSceneSpecification specification];
    
    void (^updateSceneSettings)(id) = ^void(UIMutableApplicationSceneSettings *settings) {
        settings.canShowAlerts = YES;
        settings.cornerRadiusConfiguration = [[PrivClass(BSCornerRadiusConfiguration) alloc] initWithTopLeft:self.view.layer.cornerRadius bottomLeft:self.view.layer.cornerRadius bottomRight:self.view.layer.cornerRadius topRight:self.view.layer.cornerRadius];
        settings.displayConfiguration = UIScreen.mainScreen.displayConfiguration;
        settings.foreground = YES;
        //settings.interruptionPolicy = 2; // reconnect
        settings.level = 1;
        settings.persistenceIdentifier = self.dataUUID;
        settings.statusBarDisabled = !self.isNativeWindow;
        //settings.previewMaximumSize =
        //settings.deviceOrientationEventsEnabled = YES;
        if(!self.usesHostingControllerAPI) {
            settings.safeAreaInsetsPortrait = self.view.safeAreaInsets;
        }
    };
    void (^updateSceneClientSettings)(id) = ^void(UIMutableApplicationSceneClientSettings *clientSettings) {
        clientSettings.interfaceOrientation = UIInterfaceOrientationPortrait;
        clientSettings.statusBarStyle = 0;
    };

    if (@available(iOS 18.0, *)) {
        // Use new API for iOS 18+. While some of these APIs are available since 17.0, we're only interested in fixing event deferring issue
        _UISceneHostingControllerAdvancedConfiguration *config = [[_UISceneHostingControllerAdvancedConfiguration alloc] initWithProcessIdentity:processHandle.identity];
        config.sceneSpecification = specification;
        if (@available(iOS 27.0, *)) {} else {
            // on 27 manually adding this is not need, also setAdditionalExtensions: doesn't exist for some reason
            config.additionalExtensions = [NSOrderedSet orderedSetWithArray:@[
                PrivClass(_UISceneHostingEventDeferringExtension),
            ]];
        }
        self.hostingController = [[_UISceneHostingController alloc] initWithAdvancedConfiguration:config];
        /// !! do NOT use self.hostingController.sceneView here as it breaks keyboard focus on iOS 26 below. I have no idea why this happens even though both return the same object. Maybe sceneView didn't initialize its ViewController properly?
        self.contentView = self.hostingController.sceneViewController.view;
        self.contentView.clipsToBounds = NO;
        // _scenePresenter was a property in 26, but made only ivar in 27
        self.presenter = [self.contentView valueForKey:@"_scenePresenter"];
        self.sceneID = self.presenter.identifier;
        FBScene *scene = self.presenter.scene;
        [scene configureParameters:^(FBSMutableSceneParameters *parameters) {
            [parameters updateSettingsWithBlock:updateSceneSettings];
            [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        }];
        
        /// Fix keyboard focus by setting up event deferring extension. Previously we worked around it by changing identifier, but that broke other things
        _UISceneEventDeferringHostComponent *deferringComponent = self.hostingController._eventDeferringComponent;
        NSAssert(deferringComponent, @"Unexpectedly nil _UISceneEventDeferringHostComponent");
        if (@available(iOS 27.0, *)) { // _UIKeyboardArbiterUsesDeferringGraph()
            /// UIKitCore`__85-[_UIRemoteViewControllerSceneHostingImpl _viewServiceHostSessionDidConnectToClient:]_block_invoke
            /// iOS 27 requires setting up _UISceneEventDeferringHostComponent for keyboard focus to work
            
            /// Replicate these methods since they are made private
            /// -[_UISceneEventDeferringHostComponent setFirstResponderTrackingSelectionPath:]:
            [deferringComponent setValue:self forKey:@"_firstResponderTrackingSelectionPath"];
            // if (!deferringComponent->_flags.clientIsInChain) return;
            /// -[_UISceneEventDeferringHostComponent becomeFirstResponderIfNecessary]:
            // if (deferringComponent->_flags.maintainHostFirstResponderWhenClientWantsKeyboard)
            
            deferringComponent.grantBehavior = 2;
            deferringComponent.selectionRequestBehavior = 2;
        }
        /// UIKitCore`-[_UISceneHostingController createSceneWithConfiguration:]
        /// Lower iOS uses _UISceneHostingEventDeferringExtension, no further setup needed
        
        // Now it's time to get the initial settings from decorated VC
        [self.delegate appSceneVCWillActivateScene:self];
        [self addChildViewController:self.hostingController.sceneViewController];
        
        // For new API, let FBSSceneObserver send host scene events instead of NSExtensionContext
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center removeObserver:self.extension name:UIApplicationDidBecomeActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillEnterForegroundNotification object:UIApp];
    } else {
        self.sceneID = [NSString stringWithFormat:@"sceneID:%@-%@", @"LiveProcess", self.dataUUID];
        FBSMutableSceneDefinition *definition = [PrivClass(FBSMutableSceneDefinition) definition];
        definition.identity = [PrivClass(FBSSceneIdentity) identityForIdentifier:self.sceneID];
        definition.clientIdentity = [PrivClass(FBSSceneClientIdentity) identityForProcessIdentity:processHandle.identity];
        definition.specification = specification;
        
        FBSMutableSceneParameters *parameters = [PrivClass(FBSMutableSceneParameters) parametersForSpecification:specification];
        [parameters updateSettingsWithBlock:updateSceneSettings];
        [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        FBScene *scene = [[PrivClass(FBSceneManager) sharedInstance] createSceneWithDefinition:definition initialParameters:parameters];
        self.presenter = [scene.uiPresentationManager createPresenterWithIdentifier:self.sceneID];
        [self.presenter modifyPresentationContext:^(UIMutableScenePresentationContext *context) {
            context.appearanceStyle = 2;
        }];
        [self.presenter activate];
        
        self.contentView = [[UIView alloc] init];
        [self.contentView addSubview:self.presenter.presentationView];
    }
    [self.view addSubview:_contentView];
    [self zagRecord:@"scene-attached" detail:[NSString stringWithFormat:@"scene %@, hosting API %@", self.sceneID,
        self.usesHostingControllerAPI ? @"yes" : @"no"]];
    if (self.launchStatusView) [self.view bringSubviewToFront:self.launchStatusView];
    
    // If we have a staging URL scheme, pass it now
    NSString *launchUrl = LCSharedUtils.isIntegratedZagStore ? nil : [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"];
    if(launchUrl) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
        [self openURLScheme:launchUrl];
    }
    
    __weak typeof(self) weakSelf = self;
    [self.extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf zagRecord:@"liveprocess-interrupted" detail:@"connection to LiveProcess ended"];
        [weakSelf appTerminationCleanUp];
    }];
    self.contentView.layer.anchorPoint = CGPointMake(0, 0);
    self.contentView.layer.position = CGPointMake(0, 0);
    
    [self.view.window.windowScene _registerSettingsDiffActionArray:@[self] forKey:self.sceneID];
}

- (void)terminate {
    if(self.isAppRunning && (!LCSharedUtils.isIntegratedZagStore || self.zagOwnsProcess)) {
        pid_t targetPID = self.pid;
        [self.extension _kill:SIGTERM];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.pid == targetPID && self.isAppRunning &&
                (!LCSharedUtils.isIntegratedZagStore || (self.zagOwnsProcess &&
                    [self.extension pidForRequestIdentifier:self.identifier] == targetPID))) [self.extension _kill:SIGKILL];
        });
    }
}

- (void)_performActionsForUIScene:(UIScene *)scene withUpdatedFBSScene:(id)fbsScene settingsDiff:(FBSSceneSettingsDiff *)diff fromSettings:(UIApplicationSceneSettings *)settings transitionContext:(id)context lifecycleActionType:(uint32_t)actionType {
    if(!self.isAppRunning) {
        [self appTerminationCleanUp];
    }
    if(!diff) return;
    
    UIMutableApplicationSceneSettings *baseSettings = [diff settingsByApplyingToMutableCopyOfSettings:settings];
    UIApplicationSceneTransitionContext *newContext = [context copy];
    newContext.actions = nil;
    [self.delegate appSceneVC:self didUpdateFromSettings:baseSettings transitionContext:newContext lifecycleActionType:actionType];
}

- (void)viewWillLayoutSubviews {
    /// For native window we let iPadOS handle it however it wants, which is usually live resize (autoresizingMask set in appSceneVCWillActivateScene)
    if(_contentView.autoresizingMask != (UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight)) {
        [self updateFrameWithSettingsBlock:nil];
    }
}
- (void)updateFrameWithSettingsBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block {
    __block int currentDebounceToken = ++_resizeDebounceToken;
    dispatch_block_t queueBlock = ^{
        if(currentDebounceToken != self.resizeDebounceToken) {
            return;
        }
        [self updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.deviceOrientation = UIDevice.currentDevice.orientation;
            settings.interfaceOrientation = self.view.window.windowScene.interfaceOrientation;
            CGRect frame = self.view.frame;
            if(!self.usesHostingControllerAPI) {
                frame.size.width /= self.scaleRatio;
                frame.size.height /= self.scaleRatio;
            }
            if(UIInterfaceOrientationIsLandscape(settings.interfaceOrientation)) {
                CGSize size = frame.size;
                frame.size.width = size.height;
                frame.size.height = size.width;
            }
            settings.frame = frame;
            if(block) {
                block(settings);
            }
        }];
    };
    if(_shouldSkipDebounceOnce) {
        _shouldSkipDebounceOnce = NO;
        queueBlock();
    } else {
        dispatch_time_t delay = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC));
        dispatch_after(delay, dispatch_get_main_queue(), queueBlock);
    }
}
- (void)updateSettingsWithBlock:(void(^)(UIMutableApplicationSceneSettings *settings))updateSettingsBlock {
    if(_shouldIgnoreSceneUpdates) {
        // Ignore all updates when in PiP mode
        return;
    }
    
    if(!_hostingController && self.contentView) {
        // Legacy path
        [self.presenter.scene updateSettingsWithBlock:updateSettingsBlock];
        return;
    }
    
    /// iOS 18.0 path, most are automatically handled by setting values to _UISceneHostingViewController
    /// This is also reachable on legacy path when contentView is nil during early setup
    UIMutableApplicationSceneSettings *tempSettings = [self.presenter.scene.settings mutableCopy];
    if(!tempSettings) {
        tempSettings = [UIMutableApplicationSceneSettings new];
    }
    updateSettingsBlock(tempSettings);
    CGRect frame = tempSettings.frame;
    if(UIInterfaceOrientationIsLandscape(tempSettings.interfaceOrientation)) {
        frame = CGRectMake(frame.origin.x, frame.origin.y, frame.size.height, frame.size.width);
    }
    
    if (self.contentView) {
        BOOL isiOS26 = NO;
        if(@available(iOS 19.0, *)) { if(@available(iOS 27.0, *)) {} else isiOS26 = YES; }
        // Discard position
        frame.origin = CGPointZero;
        self.contentView.frame = frame;
    } else {
        // This method can be called while contentView is nil to set up initial frame
        self.view.frame = frame;
    }
}

- (BOOL)isAppRunning {
    return _pid > 0 && getpgid(_pid) > 0;
}

// MARK: Launch monitor: no silent white windows.
- (void)zagRecord:(NSString *)stage detail:(NSString *)detail {
    [LCLaunchDiagnostics record:stage detail:detail attempt:self.zagAttemptID];
}
- (void)zagFinish:(NSString *)outcome {
    [LCLaunchDiagnostics finishWithOutcome:outcome attempt:self.zagAttemptID];
    if ([LCLaunchDiagnostics isCurrentAttempt:self.zagAttemptID]) self.zagSavedReport = LCLaunchDiagnostics.currentReport;
}
- (BOOL)zagReadyForConcurrentLaunch {
    return self.zagOwnsProcess && self.pid > 0 && self.isAppRunning &&
        self.zagPresentationVerified && !self.launchMonitor &&
        !self.zagRequestPending && !self.zagCloseRequested && !self.isAppTerminationCleanUpCalled;
}
- (void)startLaunchMonitor {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.launchMonitor) return;
        self.launchStarted = NSDate.date;
        __weak typeof(self) weakSelf = self;
        self.launchMonitor = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
            if (!weakSelf) { [timer invalidate]; return; }
            [weakSelf checkLaunchProgress];
        }];
    });
}

- (void)stopLaunchMonitor {
    [self.launchMonitor invalidate];
    self.launchMonitor = nil;
}

- (void)showLaunchStatus:(NSString *)text final:(BOOL)final {
    if (!self.launchStatusView) {
        UIView *panel = [UIView new];
        panel.translatesAutoresizingMaskIntoConstraints = NO;
        panel.backgroundColor = [UIColor.systemBackgroundColor colorWithAlphaComponent:0.96];
        UILabel *label = [UILabel new];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.numberOfLines = 0;
        label.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        UIButton *copy = [UIButton buttonWithType:UIButtonTypeSystem];
        copy.translatesAutoresizingMaskIntoConstraints = NO;
        [copy setTitle:LCLaunchDiagnostics.laboratoryPresentation ? @"Copy Launch Report" : ZagText(@"zag.runtime.copyDiagnostic", @"Copy Diagnostic") forState:UIControlStateNormal];
        __weak typeof(self) weakSelf = self;
        [copy addAction:[UIAction actionWithHandler:^(UIAction *action) {
            AppSceneViewController *vc = weakSelf;
            if (!vc) return;
            UIPasteboard.generalPasteboard.string = [LCLaunchDiagnostics isCurrentAttempt:vc.zagAttemptID]
                ? [LCLaunchDiagnostics currentReport] : (vc.zagSavedReport ?: @"No saved report for this session.");
        }] forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:label];
        [panel addSubview:copy];
        [self.view addSubview:panel];
        [NSLayoutConstraint activateConstraints:@[
            [panel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [panel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [panel.topAnchor constraintEqualToAnchor:self.view.topAnchor],
            [panel.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
            [label.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:12],
            [label.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-12],
            [label.centerYAnchor constraintEqualToAnchor:panel.centerYAnchor constant:-20],
            [copy.topAnchor constraintEqualToAnchor:label.bottomAnchor constant:12],
            [copy.centerXAnchor constraintEqualToAnchor:panel.centerXAnchor],
        ]];
        self.launchStatusView = panel;
        self.launchStatusLabel = label;
    }
    self.launchStatusLabel.text = text;
    self.launchStatusLabel.textColor = final ? UIColor.systemRedColor : UIColor.labelColor;
    [self.view bringSubviewToFront:self.launchStatusView];
}

- (void)checkLaunchProgress {
    if (![LCLaunchDiagnostics isCurrentAttempt:self.zagAttemptID]) {
        [self stopLaunchMonitor];
        return;
    }
    NSTimeInterval elapsed = -self.launchStarted.timeIntervalSinceNow;
    NSString *stage = [LCLaunchDiagnostics lastLiveProcessStage] ?: @"none recorded";
    NSString *state = [LCLaunchDiagnostics liveProcessState];
    if ([LCLaunchDiagnostics guestLaunchCompleted]) {
        // Stage 1 (LiveProcess): the guest initialised and showed its window in
        // its own process. That says nothing about this app showing it.
        if (self.guestInitialisedAt <= 0) {
            self.guestInitialisedAt = elapsed;
            [self zagRecord:@"guest-initialized" detail:[NSString stringWithFormat:
                @"LiveProcess reports scene active and window visible after %.1fs", elapsed]];
            // The status panel would cover the guest; remove it before checking.
            [self.launchStatusView removeFromSuperview];
            self.launchStatusView = nil;
        }
        // Stage 2 (Store): the hosted guest view is on screen and not covered.
        NSString *geometry = nil;
        NSString *problem = [self hostPresentationProblem:&geometry];
        if (!problem) {
            self.zagPresentationVerified = YES;
            if (@available(iOS 16.0, *)) [MultitaskDockManager.shared zagSessionChanged];
            [self zagRecord:@"host-presentation-verified" detail:geometry];
            [self zagFinish:@"presented: the guest initialised and its window is on screen in Zag Store, not covered; visual confirmation pending"];
            [self stopLaunchMonitor];
            return;
        }
        if (elapsed - self.guestInitialisedAt >= 5) {
            NSString *detail = [NSString stringWithFormat:@"%@; %@", problem, geometry];
            [self zagRecord:@"host-presentation-failed" detail:detail];
            [self zagFinish:[@"failed: the guest initialised but Zag Store is not presenting its window: " stringByAppendingString:problem]];
            [self stopLaunchMonitor];
            // The Store can't observe touch delivery, so this check alerts only in
            // laboratory builds. Production records it in Container Diagnostics.
            if (LCLaunchDiagnostics.laboratoryPresentation) {
                [self presentHostAlert:[NSString stringWithFormat:@"The app started, but its window could not be shown here (%@).\n\nThe full report is in Files: Zag Runtime Lab › ZagRuntimeDiagnostics › latest.txt", problem]];
            }
        }
        return;
    }
    NSString *summary = nil, *plain = nil;
    if (self.pid > 0 && [state isEqualToString:@"ended"]) {
        summary = [NSString stringWithFormat:@"LiveProcess (pid %d) ended after stage \"%@\" without showing a window.", self.pid, stage];
        plain = ZagText(@"zag.runtime.launchEnded", @"The app closed while it was starting.");
    } else if (self.pid <= 0 && elapsed >= 15) {
        summary = @"LiveProcess did not start within 15 seconds.";
        plain = ZagText(@"zag.runtime.launchNoStart", @"The app didn't start within 15 seconds.");
    } else if (elapsed >= 20 && !self.launchTimeoutReported) {
        self.launchTimeoutReported = true;
        NSString *incomplete = [NSString stringWithFormat:@"incomplete after %.0fs: last LiveProcess stage \"%@\"; LiveProcess %@", elapsed, stage, state];
        [self zagRecord:@"launch-timeout" detail:incomplete];
        [self zagFinish:incomplete];
    }
    if (summary) {
        [self zagRecord:@"launch-ended" detail:summary];
        [self zagFinish:[@"failed: " stringByAppendingString:summary]];
        if (LCLaunchDiagnostics.laboratoryPresentation) {
            [self showLaunchStatus:[NSString stringWithFormat:@"Launch failed\n\n%@\n\nThe full report is in Files: Zag Runtime Lab › ZagRuntimeDiagnostics › latest.txt", summary] final:YES];
        } else {
            [self showLaunchStatus:[self zagFailureText:plain] final:YES];
        }
        [self stopLaunchMonitor];
        return;
    }
    if (LCLaunchDiagnostics.laboratoryPresentation) {
        [self showLaunchStatus:[NSString stringWithFormat:@"%@ %@\n\nLast stage: %@\nLiveProcess: %@%@\nElapsed: %.0fs",
            self.launchTimeoutReported ? @"Launch incomplete:" : @"Starting", self.bundleId, stage, state,
            self.pid > 0 ? [NSString stringWithFormat:@" (pid %d)", self.pid] : @"", elapsed] final:self.launchTimeoutReported];
    } else {
        // Stage names, pids and timings stay in Container Diagnostics.
        [self showLaunchStatus:[NSString stringWithFormat:ZagText(@"zag.runtime.starting %@", @"Starting %@…"), self.zagDisplayName] final:NO];
    }
    if (elapsed >= 120) {
        [self zagRecord:@"launch-monitor-stopped" detail:@"120s without a guest window"];
        [self stopLaunchMonitor];
    }
}

// Host-side presentation check: the hosted guest view must be in a window, not
// hidden or transparent anywhere up its chain, have an on-screen area of at
// least 44x44 points after clipping, and not be covered by Store content that
// is drawn above it. Touches on a hosted scene are delivered to the guest by
// the system, not through the Store's views, so the Store's own hit test says
// nothing about them (Build 64's false alarm: the decorated window's empty
// content views sit above the guest view and answer the hit test). The hit is
// recorded for information only. Whether the guest's pixels and touches work
// stays a visual confirmation.
static BOOL LCViewDrawsAt(UIView *view, CGPoint pointInWindow, UIWindow *window, NSUInteger depth, UIView **drawn) {
    if (view.hidden || view.alpha < 0.01 || depth > 8) return NO;
    CGPoint local = [window convertPoint:pointInWindow toView:view];
    BOOL inside = [view pointInside:local withEvent:nil];
    if (inside) {
        CGFloat alpha = view.backgroundColor ? CGColorGetAlpha(view.backgroundColor.CGColor) : 0;
        if (alpha > 0.01 || view.layer.contents != nil) { *drawn = view; return YES; }
    } else if (view.clipsToBounds) {
        return NO;
    }
    for (UIView *sub in view.subviews.reverseObjectEnumerator) {
        if (LCViewDrawsAt(sub, pointInWindow, window, depth + 1, drawn)) return YES;
    }
    return NO;
}

/// The first view drawn above `content` at the point, looking at every view
/// stacked above it along its chain of superviews, or nil.
static UIView *LCViewCovering(UIView *content, UIWindow *window, CGPoint pointInWindow) {
    for (UIView *child = content; child && child != window; child = child.superview) {
        UIView *parent = child.superview;
        if (!parent) break;
        NSArray<UIView *> *siblings = parent.subviews;
        NSUInteger index = [siblings indexOfObjectIdenticalTo:child];
        if (index == NSNotFound) break;
        for (NSUInteger i = siblings.count; i > index + 1; i--) {
            UIView *drawn = nil;
            if (LCViewDrawsAt(siblings[i - 1], pointInWindow, window, 0, &drawn)) return drawn;
        }
    }
    return nil;
}

- (NSString *)hostPresentationProblem:(NSString **)geometry {
    UIView *content = self.contentView;
    UIWindow *window = self.view.window;
    NSMutableArray *chain = [NSMutableArray array];
    for (UIView *v = content; v && chain.count < 12; v = v.superview) [chain addObject:NSStringFromClass(v.class)];
    NSString *(^describe)(NSString *) = ^NSString *(NSString *extra) {
        return [NSString stringWithFormat:@"window %@ %@; content %@ in window; chain %@%@",
            window ? NSStringFromClass(window.class) : @"none", window ? NSStringFromCGRect(window.bounds) : @"-",
            window && content ? NSStringFromCGRect([content convertRect:content.bounds toView:window]) : @"-",
            [chain componentsJoinedByString:@" < "], extra ?: @""];
    };
    *geometry = describe(nil);
    if (!content) return @"no hosted content view";
    if (!window) return @"the guest view is not in any window";
    if (window.hidden || window.alpha < 0.01) return @"its window is hidden";
    CGRect visible = CGRectIntersection([content convertRect:content.bounds toView:window], window.bounds);
    for (UIView *v = content; v; v = v.superview) {
        if (v.hidden) return [NSString stringWithFormat:@"%@ is hidden", NSStringFromClass(v.class)];
        if (v.alpha < 0.01) return [NSString stringWithFormat:@"%@ is transparent", NSStringFromClass(v.class)];
        if (v.clipsToBounds && v != content) visible = CGRectIntersection(visible, [v convertRect:v.bounds toView:window]);
        if (v == window) break;
    }
    if (CGRectIsNull(visible) || visible.size.width < 44 || visible.size.height < 44) {
        *geometry = describe([NSString stringWithFormat:@"; visible %@", NSStringFromCGRect(visible)]);
        return @"it has no usable on-screen area";
    }
    CGPoint centre = CGPointMake(CGRectGetMidX(visible), CGRectGetMidY(visible));
    UIView *hit = [window hitTest:centre withEvent:nil];   // information only, see above
    UIView *cover = LCViewCovering(content, window, centre);
    *geometry = describe([NSString stringWithFormat:@"; visible %@; drawn above it at centre: %@; Store hit test (information only): %@",
        NSStringFromCGRect(visible), cover ? NSStringFromClass(cover.class) : @"nothing", hit ? NSStringFromClass(hit.class) : @"nothing"]);
    if (cover && self.launchStatusView && [cover isDescendantOfView:self.launchStatusView]) return @"the launch status panel covers it";
    if (cover) return [NSString stringWithFormat:@"it is covered by %@", NSStringFromClass(cover.class)];
    return nil;
}

- (void)presentHostAlert:(NSString *)message {
    UIViewController *top = nil;
    if (@available(iOS 16.0, *)) top = [MultitaskDockManager activeKeyWindow].rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Launch incomplete" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [top presentViewController:alert animated:YES completion:nil];
}

// One report per launch, whichever arrives first.
- (void)reportLaunchFailure:(NSError *)reported {
    NSError *error = [LCLaunchDiagnostics cleanedGuestError:reported];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.launchFailureReported) return;
        self.launchFailureReported = true;
        [self zagFinish:[@"failed: " stringByAppendingString:error.localizedDescription ?: @"no reason"]];
        if (LCLaunchDiagnostics.laboratoryPresentation) {
            [self showLaunchStatus:[NSString stringWithFormat:@"Launch failed\n\n%@", error.localizedDescription ?: @"No reason was reported."] final:YES];
        } else {
            [self showLaunchStatus:[self zagFailureText:error.localizedDescription] final:YES];
        }
        [self stopLaunchMonitor];
        [self appTerminationCleanUp];
        [self.delegate appSceneVC:self didInitializeWithError:error ?: [NSError errorWithDomain:@"LiveProcess" code:13
            userInfo:@{NSLocalizedDescriptionKey: @"The app process cancelled its launch without a reason."}]];
    });
}

// MARK: Production wording (integrated Zag Store)

static NSString *ZagText(NSString *key, NSString *english) {
    return [LCSharedUtils zagRuntimeStringForKey:key] ?: english;
}

- (NSString *)zagDisplayName {
    if ([(id)self.delegate isKindOfClass:UIViewController.class]) {
        NSString *title = ((UIViewController *)self.delegate).title;
        if (title.length) return title;
    }
    return self.bundleId.stringByDeletingPathExtension ?: @"";
}

/// One plain message: what happened, the reason, and where the details are.
- (NSString *)zagFailureText:(NSString *)reason {
    NSString *head = [NSString stringWithFormat:ZagText(@"zag.runtime.launchFailed %@", @"%@ couldn't open."), self.zagDisplayName];
    NSString *hint = ZagText(@"zag.runtime.diagnosticsHint", @"For details, open Settings › Diagnostics › Container Diagnostics, then tap Copy Diagnostic.");
    return reason.length ? [NSString stringWithFormat:@"%@\n\n%@\n\n%@", head, reason, hint] : [NSString stringWithFormat:@"%@\n\n%@", head, hint];
}

// MARK: Guest switching (integrated Zag Store)

static NSHashTable<AppSceneViewController *> *ZagSceneControllers(void) {
    static NSHashTable *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ table = [NSHashTable weakObjectsHashTable]; });
    return table;
}

+ (NSArray<AppSceneViewController *> *)zagActiveControllers {
    NSMutableArray *active = [NSMutableArray array];
    for (AppSceneViewController *vc in ZagSceneControllers().allObjects) {
        if (!vc.isAppTerminationCleanUpCalled || vc.zagRequestPending || vc.isAppRunning) [active addObject:vc];
    }
    return active;
}

- (void)zagClose {
    self.zagCloseRequested = true;
    bool running = self.isAppRunning;
    if ([(id)self.delegate isKindOfClass:DecoratedAppSceneViewController.class]) {
        [(DecoratedAppSceneViewController *)self.delegate closeWindow];
    } else {
        [self terminate];
    }
    // Still starting: there is no process to signal yet. The window goes now;
    // the request completion above ends the process if it still starts.
    if (!running) [self appTerminationCleanUp];
}

- (void)appTerminationCleanUp {
    if(_isAppTerminationCleanUpCalled) {
        return;
    }
    _isAppTerminationCleanUpCalled = true;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self stopLaunchMonitor];
        if(self.sceneID) {
            [[PrivClass(FBSceneManager) sharedInstance] destroyScene:self.sceneID withTransitionContext:nil];
        }
        if(self.usesHostingControllerAPI) {
            if(@available(iOS 17.0, *)) {
                [self.hostingController invalidate];
                [self.hostingController.sceneViewController removeFromParentViewController];
                self.hostingController = nil;
            }
        } else if(self.presenter){
            [self.presenter deactivate];
            [self.presenter invalidate];
        }
        self.presenter = nil;
        
        [self.delegate appSceneVCAppDidExit:self];
        [MultitaskManager unregisterMultitaskContainerWithContainer:self.dataUUID];
    });
}

- (void)setBackgroundNotificationEnabled:(bool)enabled {
    if(self.usesHostingControllerAPI) {
        /// Issue with new API: FBSSceneObserver takes priority over to send UIApplicationWillResignActiveNotification regressed #942,
        /// so here we make it foreground (UIApplicationDidBecomeActiveNotification) again.
        [self.presenter.scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.foreground = YES;
            settings.deactivationReasons = 0;
        }];
        return;
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if(enabled) {
        // Re-add UIApplicationDidEnterBackgroundNotification
        [center addObserver:self.extension selector:@selector(_hostDidEnterBackgroundNote:) name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center addObserver:self.extension selector:@selector(_hostWillResignActiveNote:) name:UIApplicationWillResignActiveNotification object:UIApp];
    } else {
        // Remove UIApplicationDidEnterBackgroundNotification so apps like YouTube can continue playing video
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
    }
}

- (void)viewDidMoveToWindow:(UIWindow *)newWindow shouldAppearOrDisappear:(BOOL)appear {
    [super viewDidMoveToWindow:newWindow shouldAppearOrDisappear:appear];
    if(!newWindow) {
        if(self.sceneID) {
            [self.view.window.windowScene _unregisterSettingsDiffActionArrayForKey:self.sceneID];
        }
        self.delegate = nil;
    }
}

- (void)openURLScheme:(NSString *)urlString {
    [self.presenter.scene updateSettingsWithTransitionBlock:^(id settings) {
        // pull from UserDefaults.standard.setValue(launchURLStr, forKey: "launchAppUrlScheme")
        UIApplicationSceneTransitionContext *context = [UIApplicationSceneTransitionContext new];
        NSURL *url = [NSURL URLWithString:urlString];
        context.payload = @{UIApplicationLaunchOptionsURLKey: urlString};
        context.actions = [NSSet setWithObject:[[UIOpenURLAction alloc] initWithURL:url]];
        return context;
    }];
}

- (void)handleStatusBarTapAction:(UIAction *)action {
    [self.presenter.scene updateSettingsWithTransitionBlock:^(id settings) {
        UIApplicationSceneTransitionContext *context = [UIApplicationSceneTransitionContext new];
        context.actions = [NSSet setWithObject:action];
        return context;
    }];
}

- (BOOL)usesHostingControllerAPI {
    return _hostingController != nil;
}

@end
 
