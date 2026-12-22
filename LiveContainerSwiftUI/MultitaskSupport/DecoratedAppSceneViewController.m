#import "DecoratedAppSceneViewController.h"
#import "ResizeHandleView.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "AppSceneViewController.h"
#import "UIKitPrivate+MultitaskSupport.h"
#import "PiPManager.h"
#import "VirtualWindowsHostView.h"
#import "../../LiveContainer/Localization.h"
#import "utils.h"
#import "../../LiveContainer/LCSharedUtils.h"
#import <math.h>

@interface DecoratedAppSceneViewController() <UIGestureRecognizerDelegate>
@property(nonatomic) NSArray* activatedVerticalConstraints;
@property(nonatomic) NSString* dataUUID;
@property(nonatomic) int pid;
@property(nonatomic) CGRect originalFrame;
@property(nonatomic) UIBarButtonItem *maximizeButton;
@property(nonatomic) UIButton *zagMaximizeControl;
@property(nonatomic) NSMutableArray<UIView *> *zagChromeCapsules;
@property(nonatomic) bool isAppTerminationRequested;
@property(nonatomic) UIView *zagPill;
@property(nonatomic) UIView *zagSnapHint;
@property(nonatomic) NSInteger zagSnapPreset;
@property(nonatomic) CGRect zagPreKeyboardFrame;
@property(nonatomic) CGRect zagDragStartFrame;
@property(nonatomic) BOOL zagDragging;
@property(nonatomic) CGRect zagLastHostFrame;
@end

@implementation DecoratedAppSceneViewController
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC {
    return [self initWindowName:windowName bundleId:bundleId dataUUID:dataUUID rootVC:rootVC launchURL:nil];
}
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC launchURL:(NSString*)launchURL {
    self = [super initWithNibName:nil bundle:nil];
    self.view = [[UIStackView alloc] initWithFrame:self.view.frame];
    [MultitaskDockManager.shared.windowHostingView addSubview:self.view];
    [rootVC addChildViewController:self];
    // Integrated Zag Store: put the host in the active key window, above the Store.
    [MultitaskDockManager.shared attachWindowHost];
    
    _dataUUID = dataUUID;
    _scaleRatio = 1.0;
    _isMaximized = LCSharedUtils.isIntegratedZagStore
        ? [NSUserDefaults.standardUserDefaults boolForKey:@"ZagStore.containersFullScreen"]
        : [NSUserDefaults.lcUserDefaults boolForKey:@"LCLaunchMultitaskMaximized"];
    if (LCSharedUtils.isIntegratedZagStore && dataUUID.length && [[NSUUID alloc] initWithUUIDString:dataUUID]) {
        NSString *mode = [NSUserDefaults.standardUserDefaults stringForKey:[@"ZagStore.containerWindowMode." stringByAppendingString:dataUUID]];
        if ([mode isEqualToString:@"full"]) _isMaximized = YES;
        else if ([mode isEqualToString:@"floating"] || [mode isEqualToString:@"compact"]) _isMaximized = NO;
        // Build 88: a Home Screen or Shortcuts launch may choose full screen
        // or floating for this one opening. Read once, for this profile only,
        // and only shortly after the launch asked for it.
        NSDictionary *once = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"ZagStore.launchWindowOverride"];
        if (once) {
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"ZagStore.launchWindowOverride"];
            NSDate *date = [once[@"date"] isKindOfClass:NSDate.class] ? once[@"date"] : nil;
            if ([once[@"folder"] isEqual:dataUUID] && date && fabs(date.timeIntervalSinceNow) < 20) {
                if ([once[@"mode"] isEqual:@"full"]) _isMaximized = YES;
                else if ([once[@"mode"] isEqual:@"floating"]) _isMaximized = NO;
            }
        }
    }
    _appSceneVC = [[AppSceneViewController alloc] initWithBundleId:bundleId dataUUID:dataUUID delegate:self launchURL:launchURL];
    self.title = windowName;
    [self setupDecoratedView];
    
    [MultitaskDockManager.shared addRunningApp:windowName appUUID:dataUUID view:self.view];
    
    NSArray *menuItems = @[
        [UIAction actionWithTitle:@"lc.multitask.copyPid".loc image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction * _Nonnull action) {
            UIPasteboard.generalPasteboard.string = @(self.appSceneVC.pid).stringValue;
        }],
        [UIAction actionWithTitle:@"lc.multitask.enablePip".loc image:[UIImage systemImageNamed:@"pip.enter"] identifier:nil handler:^(UIAction * _Nonnull action) {
            if ([PiPManager.shared isPiPWithVC:self.appSceneVC]) {
                [PiPManager.shared stopPiP];
            } else {
                [PiPManager.shared startPiPWithVC:self.appSceneVC];
            }
        }],
        [UICustomViewMenuElement elementWithViewProvider:^UIView *(UICustomViewMenuElement *element) {
            return [self scaleSliderViewWithTitle:@"lc.multitask.scale".loc min:0.5 max:2.0 value:self.scaleRatio stepInterval:0.01];
        }]
    ];
    

    __weak typeof(self) weakSelf = self;
    // Build 87: in Zag Store the app chip carries the menu; a title menu
    // added a second, separate chevron in the middle of the bar.
    if (!LCSharedUtils.isIntegratedZagStore) [self.navigationItem setTitleMenuProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions){
        if(!weakSelf.appSceneVC.isAppRunning) {
            return [UIMenu menuWithTitle:NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", nil) children:@[]];
        } else {
            NSString *pidText = [NSString stringWithFormat:@"PID: %d", weakSelf.pid];
            return [UIMenu menuWithTitle:pidText children:menuItems];
        }
    }];
    
    UIImage *minimizeImage = [UIImage systemImageNamed:@"minus.circle"];
    UIImageConfiguration *minimizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    minimizeImage = [minimizeImage imageWithConfiguration:minimizeConfig];
    UIBarButtonItem *minimizeButton = [[UIBarButtonItem alloc] initWithImage:minimizeImage style:UIBarButtonItemStylePlain target:self action:@selector(minimizeWindow)];
    minimizeButton.tintColor = [UIColor systemYellowColor];
    
    NSString *maximizeImageName = _isMaximized ? @"arrow.down.right.and.arrow.up.left.circle" : @"arrow.up.left.and.arrow.down.right.circle";
    UIImage *maximizeImage = [UIImage systemImageNamed:maximizeImageName];
    UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    maximizeImage = [maximizeImage imageWithConfiguration:maximizeConfig];
    self.maximizeButton = [[UIBarButtonItem alloc] initWithImage:maximizeImage style:UIBarButtonItemStylePlain target:self action:@selector(maximizeWindow)];
    self.maximizeButton.tintColor = [UIColor systemGreenColor];
    
    UIImage *closeImage = [UIImage systemImageNamed:@"xmark.circle"];
    UIImageConfiguration *closeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    closeImage = [closeImage imageWithConfiguration:closeConfig];
    UIBarButtonItem *closeButton = [[UIBarButtonItem alloc] initWithImage:closeImage style:UIBarButtonItemStylePlain target:self action:@selector(closeWindow)];
    closeButton.tintColor = [UIColor systemRedColor];
    
    NSArray *barButtonItems = @[closeButton, self.maximizeButton, minimizeButton];
    if (LCSharedUtils.isIntegratedZagStore) {
        // Build 88: two groups at the window's edges, the middle left free to
        // drag. Left: Close, Minimise and Maximise/Restore as standalone
        // traffic-light circles on the header (no capsule or panel behind
        // them), each with a 44 pt touch target. Right: the guest's own icon
        // (switch session) and the signature-Z sliders (layout and scale), in
        // one glass capsule. Both are bar subviews, so iOS 26 neither adds a
        // second glass nor folds them into an overflow menu.
        UIButton *close = [self zagTrafficLightWithColor:UIColor.systemRedColor symbol:@"xmark"
                                                selector:@selector(zagCloseWindow) label:@"Close"];
        UIButton *minimize = [self zagTrafficLightWithColor:UIColor.systemYellowColor symbol:@"minus"
                                                   selector:@selector(minimizeWindow) label:@"Minimize"];
        self.zagMaximizeControl = [self zagTrafficLightWithColor:UIColor.systemGreenColor symbol:@"plus"
                                                       selector:@selector(maximizeWindow) label:@"Full Screen"];
        [self zagShowMaximizeState:_isMaximized];
        UIStackView *lights = [[UIStackView alloc] initWithArrangedSubviews:@[close, minimize, self.zagMaximizeControl]];
        lights.axis = UILayoutConstraintAxisHorizontal;
        lights.distribution = UIStackViewDistributionFillEqually;
        lights.spacing = 0;
        lights.translatesAutoresizingMaskIntoConstraints = NO;
        lights.accessibilityIdentifier = @"zag-window-lights";
        [lights setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        barButtonItems = @[];
        [self.navigationBar addSubview:lights];
        [NSLayoutConstraint activateConstraints:@[
            [lights.leadingAnchor constraintEqualToAnchor:self.navigationBar.leadingAnchor constant:4],
            [lights.centerYAnchor constraintEqualToAnchor:self.navigationBar.centerYAnchor],
            [lights.heightAnchor constraintEqualToConstant:44],
            [lights.widthAnchor constraintEqualToConstant:44 * 3]]];
        if (@available(iOS 16.0, *)) {
            UIView *tools = [ZagWindowChrome toolsViewFor:self];
            UIView *capsule = [self zagGlassCapsuleWithContent:tools width:92];
            capsule.accessibilityIdentifier = @"zag-window-controls";
            [capsule setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [self.navigationBar addSubview:capsule];
            [NSLayoutConstraint activateConstraints:@[
                [capsule.trailingAnchor constraintEqualToAnchor:self.navigationBar.trailingAnchor constant:-4],
                [capsule.centerYAnchor constraintEqualToAnchor:self.navigationBar.centerYAnchor],
                [capsule.widthAnchor constraintEqualToConstant:92],
                // The middle stays free for dragging the window.
                [capsule.leadingAnchor constraintGreaterThanOrEqualToAnchor:lights.trailingAnchor constant:44]]];
            // An invisible surface between the groups. On iOS 26 an empty
            // part of the bar hit-tests to nothing, so a touch there would
            // reach the guest instead of the bar's move gesture.
            UIView *dragArea = [UIView new];
            dragArea.translatesAutoresizingMaskIntoConstraints = NO;
            dragArea.backgroundColor = UIColor.clearColor;
            dragArea.accessibilityIdentifier = @"zag-window-drag-area";
            dragArea.isAccessibilityElement = NO;
            [self.navigationBar insertSubview:dragArea atIndex:0];
            [NSLayoutConstraint activateConstraints:@[
                [dragArea.leadingAnchor constraintEqualToAnchor:lights.trailingAnchor],
                [dragArea.trailingAnchor constraintEqualToAnchor:capsule.leadingAnchor],
                [dragArea.topAnchor constraintEqualToAnchor:self.navigationBar.topAnchor],
                [dragArea.bottomAnchor constraintEqualToAnchor:self.navigationBar.bottomAnchor]]];
            self.navigationItem.titleView = [UIView new];
        }
    }
    if(!LCSharedUtils.isIntegratedZagStore && [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"]) {
        // resize handle overlaps the close button, so put the buttons on the left
        self.navigationItem.leftBarButtonItems = barButtonItems;
    } else {
        self.navigationItem.rightBarButtonItems = barButtonItems;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
    });

    return self;
}

// Frames of the integrated window are host-local, never raw screen coordinates.
- (CGRect)zagAvailableFrame {
    UIView *host = self.view.superview;
    UIWindow *window = self.view.window;
    CGRect bounds = host ? host.bounds : (window ? window.bounds : UIScreen.mainScreen.bounds);
    UIEdgeInsets insets = window ? window.safeAreaInsets : UIEdgeInsetsZero;
    CGRect safe = UIEdgeInsetsInsetRect(bounds, insets);
    if (CGRectIsEmpty(safe) || CGRectIsNull(safe)) return bounds;
    return safe;
}

- (CGRect)zagClampedFrame:(CGRect)candidate {
    CGRect safe = [self zagAvailableFrame];
    CGFloat width = CGRectGetWidth(safe);
    CGFloat height = CGRectGetHeight(safe);
    if (width <= 0 || height <= 0) return safe;
    CGFloat w = isfinite(candidate.size.width) ? candidate.size.width : width;
    CGFloat h = isfinite(candidate.size.height) ? candidate.size.height : height;
    w = MIN(width, MAX(MIN(300.0, width), w));
    h = MIN(height, MAX(MIN(240.0, height), h));
    CGFloat x = isfinite(candidate.origin.x) ? candidate.origin.x : CGRectGetMinX(safe);
    CGFloat y = isfinite(candidate.origin.y) ? candidate.origin.y : CGRectGetMinY(safe);
    x = MAX(CGRectGetMinX(safe), MIN(CGRectGetMaxX(safe) - w, x));
    y = MAX(CGRectGetMinY(safe), MIN(CGRectGetMaxY(safe) - h, y));
    return CGRectMake(x, y, w, h);
}

- (CGRect)zagInitialWindowFrame {
    CGRect safe = [self zagAvailableFrame];
    BOOL tablet = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
    CGFloat w = CGRectGetWidth(safe) * (tablet ? 0.72 : 0.96);
    CGFloat h = CGRectGetHeight(safe) * (tablet ? 0.80 : 0.91);
    if (self.dataUUID.length && [[NSUUID alloc] initWithUUIDString:self.dataUUID] &&
        [[NSUserDefaults.standardUserDefaults stringForKey:[@"ZagStore.containerWindowMode." stringByAppendingString:self.dataUUID]] isEqualToString:@"compact"]) {
        w = CGRectGetWidth(safe) * (tablet ? 0.50 : 0.82);
        h = CGRectGetHeight(safe) * 0.65;
    }
    return [self zagClampedFrame:CGRectMake(CGRectGetMidX(safe) - w / 2,
                                           CGRectGetMidY(safe) - h / 2, w, h)];
}

// Build 88: green shows plus to fill the screen and two overlapping
// windows to restore (no diagonal arrows).
- (void)zagShowMaximizeState:(BOOL)maximized {
    NSString *label = NSLocalizedString(maximized ? @"Restore Window" : @"Full Screen", nil);
    [self.zagMaximizeControl setImage:[self zagTrafficSymbol:(maximized ? @"square.on.square" : @"plus")] forState:UIControlStateNormal];
    self.zagMaximizeControl.accessibilityLabel = label;
}

- (UIImage *)zagTrafficSymbol:(NSString *)name {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:11.0 weight:UIImageSymbolWeightBold];
    return [[UIImage systemImageNamed:name] imageWithConfiguration:config];
}

