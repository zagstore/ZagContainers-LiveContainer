// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagGuestPreferences.swift — per-guest and per-profile preferences (Build 84)
//
//  Kept in the Store's own preferences, keyed by the guest's installed bundle
//  folder and profile folder. Never written into the sealed guest bundle, its
//  launch copy or the shared runtime App Group (which guest code can write).
//

import Foundation
import CoreGraphics

enum ZagGuestPreferences {
    private static let namesKey = "ZagStore.containers.customNames"
    private static let autoBackupKey = "ZagStore.containers.autoBackupBeforeUpdate"
    private static let windowsKey = "ZagStore.containers.windowFrames"
    static let maximumNameLength = 60

    private static var defaults: UserDefaults { .standard }

    // MARK: Custom display name

    static func customName(_ bundle: String) -> String? {
        (defaults.dictionary(forKey: namesKey)?[bundle] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Empty or whitespace removes the custom name.
    static func setCustomName(_ name: String?, for bundle: String) {
        guard !bundle.isEmpty else { return }
        var all = defaults.dictionary(forKey: namesKey) ?? [:]
        let cleaned = name.map(clean) ?? ""
        all[bundle] = cleaned.isEmpty ? nil : cleaned
        defaults.set(all, forKey: namesKey)
    }

    static func clean(_ name: String) -> String {
        let visible = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        return String(String.UnicodeScalarView(visible)).trimmingCharacters(in: .whitespaces)
            .prefix(maximumNameLength).description
    }

    @MainActor static func displayName(_ model: LCAppModel) -> String {
        customName(model.appInfo.relativeBundlePath ?? "") ?? model.appInfo.displayName() ?? "App"
    }

    // MARK: Automatic backup before update

    static func backsUpBeforeUpdate(_ bundle: String) -> Bool {
        (defaults.dictionary(forKey: autoBackupKey)?[bundle] as? Bool) ?? false
    }

    static func setBacksUpBeforeUpdate(_ value: Bool, for bundle: String) {
        guard !bundle.isEmpty else { return }
        var all = defaults.dictionary(forKey: autoBackupKey) ?? [:]
        all[bundle] = value ? true : nil
        defaults.set(all, forKey: autoBackupKey)
    }

    // MARK: Per-profile window geometry

    /// The window frame last used for a profile, as fractions of the host
    /// bounds (so it survives rotation and different window sizes).
    struct WindowFrame: Codable, Equatable {
        var x: Double, y: Double, width: Double, height: Double
        var maximized: Bool

        /// Nil unless every value is finite and within the unit square.
        func validated() -> WindowFrame? {
            let values = [x, y, width, height]
            guard values.allSatisfy({ $0.isFinite }), width > 0.05, height > 0.05, width <= 1, height <= 1,
                  x >= 0, y >= 0, x + width <= 1.0001, y + height <= 1.0001 else { return nil }
            return self
        }

        func rect(in bounds: CGRect) -> CGRect {
            CGRect(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height,
                   width: width * bounds.width, height: height * bounds.height)
        }

        static func relative(_ rect: CGRect, in bounds: CGRect, maximized: Bool) -> WindowFrame? {
            guard bounds.width > 0, bounds.height > 0 else { return nil }
            let clipped = rect.intersection(bounds)
            guard !clipped.isNull else { return nil }
            return WindowFrame(x: (clipped.minX - bounds.minX) / bounds.width, y: (clipped.minY - bounds.minY) / bounds.height,
                               width: clipped.width / bounds.width, height: clipped.height / bounds.height,
                               maximized: maximized).validated()
        }
    }

    static func windowFrame(profile: String) -> WindowFrame? {
        guard let data = (defaults.dictionary(forKey: windowsKey)?[profile] as? Data),
              let frame = try? JSONDecoder().decode(WindowFrame.self, from: data) else { return nil }
        return frame.validated()
    }

    static func setWindowFrame(_ frame: WindowFrame?, profile: String) {
        guard UUID(uuidString: profile) != nil else { return }
        var all = defaults.dictionary(forKey: windowsKey) ?? [:]
        all[profile] = frame?.validated().flatMap { try? JSONEncoder().encode($0) }
        // Bounded: profiles that no longer exist are dropped by `forgetProfile`.
        if all.count > 256 { all.removeValue(forKey: all.keys.sorted().first!) }
        defaults.set(all, forKey: windowsKey)
    }

    // Build 85: when each profile was last opened, recorded at launch. Shown
    // only when recorded; profiles opened before Build 85 have no date.
    private static let openedKey = "ZagStore.containers.profileOpened"

    static func recordOpened(profile: String, at date: Date = Date()) {
        guard UUID(uuidString: profile) != nil else { return }
        var all = defaults.dictionary(forKey: openedKey) ?? [:]
        all[profile] = date.timeIntervalSince1970
        if all.count > 512, let oldest = all.min(by: { ($0.value as? Double ?? 0) < ($1.value as? Double ?? 0) })?.key {
            all.removeValue(forKey: oldest)
        }
        defaults.set(all, forKey: openedKey)
    }

    static func lastOpened(profile: String) -> Date? {
        (defaults.dictionary(forKey: openedKey)?[profile] as? Double).map(Date.init(timeIntervalSince1970:))
    }

    /// Called when a profile is deleted, so nothing about it is kept.
    static func forgetProfile(_ profile: String) {
        var all = defaults.dictionary(forKey: windowsKey) ?? [:]
        all[profile] = nil
        defaults.set(all, forKey: windowsKey)
        var opened = defaults.dictionary(forKey: openedKey) ?? [:]
        opened[profile] = nil
        defaults.set(opened, forKey: openedKey)
    }

    /// Called when a guest is removed.
    static func forgetGuest(_ bundle: String) {
        setCustomName(nil, for: bundle)
        setBacksUpBeforeUpdate(false, for: bundle)
    }
}

/// Build 84: measured launch durations, from the Open action until LiveProcess
/// reported its process (the guest bundle check, launch-copy publication and
/// process start). The newest ten per app; nothing is estimated.
enum ZagLaunchTiming {
    private static let key = "ZagStore.containers.launchTimings"
    static let kept = 10

    static func record(_ seconds: TimeInterval, bundle: String) {
        guard !bundle.isEmpty, seconds.isFinite, seconds > 0, seconds < 600 else { return }
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        let list = ((all[bundle] as? [Double]) ?? []) + [seconds]
        all[bundle] = Array(list.suffix(kept))
        UserDefaults.standard.set(all, forKey: key)
    }

    static func samples(_ bundle: String) -> [Double] {
        (UserDefaults.standard.dictionary(forKey: key)?[bundle] as? [Double]) ?? []
    }

    /// Median of the recorded launches, or nil with fewer than one sample.
    static func median(_ bundle: String) -> Double? {
        let sorted = samples(bundle).sorted()
        guard !sorted.isEmpty else { return nil }
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
