// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagWindowGeometryBridge.swift — per-profile window geometry for the
//  Objective-C window controller (Build 84). Store preferences only.
//

import Foundation
import CoreGraphics

@objc public final class ZagWindowGeometryBridge: NSObject {
    @objc public static func saveFrame(_ frame: CGRect, available: CGRect, maximized: Bool, profile: String) {
        guard let relative = ZagGuestPreferences.WindowFrame.relative(frame, in: available, maximized: maximized) else { return }
        ZagGuestPreferences.setWindowFrame(relative, profile: profile)
    }

    @objc public static func restoreFrame(_ frame: UnsafeMutablePointer<CGRect>, maximized: UnsafeMutablePointer<ObjCBool>,
                                          available: CGRect, profile: String) -> Bool {
        guard available.width > 0, available.height > 0,
              let stored = ZagGuestPreferences.windowFrame(profile: profile) else { return false }
        frame.pointee = stored.rect(in: available)
        maximized.pointee = ObjCBool(stored.maximized)
        return true
    }

    @objc public static func forgetProfile(_ profile: String) {
        ZagGuestPreferences.setWindowFrame(nil, profile: profile)
    }
}