// Build 88: a traffic-light circle. 26 pt of colour inside a 44 pt invisible
// touch target; the symbol is always shown (not colour alone) in a dark ink
// that keeps contrast on red, yellow and green in light and dark mode; a
// hairline ring separates the circle from any guest content behind it.
- (UIButton *)zagTrafficLightWithColor:(UIColor *)color symbol:(NSString *)symbol
                              selector:(SEL)selector label:(NSString *)label {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.contentInsets = NSDirectionalEdgeInsetsZero;
    button.configuration = config;
    UIView *circle = [[UIView alloc] init];
    circle.translatesAutoresizingMaskIntoConstraints = NO;
    circle.userInteractionEnabled = NO;
    circle.backgroundColor = color;
    circle.layer.cornerRadius = 13;
    circle.layer.borderWidth = 0.5;
    circle.layer.borderColor = [UIColor colorWithWhite:0 alpha:0.22].CGColor;
    circle.accessibilityIdentifier = @"zag-traffic-circle";
    [button insertSubview:circle atIndex:0];
    [NSLayoutConstraint activateConstraints:@[
        [circle.centerXAnchor constraintEqualToAnchor:button.centerXAnchor],
        [circle.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
        [circle.widthAnchor constraintEqualToConstant:26],
        [circle.heightAnchor constraintEqualToConstant:26]]];
    [button setImage:[self zagTrafficSymbol:symbol] forState:UIControlStateNormal];
    button.tintColor = [UIColor colorWithWhite:0 alpha:0.72];
    button.exclusiveTouch = YES;
    button.pointerInteractionEnabled = YES;
    button.accessibilityLabel = NSLocalizedString(label, nil);
    [button addTarget:self action:selector forControlEvents:UIControlEventTouchUpInside];
    button.configurationUpdateHandler = ^(UIButton *b) {
        circle.alpha = b.isHighlighted ? 0.7 : 1.0;
    };
    [button.widthAnchor constraintEqualToConstant:44].active = YES;
    [button.heightAnchor constraintEqualToConstant:44].active = YES;
    return button;
}

// Build 84 Liquid Glass capsule. iOS 26: native interactive glass. Earlier
// versions: a thin system material. Reduce Transparency: an opaque fill with a
// hairline, so symbols keep full contrast over any guest content.
- (UIView *)zagGlassCapsuleWithContent:(UIView *)content width:(CGFloat)width {
    UIView *capsule = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 44)];
    capsule.translatesAutoresizingMaskIntoConstraints = NO;
    capsule.layer.cornerRadius = 22;
    capsule.layer.cornerCurve = kCACornerCurveContinuous;
    capsule.clipsToBounds = YES;
    UIVisualEffectView *material = [[UIVisualEffectView alloc] initWithEffect:nil];
    material.frame = capsule.bounds;
    material.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    material.userInteractionEnabled = NO;
    [capsule addSubview:material];
    content.frame = capsule.bounds;
    content.translatesAutoresizingMaskIntoConstraints = YES;
    content.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [capsule addSubview:content];
    [capsule.heightAnchor constraintEqualToConstant:44].active = YES;
    NSLayoutConstraint *preferred = [capsule.widthAnchor constraintEqualToConstant:width];
    preferred.priority = UILayoutPriorityDefaultHigh;
    preferred.active = YES;
    if (!self.zagChromeCapsules) {
        self.zagChromeCapsules = [NSMutableArray array];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(zagApplyChromeMaterial)
                                                   name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
    }
    [self.zagChromeCapsules addObject:capsule];
    [self zagApplyChromeMaterial];
    return capsule;
}

