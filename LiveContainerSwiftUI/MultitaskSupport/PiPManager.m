//
//  PiPManager.m
//  LiveContainer
//
//  Created by s s on 2025/6/3.
//
#include "PiPManager.h"
#include "AppSceneViewController.h"
#include "DecoratedAppSceneViewController.h"
#include "../../LiveContainer/utils.h"
#import "../../LiveContainer/LCSharedUtils.h"

API_AVAILABLE(ios(16.0))
@interface PiPManager()
@property(nonatomic, strong) UIView *pipVideoCallContentView;
@property(nonatomic, strong) AVPictureInPictureVideoCallViewController *pipVideoCallViewController;
@property(nonatomic, strong) AVPictureInPictureController *pipController;
@property(nonatomic) AppSceneViewController* displayingVC;
@end


NSNotificationName const ZagPiPStateDidChangeNotification = @"ZagPiPStateDidChange";

static void ZagPostPiPState(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:ZagPiPStateDidChangeNotification object:nil];
    });
}

@implementation PiPManager
API_AVAILABLE(ios(16.0))
static PiPManager* sharedInstance = nil;

+ (instancetype)shared {
    if(!sharedInstance)
        sharedInstance = [[self alloc] init];
    return sharedInstance;
}

- (DecoratedAppSceneViewController *)displayingDecoratedVC {
    return (id)self.displayingVC.delegate;
}

- (BOOL)isPiP {
    return self.pipController.isPictureInPictureActive;
}

- (BOOL)isPiPWithVC:(AppSceneViewController*)vc {
    return self.pipController.isPictureInPictureActive && self.displayingVC == vc;
}

- (BOOL)isPiPWithDecoratedVC:(UIViewController*)vc {
    return self.pipController.isPictureInPictureActive && self.displayingDecoratedVC == vc;
}

- (instancetype)init {
    self = [super init];
    if (!LCSharedUtils.isIntegratedZagStore) [self activateAudioSession];
    return self;
}

// iOS requires a playback audio session for Picture in Picture. Mixing with
// others: Zag Store plays no audio of its own and must not stop the user's.
- (void)activateAudioSession {
    NSError* error = nil;
    AVAudioSessionCategoryOptions options = LCSharedUtils.isIntegratedZagStore ? AVAudioSessionCategoryOptionMixWithOthers : 0;
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:options error:&error];
    [[AVAudioSession sharedInstance] setActive:YES withOptions:1 error:&error];
}

- (NSString *)activeWindowTitle {
    return self.isPiP ? self.displayingDecoratedVC.navigationItem.title : nil;
}

- (void)makeControllerForVC:(AppSceneViewController*)vc {
    self.displayingVC = vc;
    self.pipVideoCallViewController = [AVPictureInPictureVideoCallViewController new];
    self.pipVideoCallViewController.preferredContentSize = vc.view.bounds.size;
    if(vc.usesHostingControllerAPI) {
        self.pipVideoCallContentView = [[UIView alloc] initWithFrame:self.pipVideoCallViewController.view.bounds];
        self.pipVideoCallContentView.layer.anchorPoint = CGPointMake(0, 0);
        self.pipVideoCallContentView.layer.position = CGPointMake(0, 0);
        [self.pipVideoCallViewController.view addSubview:self.pipVideoCallContentView];
    } else {
        self.pipVideoCallContentView = vc.contentView;
    }
    AVPictureInPictureControllerContentSource* contentSource =  [[AVPictureInPictureControllerContentSource alloc] initWithActiveVideoCallSourceView:vc.view contentViewController:self.pipVideoCallViewController];
    self.pipController = [[AVPictureInPictureController alloc] initWithContentSource:contentSource];
    self.pipController.canStartPictureInPictureAutomaticallyFromInline = !LCSharedUtils.isIntegratedZagStore;
    self.pipController.delegate = self;
    [self.pipController setValue:@1 forKey:@"controlsStyle"];
}

- (void)prepareAutomaticPiPWithVC:(AppSceneViewController*)vc {
    if (self.pipController.isPictureInPictureActive || !vc.isAppRunning) return;
    if (self.displayingVC == vc && self.pipController.canStartPictureInPictureAutomaticallyFromInline) return;
    [self activateAudioSession];
    [self makeControllerForVC:vc];
    self.pipController.canStartPictureInPictureAutomaticallyFromInline = YES;
}

- (void)cancelAutomaticPiP {
    if (self.pipController.isPictureInPictureActive) return;
    self.pipController.canStartPictureInPictureAutomaticallyFromInline = NO;
    self.pipController = nil;
    self.pipVideoCallViewController = nil;
    self.pipVideoCallContentView = nil;
    self.displayingVC = nil;
}

