//
//  PiPManager.h
//  LiveContainer
//
//  Created by s s on 2025/6/3.
//
@import Foundation;
@import AVKit;
@import UIKit;
#import "../../LiveContainer/FoundationPrivate.h"
#import "AppSceneViewController.h"

/// Posted on the main queue whenever Picture in Picture starts, stops or fails.
extern NSNotificationName const ZagPiPStateDidChangeNotification;

API_AVAILABLE(ios(16.0))
@interface PiPManager : NSObject<AVPictureInPictureControllerDelegate>
@property (class, nonatomic, readonly) PiPManager *shared;
@property (nonatomic, readonly) bool isPiP;
- (BOOL)isPiPWithVC:(AppSceneViewController*)vc;
- (BOOL)isPiPWithDecoratedVC:(UIViewController*)vc;
- (void)stopPiP;
- (void)startPiPWithVC:(AppSceneViewController*)vc;
/// Zag Store: prepare (without starting) system Picture in Picture for this
/// window so iOS can start it automatically when Zag Store goes to the
/// background. Never replaces an active Picture in Picture session.
- (void)prepareAutomaticPiPWithVC:(AppSceneViewController*)vc;
/// Zag Store: withdraw a prepared, inactive automatic session.
- (void)cancelAutomaticPiP;
/// Zag Store: the guest of this window ended; end its Picture in Picture.
- (void)guestEnded:(AppSceneViewController*)vc;
/// Window title of the guest currently shown in Picture in Picture.
@property (nonatomic, readonly, nullable) NSString *activeWindowTitle;

@end