// One glass per group: native interactive Liquid Glass on iOS 26 and later, a
// thin material before, and an opaque fill with a hairline under Reduce
// Transparency, so the controls keep full contrast over any guest content.
- (void)zagApplyChromeMaterial {
    for (UIView *capsule in self.zagChromeCapsules) {
        UIVisualEffectView *material = (UIVisualEffectView *)capsule.subviews.firstObject;
        if (![material isKindOfClass:UIVisualEffectView.class]) continue;
        if (UIAccessibilityIsReduceTransparencyEnabled()) {
            material.effect = nil;
            capsule.backgroundColor = UIColor.secondarySystemBackgroundColor;
            capsule.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
            capsule.layer.borderColor = UIColor.separatorColor.CGColor;
            continue;
        }
        capsule.backgroundColor = UIColor.clearColor;
        capsule.layer.borderWidth = 0;
        if (@available(iOS 26.0, *)) {
            UIGlassEffect *glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
            glass.interactive = YES;
            material.effect = glass;
        } else {
            material.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial];
            capsule.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
            capsule.layer.borderColor = [UIColor.separatorColor colorWithAlphaComponent:0.35].CGColor;
        }
    }
}

// Build 87: a real rotation or host resize refits once the new size is final.
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    if (!LCSharedUtils.isIntegratedZagStore) return;
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self zagHostGeometryChanged];
    }];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (LCSharedUtils.isIntegratedZagStore) [self zagApplyChromeMaterial];
}

// Per-profile geometry, as fractions of the available area (Build 84). Kept
// in the Store's preferences only; the guest never reads or writes it.
- (NSString *)zagGeometryKey {
    if (!self.dataUUID.length || ![[NSUUID alloc] initWithUUIDString:self.dataUUID]) return nil;
    return self.dataUUID;
}

- (void)zagSaveGeometry {
    NSString *profile = [self zagGeometryKey];
    if (!profile || self.isAppTerminationRequested) return;
    [ZagWindowGeometryBridge saveFrame:self.view.frame available:[self zagAvailableFrame]
                             maximized:self.isMaximized profile:profile];
}

- (BOOL)zagRestoredGeometry:(CGRect *)frame maximized:(BOOL *)maximized {
    NSString *profile = [self zagGeometryKey];
    if (!profile) return NO;
    CGRect safe = [self zagAvailableFrame];
    CGRect stored = CGRectNull;
    BOOL max = NO;
    if (![ZagWindowGeometryBridge restoreFrame:&stored maximized:&max available:safe profile:profile]) return NO;
    *frame = [self zagClampedFrame:stored];
    *maximized = max;
    return YES;
}

// Phones: top and bottom halves. Wide layouts: left and right halves. A drag
// that ends with the title bar within 24 pt of an edge snaps to that half.
- (void)zagSnapAfterDrag {
    NSInteger preset = [self zagSnapCandidate];
    [self zagUpdateSnapHint:UIGestureRecognizerStateEnded];
    if (preset >= 0) {
        UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [feedback impactOccurred];
        [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            [self zagApplyWindowPreset:preset];
        } completion:nil];
    }
    [self zagSaveGeometry];
}

// Refit after the host rotates or resizes: a maximized window fills the new
// area; a floating one keeps its relative place, clamped inside it.
// Build 87: device-orientation notifications also arrive when the phone is
// only tilted (face up, face down) and the interface does not rotate; that
// used to put a floating window back at its saved place, even mid-drag. Refit
// only when the host area actually changed, and never during a drag.
- (void)zagHostGeometryChanged {
    if (!self.view.superview || self.isAppTerminationRequested) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        CGRect safe = [self zagAvailableFrame];
        if (CGRectIsEmpty(safe) || self.zagDragging) return;
        if (CGRectEqualToRect(safe, self.zagLastHostFrame)) return;
        self.zagLastHostFrame = safe;
        CGRect target;
        BOOL maximized = NO;
        if (self.isMaximized) target = safe;
        else if ([self zagRestoredGeometry:&target maximized:&maximized]) target = maximized ? safe : target;
        else target = [self zagClampedFrame:self.view.frame];
        if (CGRectEqualToRect(target, self.view.frame)) return;
        [UIView performWithoutAnimation:^{
            self.view.frame = target;
            [self.view layoutIfNeeded];
        }];
        self.appSceneVC.shouldSkipDebounceOnce = YES;
        [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.peripheryInsets = UIEdgeInsetsZero;
            settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
        }];
    });
}

