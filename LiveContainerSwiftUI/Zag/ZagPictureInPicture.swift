//
//  ZagPictureInPicture.swift
//  Zag Containers: system Picture in Picture for a guest window, built on
//  LiveContainer's PiPManager (AVPictureInPictureVideoCallViewController).
//
//  What iOS provides: the guest's live picture keeps showing in the system
//  Picture in Picture window over other apps. It's presentation only: iOS
//  doesn't pass touches to Picture in Picture content, so the app can't be
//  used there. Restoring brings Zag Store forward with the same window, the
//  same guest process and the same profile. One Picture in Picture window at
//  a time, system-wide. Zag Store's existing audio background mode is what
//  iOS requires; nothing else keeps it running, and when Picture in Picture
//  ends iOS suspends Zag Store as usual.
//

import AVKit
import UIKit

@available(iOS 16.0, *)
@objc public final class ZagPictureInPicture: NSObject {
	static let automaticKey = "ZagContainersAutomaticPiP"

	@objc public static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

	/// Containers setting: start Picture in Picture for the front window
	/// when leaving Zag Store. Off by default.
	static var automatic: Bool {
		get { UserDefaults.lcShared().bool(forKey: automaticKey) }
		set {
			UserDefaults.lcShared().set(newValue, forKey: automaticKey)
			if !newValue { PiPManager.shared.cancelAutomaticPiP() }
		}
	}

	static func isActive(_ vc: DecoratedAppSceneViewController) -> Bool {
		PiPManager.shared.isPiP(withDecoratedVC: vc)
	}

	/// The window shown in Picture in Picture now, when it isn't this one.
	static func otherActiveTitle(than vc: DecoratedAppSceneViewController) -> String? {
		isActive(vc) ? nil : PiPManager.shared.activeWindowTitle
	}

	/// The options-panel action. Starting replaces another window's Picture
	/// in Picture; iOS itself ends any other app's.
	static func toggle(_ vc: DecoratedAppSceneViewController) {
		guard isSupported else { return }
		if isActive(vc) { PiPManager.shared.stopPiP() }
		else if vc.appSceneVC.isAppRunning { PiPManager.shared.startPiP(withVC: vc.appSceneVC) }
	}

	/// The front window is the one iOS may move into Picture in Picture when
	/// Zag Store goes to the background (setting on).
	@objc public static func windowBecameFront(_ vc: DecoratedAppSceneViewController) {
		guard automatic, isSupported, vc.appSceneVC.isAppRunning, !vc.view.isHidden else { return }
		PiPManager.shared.prepareAutomaticPiP(withVC: vc.appSceneVC)
	}
}