- (void)guestEnded:(AppSceneViewController*)vc {
    if (self.displayingVC != vc) return;
    if (self.pipController.isPictureInPictureActive) [self.pipController stopPictureInPicture];
    else [self cancelAutomaticPiP];
}

- (void)startPiPWithVC:(AppSceneViewController*)vc {
    [self.pipController stopPictureInPicture];
    if(self.displayingVC) {
        [self.displayingDecoratedVC unminimizeWindowPiP];
        [self pictureInPictureControllerDidStopPictureInPicture:self.pipController];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([self.pipController isPictureInPictureActive] * 0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (LCSharedUtils.isIntegratedZagStore && !vc.isAppRunning) return;
        [self activateAudioSession];
        [self makeControllerForVC:vc];
        BOOL automatic = LCSharedUtils.isIntegratedZagStore && [NSUserDefaults.lcSharedDefaults boolForKey:@"ZagContainersAutomaticPiP"];
        if (automatic) self.pipController.canStartPictureInPictureAutomaticallyFromInline = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self.pipController startPictureInPicture];
        });
    });

}

- (void)stopPiP {
    [self.pipController stopPictureInPicture];
}

// PIP delegate
- (void)pictureInPictureControllerWillStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    [self.displayingDecoratedVC minimizeWindowPiP];
    if(self.displayingVC.usesHostingControllerAPI) {
        self.pipVideoCallContentView.frame = CGRectMake(0, 0, self.displayingVC.view.bounds.size.width, self.displayingVC.view.bounds.size.height);
        self.pipVideoCallViewController.additionalSafeAreaInsets = self.displayingVC.view.safeAreaInsets;
        [self.pipVideoCallContentView addSubview:self.displayingVC.contentView];
    } else {
        self.displayingVC.contentView.frame = CGRectMake(0, 0, self.displayingVC.view.bounds.size.width, self.displayingVC.view.bounds.size.height);
    }
    [self.pipVideoCallViewController.view addSubview:self.pipVideoCallContentView];
    [self.pipVideoCallViewController.view.layer addObserver:self
                                forKeyPath:@"bounds"
                                   options:NSKeyValueObservingOptionNew
                                   context:NULL];
    self.pipVideoCallViewController.preferredContentSize = self.displayingVC.view.bounds.size;
    [self.displayingVC setBackgroundNotificationEnabled:false];
    self.displayingVC.shouldIgnoreSceneUpdates = YES;
}



- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    ZagPostPiPState();
}

// Restore button: Zag Store comes forward and the same window (same guest
// process, session and profile) reappears where it was.
- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:(void (^)(BOOL))completionHandler {
    [self.displayingDecoratedVC unminimizeWindowPiP];
    if (self.displayingDecoratedVC.view.superview) [self.displayingDecoratedVC.view.superview bringSubviewToFront:self.displayingDecoratedVC.view];
    completionHandler(YES);
}

- (void)pictureInPictureControllerWillStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    self.displayingVC.shouldIgnoreSceneUpdates = NO;
    [self.displayingDecoratedVC unminimizeWindowPiP];
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    [self.displayingVC.view insertSubview:self.displayingVC.contentView atIndex:0];
    [self.displayingVC setBackgroundNotificationEnabled:true];
    // resize if needed (eg orientation differs)
    [self.displayingDecoratedVC updateVerticalConstraints];
    
    self.pipVideoCallContentView.transform = CGAffineTransformIdentity;
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCAutoEndPiP"]) {
        self.pipController = nil;
        self.pipVideoCallViewController = nil;
    }
    // FIXME: HostingController path causes a tiny flicker during transition to and from PiP.
    @try { [self.pipVideoCallViewController.view.layer removeObserver:self forKeyPath:@"bounds"]; } @catch (NSException *e) {}
    ZagPostPiPState();
}

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController failedToStartPictureInPictureWithError:(NSError *)error {
    NSLog(@"%@", error.description);
    // The window stays where it is; nothing was moved yet.
    [self.displayingDecoratedVC unminimizeWindowPiP];
    ZagPostPiPState();
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(NSObject*)object change:(NSDictionary<NSString *,id> *) change context:(void *) context {
    CGRect rect = [change[@"new"] CGRectValue];
    CGFloat scale = self.displayingVC.usesHostingControllerAPI ? self.displayingVC.scaleRatio : 1;
    CGAffineTransform transform1 = CGAffineTransformScale(CGAffineTransformIdentity, rect.size.width / self.displayingVC.contentView.bounds.size.width/scale,rect.size.height /self.displayingVC.contentView.bounds.size.height/scale);
    self.pipVideoCallContentView.transform = transform1;
}

@end