- (void)setupDecoratedView {
    CGFloat navBarHeight = 44;
    BOOL isLandscape = UIInterfaceOrientationIsLandscape(UIApp.statusBarOrientation);
    CGRect frame = CGRectMake(0, 0, isLandscape ? 480 : 320, (isLandscape ? 320 : 480) + navBarHeight);
    CGPoint rootViewCenter = self.view.superview.center;
    frame.origin = CGPointMake(rootViewCenter.x - frame.size.width / 2, rootViewCenter.y - frame.size.height / 2);
    
    if (LCSharedUtils.isIntegratedZagStore) {
        frame = [self zagInitialWindowFrame];
        CGRect remembered = CGRectNull;
        BOOL rememberedMaximized = NO;
        if ([self zagRestoredGeometry:&remembered maximized:&rememberedMaximized]) {
            frame = remembered;
            if (rememberedMaximized) _isMaximized = YES;
        }
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(zagHostGeometryChanged)
                                                   name:UIDeviceOrientationDidChangeNotification object:nil];
        CGRect safe = [self zagAvailableFrame];
        self.zagLastHostFrame = safe;
        if (_isMaximized && CGRectGetWidth(safe) > 0 && CGRectGetHeight(safe) > 0) {
            self.originalFrame = CGRectMake((frame.origin.x - safe.origin.x) / safe.size.width,
                                            (frame.origin.y - safe.origin.y) / safe.size.height,
                                            frame.size.width, frame.size.height);
            self.view.frame = safe;
        } else {
            self.view.frame = frame;
        }
    } else if(_isMaximized) {
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        // save origin as normalized coordinates
        frame.origin.x /= maxFrame.size.width;
        frame.origin.y /= maxFrame.size.height;
        self.originalFrame = frame;
    } else {
        self.view.frame = frame;
    }
    
    // Navigation bar
    UINavigationBar *navigationBar = [[UINavigationBar alloc] initWithFrame:CGRectMake(0, 0, self.view.frame.size.width, navBarHeight)];
    navigationBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UINavigationItem *navigationItem = [[UINavigationItem alloc] initWithTitle:self.title];
    navigationBar.items = @[navigationItem];
    if (LCSharedUtils.isIntegratedZagStore) {
        // Build 87: the bar's groups sit close to the window's edges (the
        // window, not the screen, owns the insets); the capsules' own rounding
        // keeps clear of the window's corners.
        navigationBar.insetsLayoutMarginsFromSafeArea = NO;
        navigationBar.preservesSuperviewLayoutMargins = NO;
        navigationBar.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 4, 0, 4);
    }
    
    self.view.axis = UILayoutConstraintAxisVertical;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.view.layer.cornerRadius = 10;
    self.view.layer.masksToBounds = YES;

    self.navigationBar = navigationBar;
    self.navigationItem = navigationBar.items.firstObject;
    if (!self.navigationBar.superview) {
        [self.view addArrangedSubview:self.navigationBar];
    }
    
    CGRect contentFrame = CGRectMake(0, 0, self.view.frame.size.width, self.view.frame.size.height - navBarHeight);
    UIView *fixedPositionContentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if(!LCSharedUtils.isIntegratedZagStore && [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"]) {
        [self.view insertArrangedSubview:fixedPositionContentView atIndex:0];
    } else {
        [self.view addArrangedSubview:fixedPositionContentView];
    }
    [self.view sendSubviewToBack:fixedPositionContentView];
    
    self.contentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.layer.anchorPoint = self.contentView.layer.position = CGPointMake(0, 0);
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [fixedPositionContentView addSubview:self.contentView];
    
    UIPanGestureRecognizer *moveGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(moveWindow:)];
    moveGesture.minimumNumberOfTouches = 1;
    moveGesture.maximumNumberOfTouches = 1;
    if (LCSharedUtils.isIntegratedZagStore) {
        moveGesture.delegate = self;
        moveGesture.cancelsTouchesInView = NO;
    }
    [self.navigationBar addGestureRecognizer:moveGesture];

    // Resize handle (idea stolen from Notes debugging window)
    UIPanGestureRecognizer *resizeGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resizeWindow:)];
    resizeGesture.minimumNumberOfTouches = 1;
    resizeGesture.maximumNumberOfTouches = 1;
    self.resizeHandle = [[ResizeHandleView alloc] initWithFrame:CGRectMake(self.view.frame.size.width - navBarHeight, self.view.frame.size.height - navBarHeight, navBarHeight, navBarHeight)];
    self.resizeHandle.alpha = _isMaximized ? 0.0 : 1.0;
    if (LCSharedUtils.isIntegratedZagStore) self.resizeHandle.userInteractionEnabled = !_isMaximized;
    [self.resizeHandle addGestureRecognizer:resizeGesture];
    [self.view addSubview:self.resizeHandle];
    
    self.view.layer.borderWidth = _isMaximized ? 0.0 : 1.0;
    self.view.layer.borderColor = UIColor.secondarySystemBackgroundColor.CGColor;
    
    [self addChildViewController:_appSceneVC];
    [self.view insertSubview:_appSceneVC.view atIndex:0];
    _appSceneVC.view.translatesAutoresizingMaskIntoConstraints = NO;
    
    [self updateVerticalConstraints];
    [NSLayoutConstraint activateConstraints:@[
        [_appSceneVC.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_appSceneVC.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    // Build 86: the Zag chrome is installed only after the app view is in this
    // window. Build 85 installed it earlier, and its constraint update then
    // joined views with no common ancestor (an Auto Layout exception: the
    // crash on Open).
    if (LCSharedUtils.isIntegratedZagStore) [self zagInstallBuild85Chrome];
    
    
    NSUserDefaults *defaults = NSUserDefaults.lcSharedDefaults;

    [defaults addObserver:self forKeyPath:@"LCMultitaskBottomWindowBar" options:NSKeyValueObservingOptionNew context:NULL];
    [self updateOriginalFrame];
}


// Stolen from UIKitester
- (UIView *)scaleSliderViewWithTitle:(NSString *)title min:(CGFloat)minValue max:(CGFloat)maxValue value:(CGFloat)initialValue stepInterval:(CGFloat)step {
    UIView *containerView = [[UIView alloc] init];
    containerView.translatesAutoresizingMaskIntoConstraints = NO;
    containerView.exclusiveTouch = YES;

    UIStackView *stackView = [[UIStackView alloc] init];
    stackView.axis = UILayoutConstraintAxisVertical;
    stackView.spacing = 0.0;
    stackView.translatesAutoresizingMaskIntoConstraints = NO;
    [containerView addSubview:stackView];
    
    [NSLayoutConstraint activateConstraints:@[
        [stackView.topAnchor constraintEqualToAnchor:containerView.topAnchor constant:10.0],
        [stackView.bottomAnchor constraintEqualToAnchor:containerView.bottomAnchor constant:-8.0],
        [stackView.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:16.0],
        [stackView.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-16.0]
    ]];
    
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = [UIFont boldSystemFontOfSize:12.0];
    [stackView addArrangedSubview:label];
    
    _UIPrototypingMenuSlider *slider = [[_UIPrototypingMenuSlider alloc] init];
    slider.minimumValue = minValue;
    slider.maximumValue = maxValue;
    slider.value = initialValue;
    slider.stepSize = step;
    
    NSLayoutConstraint *sliderHeight = [slider.heightAnchor constraintEqualToConstant:40.0];
    sliderHeight.active = YES;
    
    [stackView addArrangedSubview:slider];
    
    [slider addTarget:self action:@selector(scaleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    
    return containerView;
}

- (void)scaleSliderChanged:(_UIPrototypingMenuSlider *)slider {
    [self zagSetScale:slider.value];
}

- (void)zagSetScale:(CGFloat)scale {
    if (!isfinite(scale)) return;
    self.scaleRatio = MAX(0.5, MIN(2.0, scale));
    self.appSceneVC.scaleRatio = _scaleRatio;
    if(self.appSceneVC.usesHostingControllerAPI) {
        self.appSceneVC.contentView.transform = CGAffineTransformMakeScale(_scaleRatio, _scaleRatio);
    } else {
        self.appSceneVC.contentView.layer.sublayerTransform = CATransform3DMakeScale(_scaleRatio, _scaleRatio, 1.0);
    }
    __weak typeof(self) weakSelf = self;
    [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
        if (LCSharedUtils.isIntegratedZagStore) {
            settings.peripheryInsets = UIEdgeInsetsZero;
            settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
        } else if(weakSelf.isMaximized) {
            [weakSelf updateMaximizedSafeAreaWithSettings:settings];
        } else {
            // it seems some apps don't honor these settings so we don't cover the top of the app
            settings.peripheryInsets = UIEdgeInsetsZero;
            settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
        }
    }];
}

#pragma mark Build 85 window controls

- (void)zagInstallBuild85Chrome {
    if (@available(iOS 16.0, *)) {
        // Grabber: shows the bar can be dragged.
        UIView *grabber = [UIView new];
        grabber.backgroundColor = [UIColor.labelColor colorWithAlphaComponent:0.28];
        grabber.layer.cornerRadius = 2.5;
        grabber.userInteractionEnabled = NO;
        grabber.isAccessibilityElement = NO;
        grabber.translatesAutoresizingMaskIntoConstraints = NO;
        [self.navigationBar addSubview:grabber];
        [NSLayoutConstraint activateConstraints:@[
            [grabber.centerXAnchor constraintEqualToAnchor:self.navigationBar.centerXAnchor],
            [grabber.topAnchor constraintEqualToAnchor:self.navigationBar.topAnchor constant:4],
            [grabber.widthAnchor constraintEqualToConstant:36],
            [grabber.heightAnchor constraintEqualToConstant:5]]];
        // Full screen: the bar collapses to one pill that never hides.
        UIView *pill = [ZagWindowChrome pillFor:self];
        pill.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:pill];
        [NSLayoutConstraint activateConstraints:@[
            [pill.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            [pill.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:6],
            [pill.heightAnchor constraintEqualToConstant:44],
            [pill.widthAnchor constraintLessThanOrEqualToAnchor:self.view.widthAnchor constant:-16]]];
        self.zagPill = pill;
        self.zagSnapPreset = -1;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(zagKeyboardWillChange:)
                                                   name:UIKeyboardWillChangeFrameNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(zagKeyboardWillHide:)
                                                   name:UIKeyboardWillHideNotification object:nil];
        [self zagUpdateMaximizedChrome];
    }
}

- (void)zagUpdateMaximizedChrome {
    if (!LCSharedUtils.isIntegratedZagStore) return;
    self.zagPill.hidden = !self.isMaximized;
    if (self.zagPill) [self.view bringSubviewToFront:self.zagPill];
    // Constraints join the app view and this window: only once both exist.
    if (self.appSceneVC.view.superview == self.view && self.navigationBar.superview) [self updateVerticalConstraints];
}

- (void)zagShowOptions {
    if (@available(iOS 16.0, *)) [ZagWindowChrome showOptionsFor:self];
}

// The frame a preset gives in the current area (1 compact, 2 top/left,
// 3 bottom/right, 4 reset); nil-rect for full screen.
- (CGRect)zagFrameForPreset:(NSInteger)preset {
    CGRect safe = [self zagAvailableFrame];
    CGRect frame = safe;
    if (preset == 1) {
        frame.size.width *= 0.85; frame.size.height *= 0.65;
        frame.origin.x = CGRectGetMidX(safe) - frame.size.width / 2;
        frame.origin.y = CGRectGetMidY(safe) - frame.size.height / 2;
    } else if (preset == 2 || preset == 3) {
        if (safe.size.width >= 650) {
            frame.size.width /= 2;
            if (preset == 3) frame.origin.x += frame.size.width;
        } else {
            frame.size.height /= 2;
            if (preset == 3) frame.origin.y += frame.size.height;
        }
    } else if (preset == 4) {
        frame = [self zagInitialWindowFrame];
    }
    return frame;
}

- (NSInteger)zagSnapCandidate {
    CGRect safe = [self zagAvailableFrame];
    CGRect frame = self.view.frame;
    const CGFloat margin = 24;
    if (CGRectGetWidth(safe) >= 650) {
        if (CGRectGetMinX(frame) <= CGRectGetMinX(safe) + margin) return 2;
        if (CGRectGetMaxX(frame) >= CGRectGetMaxX(safe) - margin) return 3;
    } else {
        if (CGRectGetMinY(frame) <= CGRectGetMinY(safe) + margin) return 2;
        if (CGRectGetMaxY(frame) >= CGRectGetMaxY(safe) - margin) return 3;
    }
    return -1;
}

// While dragging: show where the window will snap, before release.
- (void)zagUpdateSnapHint:(UIGestureRecognizerState)state {
    if (@available(iOS 16.0, *)) {
        NSInteger preset = (state == UIGestureRecognizerStateBegan || state == UIGestureRecognizerStateChanged) ? [self zagSnapCandidate] : -1;
        if (preset == self.zagSnapPreset) return;
        self.zagSnapPreset = preset;
        [self.zagSnapHint removeFromSuperview];
        self.zagSnapHint = nil;
        if (preset < 0 || !self.view.superview) return;
        BOOL wide = [self zagAvailableFrame].size.width >= 650;
        NSString *text = wide ? (preset == 2 ? @"Release to fill the left side" : @"Release to fill the right side")
                              : (preset == 2 ? @"Release to fill the top half" : @"Release to fill the bottom half");
        UIView *hint = [ZagWindowChrome snapHintWithText:text];
        hint.frame = CGRectInset([self zagFrameForPreset:preset], 4, 4);
        hint.userInteractionEnabled = NO;
        [self.view.superview insertSubview:hint belowSubview:self.view];
        self.zagSnapHint = hint;
        [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    }
}

// Keyboard: a floating window moves up so its lower part stays visible, and
// returns when the keyboard hides. Full screen is left to the guest.
- (void)zagKeyboardWillChange:(NSNotification *)note {
    if (self.isMaximized || self.view.hidden || !self.view.window || self.isAppTerminationRequested || self.zagDragging) return;
    CGRect keyboard = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect local = [self.view.superview convertRect:keyboard fromView:nil];
    CGRect frame = self.view.frame;
    CGFloat overlap = CGRectGetMaxY(frame) - CGRectGetMinY(local);
    if (CGRectGetMinY(local) >= CGRectGetMaxY(self.view.superview.bounds) - 1 || overlap <= 0) return;
    if (CGRectIsEmpty(self.zagPreKeyboardFrame)) self.zagPreKeyboardFrame = frame;
    CGRect safe = [self zagAvailableFrame];
    CGRect moved = frame;
    moved.origin.y = MAX(CGRectGetMinY(safe), frame.origin.y - overlap - 8);
    moved.size.height = MIN(frame.size.height, CGRectGetMinY(local) - 8 - moved.origin.y);
    if (moved.size.height < 160) return;
    [UIView animateWithDuration:0.25 animations:^{ self.view.frame = moved; [self.view layoutIfNeeded]; }];
}

- (void)zagKeyboardWillHide:(NSNotification *)note {
    if (CGRectIsEmpty(self.zagPreKeyboardFrame)) return;
    CGRect restore = [self zagClampedFrame:self.zagPreKeyboardFrame];
    self.zagPreKeyboardFrame = CGRectZero;
    if (self.isMaximized || self.isAppTerminationRequested) return;
    [UIView animateWithDuration:0.25 animations:^{ self.view.frame = restore; [self.view layoutIfNeeded]; }];
}

- (void)zagCloseWindow {
    [self.appSceneVC zagClose];
}
- (void)zagApplyWindowPreset:(NSInteger)preset {
    if (!self.view.superview || self.isAppTerminationRequested) return;
    CGRect safe = [self zagAvailableFrame];
    if (CGRectIsEmpty(safe) || CGRectIsNull(safe)) return;
    if (preset == 0) {
        if (!self.isMaximized) [self zagToggleMaximized];
        return;
    }
    // Landscape/tablet: left and right; narrow phone: top and bottom.
    CGRect frame = [self zagFrameForPreset:(preset >= 1 && preset <= 3) ? preset : 4];
    self.isMaximized = NO;
    [self zagUpdateMaximizedChrome];
    self.view.frame = [self zagClampedFrame:frame];
    self.view.layer.borderWidth = 1;
    self.resizeHandle.alpha = 1;
    self.resizeHandle.userInteractionEnabled = YES;
    [self.view layoutIfNeeded];
    [self updateOriginalFrame];
    [self zagShowMaximizeState:NO];
    if (preset == 4) [ZagWindowGeometryBridge forgetProfile:[self zagGeometryKey] ?: @""];
    else [self zagSaveGeometry];
    self.appSceneVC.shouldSkipDebounceOnce = YES;
    [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.peripheryInsets = UIEdgeInsetsZero;
        settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
    }];
}

- (UIMenu *)zagWindowMenu {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *windows = [NSMutableArray array];
    BOOL wide = [self zagAvailableFrame].size.width >= 650;
    NSArray *titles = @[@"Full Screen", @"Compact", wide ? @"Left Side" : @"Top Half",
                         wide ? @"Right Side" : @"Bottom Half", @"Reset Window"];
    NSArray *icons = @[@"arrow.up.left.and.arrow.down.right", @"rectangle.inset.filled",
                       wide ? @"rectangle.lefthalf.filled" : @"rectangle.tophalf.filled",
                       wide ? @"rectangle.righthalf.filled" : @"rectangle.bottomhalf.filled", @"arrow.counterclockwise"];
    for (NSInteger i = 0; i < titles.count; i++) {
        [windows addObject:[UIAction actionWithTitle:NSLocalizedString(titles[i], nil)
            image:[UIImage systemImageNamed:icons[i]] identifier:nil handler:^(UIAction *a) {
                [weakSelf zagApplyWindowPreset:i];
            }]];
    }
    NSMutableArray<UIMenuElement *> *scales = [NSMutableArray array];
    for (NSNumber *n in @[@0.75, @1.0, @1.25, @1.5]) {
        UIAction *action = [UIAction actionWithTitle:[NSString stringWithFormat:@"%.0f%%", n.doubleValue * 100]
            image:nil identifier:nil handler:^(UIAction *a) { [weakSelf zagSetScale:n.doubleValue]; }];
        action.state = fabs(self.scaleRatio - n.doubleValue) < 0.001 ? UIMenuElementStateOn : UIMenuElementStateOff;
        [scales addObject:action];
    }
    UIMenu *layout = [UIMenu menuWithTitle:NSLocalizedString(@"Window Size", nil) image:[UIImage systemImageNamed:@"macwindow"]
        identifier:nil options:0 children:windows];
    UIMenu *zoom = [UIMenu menuWithTitle:NSLocalizedString(@"Content Scale", nil) image:[UIImage systemImageNamed:@"text.magnifyingglass"]
        identifier:nil options:0 children:scales];
    UIAction *minimize = [UIAction actionWithTitle:NSLocalizedString(@"Minimize", nil) image:[UIImage systemImageNamed:@"minus"]
        identifier:nil handler:^(UIAction *a) { [weakSelf minimizeWindow]; }];
    UIAction *close = [UIAction actionWithTitle:NSLocalizedString(@"Close App", nil) image:[UIImage systemImageNamed:@"xmark"]
        identifier:nil handler:^(UIAction *a) { [weakSelf.appSceneVC zagClose]; }];
    return [UIMenu menuWithTitle:@"" children:@[layout, zoom, minimize, close]];
}

- (void)closeWindow {
    _isAppTerminationRequested = true;
    if([_appSceneVC isAppRunning]) {
        [_appSceneVC terminate];
    } else {
        [self appSceneVCAppDidExit:self.appSceneVC];
    }
}

- (void)minimizeWindow {
    if (self.view.hidden) return;
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
        self.view.transform = CGAffineTransformMakeScale(0.1, 0.1);
    } completion:^(BOOL finished) {
        // Build 86: an interrupted animation used to leave the window invisible
        // but not hidden. Only a restore (alpha back to 1) cancels the minimize.
        if (!finished && self.view.alpha > 0.01) return;
        self.view.hidden = YES;
        self.view.transform = CGAffineTransformIdentity;
        [self.view.superview sendSubviewToBack:self.view];
    }];
}

- (void)minimizeWindowPiP {
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
    } completion:^(BOOL finished) {
        self.view.hidden = YES;
    }];
}

- (void)unminimizeWindowPiP {
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.hidden = NO;
        self.view.alpha = 1;
    } completion:nil];
}

// The gesture on the title bar is for moving the window, not its controls.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    for (UIView *v = touch.view; v && v != self.navigationBar; v = v.superview) {
        if ([v isKindOfClass:UIControl.class]) return NO;
    }
    return YES;
}

// The host geometry is applied even if the guest cannot update scene settings
// yet (e.g. a starting process or a deferred hosting-controller update).
- (void)zagToggleMaximized {
    if (self.isAppTerminationRequested || !self.view.superview) return;
    CGRect safe = [self zagAvailableFrame];
    if (CGRectIsEmpty(safe) || CGRectIsNull(safe)) return;
    BOOL expanding = !self.isMaximized;
    CGRect target;
    if (expanding) {
        [self updateOriginalFrame];
        target = safe;
    } else {
        CGRect frame = self.originalFrame;
        if (CGRectIsEmpty(frame) || !isfinite(frame.size.width) || !isfinite(frame.size.height)) {
            target = [self zagInitialWindowFrame];
        } else {
            target = [self zagClampedFrame:CGRectMake(safe.origin.x + frame.origin.x * safe.size.width,
                safe.origin.y + frame.origin.y * safe.size.height, frame.size.width, frame.size.height)];
        }
    }
    self.isMaximized = expanding;
    // Direct host-owned view resize, not a side effect of a guest callback.
    // No nested animations or animation-completion state changes.
    [UIView performWithoutAnimation:^{
        self.view.frame = target;
        self.view.layer.borderWidth = expanding ? 0 : 1;
        self.resizeHandle.alpha = expanding ? 0 : 1;
        self.resizeHandle.userInteractionEnabled = !expanding;
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    }];
    if (!expanding) [self updateOriginalFrame];
    [self zagUpdateMaximizedChrome];
    [self zagShowMaximizeState:expanding];
    [self zagSaveGeometry];
    // Use the actual, newly laid-out guest view dimensions in the existing
    // scene resize pipeline. Leave host geometry untouched by this callback.
    self.appSceneVC.shouldSkipDebounceOnce = YES;
    [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.peripheryInsets = UIEdgeInsetsZero;
        settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
    }];
}

- (void)maximizeWindow {
    if (LCSharedUtils.isIntegratedZagStore) {
        [self zagToggleMaximized];
        return;
    }
    void (^updateSettingsBlock)(UIMutableApplicationSceneSettings *settings);
    
    [self.view layoutIfNeeded];
    if (self.isMaximized) {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateWindowedFrameWithSettings:settings];
        };
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, self.originalFrame.size.width, self.originalFrame.size.height);
        if (LCSharedUtils.isIntegratedZagStore) {
            CGRect safe = [self zagAvailableFrame];
            newFrame = [self zagClampedFrame:CGRectMake(safe.origin.x + self.originalFrame.origin.x * safe.size.width,
                                                       safe.origin.y + self.originalFrame.origin.y * safe.size.height,
                                                       self.originalFrame.size.width, self.originalFrame.size.height)];
            self.isMaximized = NO;
            [self updateVerticalConstraints];
        }
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.view.frame = newFrame;
            self.view.layer.borderWidth = 1;
            self.resizeHandle.alpha = 1;
            
            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];
            
            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            self.isMaximized = NO;
            UIImage *maximizeImage = [UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right.circle"];
            UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            self.maximizeButton.image = [maximizeImage imageWithConfiguration:maximizeConfig];
            [self zagShowMaximizeState:NO];
        }];
    } else {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateMaximizedFrameWithSettings:settings];
        };
        [self updateOriginalFrame];
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.isMaximized = YES;
            [self updateVerticalConstraints];
            
            self.view.layer.borderWidth = 0;
            self.resizeHandle.alpha = 0;
            
            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];
            
            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            UIImage *restoreImage = [UIImage systemImageNamed:@"arrow.down.right.and.arrow.up.left.circle"];
            UIImageConfiguration *restoreConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            self.maximizeButton.image = [restoreImage imageWithConfiguration:restoreConfig];
            [self zagShowMaximizeState:YES];
        }];
    }
}

- (void)appSceneVCAppDidExit:(AppSceneViewController*)vc {
    if (@available(iOS 16.0, *)) [PiPManager.shared guestEnded:vc];
    BOOL skipTerminationScreen = !LCSharedUtils.isIntegratedZagStore && [NSUserDefaults.lcSharedDefaults boolForKey:@"LCSkipTerminatedScreen"];
    BOOL isManual = _isAppTerminationRequested;
    if (LCSharedUtils.isIntegratedZagStore && !isManual) {
        [MultitaskDockManager.shared zagSessionEndedUnexpectedly:self.navigationItem.title ?: (vc.bundleId ?: @"")];
    }
    if (LCSharedUtils.isIntegratedZagStore) [MultitaskDockManager.shared removeRunningApp:self.dataUUID];
    if(isManual || skipTerminationScreen) {
        
        MultitaskDockManager *dock = [MultitaskDockManager shared];
        [dock removeRunningApp:self.dataUUID];
        
        self.view.layer.masksToBounds = NO;
        [UIView transitionWithView:self.view duration:0.4 options:UIViewAnimationOptionTransitionCurlUp animations:^{
            self.view.hidden = YES;
        } completion:^(BOOL b){
            [self.view removeFromSuperview];
        }];
        
        if(skipTerminationScreen) {
            [MultitaskRelaunchManager scheduleRelaunchIfNeededWithBundleId:self.appSceneVC.bundleId dataUUID:self.dataUUID isManualTermination:isManual];
        }
    } else if (LCSharedUtils.isIntegratedZagStore) {
        // Build 85: say what happened and offer to reopen through Containers.
        if (@available(iOS 16.0, *)) {
            UIView *recovery = [ZagWindowChrome recoveryViewFor:self name:self.navigationItem.title ?: (vc.bundleId ?: @"")];
            recovery.frame = self.view.bounds;
            recovery.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [self.view addSubview:recovery];
            self.zagPill.hidden = YES;
            if (self.isMaximized) { self.navigationBar.hidden = NO; self.navigationBar.alpha = 1; }
        }
    } else {
        UILabel *label = [[UILabel alloc] initWithFrame:self.view.bounds];
        label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        label.lineBreakMode = NSLineBreakByWordWrapping;
        label.numberOfLines = 0;
        label.text = NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", @"");
        label.textAlignment = NSTextAlignmentCenter;
        [self.view insertSubview:label atIndex:0];
    }
}

- (void)appSceneVC:(AppSceneViewController*)vc didInitializeWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if(error) {
            [vc appTerminationCleanUp];
            // Report the failure to the awaiting launcher so it does not hang.
            if (self.pidAvailableHandler) {
                void (^handler)(NSNumber *, NSError *) = self.pidAvailableHandler;
                self.pidAvailableHandler = nil;
                handler(nil, error);
            }
            // This view may already be leaving its window during cleanup:
            // present from whatever is frontmost so the reason stays visible.
            UIViewController *presenter = self.view.window ? self : nil;
            if (!presenter) {
                for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                    if (![scene isKindOfClass:UIWindowScene.class]) continue;
                    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                        if (window.isKeyWindow) presenter = window.rootViewController;
                    }
                }
                while (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed) presenter = presenter.presentedViewController;
            }
            if (!presenter) return;
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"lc.common.error".loc message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleCancel handler:nil]];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.copy".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
                UIPasteboard.generalPasteboard.string = error.localizedDescription;
            }]];
            [presenter presentViewController:alert animated:YES completion:nil];
        } else {
            self.pid = vc.pid;
            [self updateOriginalFrame];
            if (self.pidAvailableHandler) {
                // One-shot: it resumes a Swift continuation.
                void (^handler)(NSNumber *, NSError *) = self.pidAvailableHandler;
                self.pidAvailableHandler = nil;
                handler(@(self.pid), nil);
            }
        }
    });
}

- (void)appSceneVCWillActivateScene:(AppSceneViewController *)vc {
    // Set up initial settings such as frame, safe area, etc
    [self appSceneVC:vc didUpdateFromSettings:vc.presenter.scene.settings.mutableCopy transitionContext:nil lifecycleActionType:0];
}

- (void)appSceneVC:(AppSceneViewController*)vc didUpdateFromSettings:(UIMutableApplicationSceneSettings *)baseSettings transitionContext:(id)newContext lifecycleActionType:(uint32_t)actionType {
    if (LCSharedUtils.isIntegratedZagStore) {
        // Refit on orientation/scene changes using the current host bounds.
        // Do not restore an obsolete floating frame during a guest callback.
        CGRect target = self.isMaximized ? [self zagAvailableFrame] : [self zagClampedFrame:self.view.frame];
        if (!CGRectIsEmpty(target) && !CGRectEqualToRect(self.view.frame, target)) {
            self.view.frame = target;
        }
        [self.view layoutIfNeeded];
        [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.userInterfaceStyle = baseSettings.userInterfaceStyle;
            settings.interfaceOrientation = baseSettings.interfaceOrientation;
            settings.deviceOrientation = baseSettings.deviceOrientation;
            settings.foreground = YES;
            settings.peripheryInsets = UIEdgeInsetsZero;
            settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
            CGSize size = self.appSceneVC.view.bounds.size;
            if (!self.appSceneVC.usesHostingControllerAPI && self.scaleRatio > 0) {
                size.width /= self.scaleRatio;
                size.height /= self.scaleRatio;
            }
            if (UIInterfaceOrientationIsLandscape(settings.interfaceOrientation)) {
                settings.frame = CGRectMake(0, 0, size.height, size.width);
            } else {
                settings.frame = CGRectMake(0, 0, size.width, size.height);
            }
        }];
        return;
    }
    [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.userInterfaceStyle = baseSettings.userInterfaceStyle;
        settings.interfaceOrientation = baseSettings.interfaceOrientation;
        settings.deviceOrientation = baseSettings.deviceOrientation;
        settings.foreground = YES;
        
        if(self.isMaximized) {
            [self updateMaximizedFrameWithSettings:settings];
        } else {
            [self updateWindowedFrameWithSettings:settings];
        }
        CGRect newFrame = CGRectMake(0, 0, self.view.bounds.size.width, self.view.bounds.size.height - self.navigationBar.frame.size.height/self.scaleRatio);
        
        if(UIInterfaceOrientationIsLandscape(baseSettings.interfaceOrientation)) {
            settings.frame = CGRectMake(0, 0, newFrame.size.height, newFrame.size.width);
        } else {
            settings.frame = CGRectMake(0, 0, newFrame.size.width, newFrame.size.height);
        }
    }];
}

- (void)adjustNavigationBarButtonSpacingWithNegativeSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    if (!self.navigationBar || LCSharedUtils.isIntegratedZagStore) return;
    [self findAndAdjustButtonBarStackView:self.navigationBar withSpacing:spacing rightMargin:margin];
}

- (void)findAndAdjustButtonBarStackView:(UIView *)view withSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:NSClassFromString(@"_UIButtonBarStackView")]) {
            if ([subview respondsToSelector:@selector(setSpacing:)]) {
                [(_UIButtonBarStackView *)subview setSpacing:spacing];
            }
            
            if (subview.superview) {
                for (NSLayoutConstraint *constraint in subview.superview.constraints) {
                    if ((constraint.firstItem == subview && constraint.firstAttribute == NSLayoutAttributeTrailing) ||
                        (constraint.secondItem == subview && constraint.secondAttribute == NSLayoutAttributeTrailing)) {
                        constraint.constant = (constraint.firstItem == subview) ? -margin : margin;
                        break;
                    }
                }
                
                [subview setNeedsLayout];
                [subview.superview setNeedsLayout];
            }
            
            return;
        }
        
        [self findAndAdjustButtonBarStackView:subview withSpacing:spacing rightMargin:margin];
    }
}


- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = [change[NSKeyValueChangeNewKey] boolValue];
        if(bottomWindowBar) {
            self.navigationItem.leftBarButtonItems = self.navigationItem.rightBarButtonItems;
            self.navigationItem.rightBarButtonItems = nil;
            [self.view addArrangedSubview:self.navigationBar];
        } else {
            self.navigationItem.rightBarButtonItems = self.navigationItem.leftBarButtonItems;
            self.navigationItem.leftBarButtonItems = nil;
            [self.view insertArrangedSubview:self.navigationBar atIndex:0];
        }
        
        [self updateVerticalConstraints];
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
        
        if(_isMaximized) {
            if (LCSharedUtils.isIntegratedZagStore) {
                self.view.frame = [self zagAvailableFrame];
                [self.view layoutIfNeeded];
                [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
                    settings.peripheryInsets = UIEdgeInsetsZero;
                    settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
                }];
            } else {
                [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                    [self updateMaximizedFrameWithSettings:settings];
                }];
            }
        }
        [self.view layoutIfNeeded];
    }];
}

// Build 87: direct manipulation. The frame follows the finger on every
// gesture update: start frame plus total translation, measured in the host
// (which does not move), with animations and implicit layer actions off.
// Incremental deltas used to be lost whenever the clamp absorbed them, so the
// window fell behind the finger at the edges. Persistence happens at the end.
- (void)zagBeginDirectManipulation {
    CALayer *shown = self.view.layer.presentationLayer;
    if (shown && self.view.layer.animationKeys.count) self.view.frame = shown.frame;
    [self.view.layer removeAllAnimations];
    self.zagDragStartFrame = self.view.frame;
    self.zagDragging = YES;
    self.zagPreKeyboardFrame = CGRectZero;   // a window placed by hand stays where it is put
}

- (void)zagSetFrameDirectly:(CGRect)frame {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{ self.view.frame = frame; }];
    [CATransaction commit];
}

- (void)moveWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    
    if (LCSharedUtils.isIntegratedZagStore) {
        UIView *host = self.view.superview ?: self.view;
        if (sender.state == UIGestureRecognizerStateBegan || !self.zagDragging) [self zagBeginDirectManipulation];
        CGPoint t = [sender translationInView:host];
        CGRect frame = CGRectOffset(self.zagDragStartFrame, t.x, t.y);
        [self zagSetFrameDirectly:[self zagClampedFrame:frame]];
        [self zagUpdateSnapHint:sender.state];
        if (sender.state == UIGestureRecognizerStateEnded || sender.state == UIGestureRecognizerStateCancelled ||
            sender.state == UIGestureRecognizerStateFailed) {
            self.zagDragging = NO;
            [self updateOriginalFrame];
            if (sender.state == UIGestureRecognizerStateEnded) [self zagSnapAfterDrag];
            else [self zagSaveGeometry];
        }
        return;
    }
    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];
    self.view.center = CGPointMake(self.view.center.x + point.x, self.view.center.y + point.y);
    [self updateOriginalFrame];
}

- (void)resizeWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    
    if (LCSharedUtils.isIntegratedZagStore) {
        UIView *host = self.view.superview ?: self.view;
        if (sender.state == UIGestureRecognizerStateBegan || !self.zagDragging) [self zagBeginDirectManipulation];
        CGPoint t = [sender translationInView:host];
        CGRect frame = self.zagDragStartFrame;
        frame.size.width = MAX(50, frame.size.width + t.x);
        frame.size.height = MAX(50, frame.size.height + t.y);
        [self zagSetFrameDirectly:[self zagClampedFrame:frame]];
        if (sender.state == UIGestureRecognizerStateEnded || sender.state == UIGestureRecognizerStateCancelled ||
            sender.state == UIGestureRecognizerStateFailed) {
            self.zagDragging = NO;
            [self updateOriginalFrame];
            [self zagSaveGeometry];
        }
        return;
    }
    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];
    CGRect frame = self.view.frame;
    frame.size.width = MAX(50, frame.size.width + point.x);
    frame.size.height = MAX(50, frame.size.height + point.y);
    self.view.frame = frame;
    [self updateOriginalFrame];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (LCSharedUtils.isIntegratedZagStore) [ZagPictureInPicture windowBecameFront:self];
    // FIXME: how to bring view to front when touching the passthrough view?
    [self.view.superview bringSubviewToFront:self.view];
}

- (void)updateVerticalConstraints {
    // The constraints below join the app view, the bar and this window; they
    // can only be activated once all three share this view hierarchy.
    if (self.appSceneVC.view.superview != self.view || self.navigationBar.superview == nil) return;
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = !LCSharedUtils.isIntegratedZagStore && [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
        BOOL hideWindowBar = LCSharedUtils.isIntegratedZagStore ? self.isMaximized
            : (MultitaskDockManager.shared.isCollapsed && self.isMaximized);
        CGFloat navBarHeight = hideWindowBar ? 0 : 44;
        self.navigationBar.alpha = hideWindowBar ? 0 : 1;
        self.navigationBar.hidden = hideWindowBar;
        
        // Update safe area insets
        if(self.isMaximized && !LCSharedUtils.isIntegratedZagStore) {
            self.appSceneVC.shouldSkipDebounceOnce = YES;
            __weak typeof(self) weakSelf = self;
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [weakSelf updateMaximizedFrameWithSettings:settings];
            }];
        }
        
        [NSLayoutConstraint deactivateConstraints:self.activatedVerticalConstraints];
        if(bottomWindowBar) {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-navBarHeight],
                [self.navigationBar.heightAnchor constraintEqualToConstant:navBarHeight]
            ];
        } else {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:navBarHeight],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
                [self.navigationBar.heightAnchor constraintEqualToConstant:navBarHeight]
            ];
        }
        [NSLayoutConstraint activateConstraints:self.activatedVerticalConstraints];

        [self.view layoutIfNeeded];
    }];
}

- (UIEdgeInsets)updateMaximizedSafeAreaWithSettings:(UIMutableApplicationSceneSettings *)settings {
    BOOL bottomWindowBar = !LCSharedUtils.isIntegratedZagStore && [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    if(self.navigationBar.hidden) {
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets = UIEdgeInsetsZero;
    } else if(bottomWindowBar) {
        // allow the control bar to overlap the bottom safe area
        safeAreaInsets.bottom = 0;
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets.top = safeAreaInsets.left = safeAreaInsets.right = 0;
    } else {
        settings.peripheryInsets = UIEdgeInsetsMake(0, safeAreaInsets.left, safeAreaInsets.bottom, safeAreaInsets.right);
        safeAreaInsets.bottom = safeAreaInsets.left = safeAreaInsets.right = 0;
    }
    
    // scale peripheryInsets to match the scale ratio
    settings.peripheryInsets = UIEdgeInsetsMake(settings.peripheryInsets.top/_scaleRatio, settings.peripheryInsets.left/_scaleRatio, settings.peripheryInsets.bottom/_scaleRatio, settings.peripheryInsets.right/_scaleRatio);
    if(UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) {
        UIInterfaceOrientation currentOrientation = UIApp.statusBarOrientation;
        if(UIInterfaceOrientationIsLandscape(currentOrientation)) {
            safeAreaInsets.top = 0;
        }
        settings.safeAreaInsetsPortrait = LCUIEdgeInsetsRotateToOrientation(settings.peripheryInsets, currentOrientation);

    } else {
        settings.safeAreaInsetsPortrait = UIEdgeInsetsMake(settings.peripheryInsets.top, settings.peripheryInsets.left, settings.peripheryInsets.bottom, settings.peripheryInsets.right);
    }
    
    safeAreaInsets.bottom = 0;
    return safeAreaInsets;
}

- (void)updateMaximizedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    if (LCSharedUtils.isIntegratedZagStore) {
        // Guest content and controls already fit inside the host safe area.
        settings.peripheryInsets = UIEdgeInsetsZero;
        settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
        self.view.frame = [self zagAvailableFrame];
        return;
    }
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, [self updateMaximizedSafeAreaWithSettings:settings]);
    self.view.frame = maxFrame;
}

- (void)updateWindowedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    if (LCSharedUtils.isIntegratedZagStore) {
        CGRect safe = [self zagAvailableFrame];
        settings.peripheryInsets = UIEdgeInsetsZero;
        settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
        CGRect candidate = CGRectMake(safe.origin.x + self.originalFrame.origin.x * safe.size.width,
                                      safe.origin.y + self.originalFrame.origin.y * safe.size.height,
                                      self.originalFrame.size.width, self.originalFrame.size.height);
        self.view.frame = [self zagClampedFrame:candidate];
        return;
    }
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, safeAreaInsets);
    settings.peripheryInsets = UIEdgeInsetsZero;
    settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
    
    CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, self.originalFrame.size.width, self.originalFrame.size.height);
    CGPoint center = self.view.center;
    CGRect frame = CGRectZero;
    frame.size.width = MIN(newFrame.size.width, maxFrame.size.width);
    frame.size.height = MIN(newFrame.size.height, maxFrame.size.height);
    CGFloat oobOffset = MAX(30, frame.size.width - 30);
    frame.origin.x = MAX(maxFrame.origin.x - oobOffset, MIN(CGRectGetMaxX(maxFrame) - frame.size.width + oobOffset, center.x - frame.size.width / 2));
    frame.origin.y = MAX(maxFrame.origin.y, MIN(center.y - frame.size.height / 2, CGRectGetMaxY(maxFrame) - frame.size.height));
    [UIView animateWithDuration:0.3 animations:^{
        self.view.frame = frame;
    }];
}

- (void)updateOriginalFrame {
    if(_isMaximized) return;
    if (LCSharedUtils.isIntegratedZagStore) {
        CGRect safe = [self zagAvailableFrame];
        if (safe.size.width <= 0 || safe.size.height <= 0) return;
        CGRect frame = [self zagClampedFrame:self.view.frame];
        self.originalFrame = CGRectMake((frame.origin.x - safe.origin.x) / safe.size.width,
                                       (frame.origin.y - safe.origin.y) / safe.size.height,
                                       frame.size.width, frame.size.height);
        return;
    }
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
    // save origin as normalized coordinates
    self.originalFrame = CGRectMake(self.view.frame.origin.x / maxFrame.size.width, self.view.frame.origin.y / maxFrame.size.height, self.view.frame.size.width, self.view.frame.size.height);
}

@end
