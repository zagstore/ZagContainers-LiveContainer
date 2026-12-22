// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagRuntimeMemory.swift — Zag Containers runtime memory (Build 84)
//
//  What the installed runtime is actually signed with, what each running guest
//  session was allowed when it started, and memory-pressure handling for
//  concurrent sessions. Read-only: nothing here changes a signature, a profile
//  or any guest data.
//

import Foundation
import UIKit

/// One running guest session's memory, as LiveProcess measured it with
/// `os_proc_available_memory()` before any guest code ran. LiveProcess runs
/// guest code, so the value is a diagnostic reading, not a security decision.
public struct ZagRuntimeMemorySample: Identifiable, Sendable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let bundle: String
    public let displayName: String
    public let availableBytes: Int64
}

public enum ZagRuntimeMemory {
    public static let increasedMemoryLimitKey = "com.apple.developer.kernel.increased-memory-limit"
    public static let extendedVirtualAddressingKey = "com.apple.developer.kernel.extended-virtual-addressing"

    /// The entitlements in the installed LiveProcess executable's signature, or
    /// nil when there is no embedded runtime or its signature cannot be read.
    public nonisolated static func installedRuntimeEntitlements() -> [String: Any]? {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let runtime = Bundle(url: plugins.appendingPathComponent("LiveProcess.appex")),
              let executable = runtime.executableURL else { return nil }
        return try? ZagRuntimeInstalledEntitlementsReader.entitlements(at: executable)
    }

    /// The `Entitlements` of LiveProcess's embedded provisioning profile.
    public nonisolated static func installedRuntimeProfileEntitlements() -> [String: Any]? {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let data = try? Data(contentsOf: plugins.appendingPathComponent("LiveProcess.appex/embedded.mobileprovision")),
              data.count <= 1 << 20,
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
        else { return nil }
        return plist["Entitlements"] as? [String: Any]
    }

    /// Running sessions with a reading. Sessions started before Build 84, or
    /// whose record is missing, are left out rather than estimated.
    @MainActor public static func runningSamples() -> [ZagRuntimeMemorySample] {
        guard #available(iOS 16.0, *) else { return [] }
        return AppSceneViewController.zagActiveControllers().compactMap { vc in
            guard vc.pid > 0, vc.isAppRunning else { return nil }
            let bytes = LCLaunchDiagnostics.initialAvailableMemory(forPID: vc.pid)
            guard bytes > 0 else { return nil }
            let running = ZagGuestSwitch.Running(bundle: vc.bundleId ?? "", dataFolder: vc.dataUUID, controller: vc)
            return ZagRuntimeMemorySample(pid: vc.pid, bundle: vc.bundleId ?? "",
                                          displayName: ZagGuestSwitch.displayName(running), availableBytes: bytes)
        }
    }
}

/// System memory-pressure events while guests run. Created lazily on the first
/// guest launch and stopped when the last session ends, so a Store with
/// Containers off or unused never observes anything.
@MainActor
public final class ZagRuntimeMemoryPressure: ObservableObject {
    public static let shared = ZagRuntimeMemoryPressure()

    public enum Level: Int, Comparable, Sendable {
        case normal = 0, warning = 1, critical = 2
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    @Published public private(set) var level: Level = .normal
    @Published public private(set) var lastEvent: Date?
    /// A concurrent launch is refused this long after a critical event.
    public static let criticalHold: TimeInterval = 90
    /// Sessions that ended without being closed by the user while pressure was raised.
    @Published public private(set) var terminatedUnderPressure: [String] = []

    /// Build 85: timed pressure events for Memory Management (newest last,
    /// at most 12, this launch of Zag Store only).
    public struct Event: Identifiable, Sendable {
        public enum Kind: Sendable { case warning, critical, closedByIOS }
        public let id = UUID()
        public let date: Date
        public let kind: Kind
        public let name: String?
    }
    @Published public private(set) var events: [Event] = []
    private func log(_ kind: Event.Kind, _ name: String? = nil) {
        events = Array((events + [Event(date: Date(), kind: kind, name: name)]).suffix(12))
    }

    private var source: DispatchSourceMemoryPressure?
    private var warningObserver: NSObjectProtocol?

    private init() {}

    public var isMonitoring: Bool { source != nil }

    /// Called when a guest session starts.
    public func sessionStarted() {
        guard source == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = source.data
            MainActor.assumeIsolated {
                self.record(event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal)
            }
        }
        source.resume()
        self.source = source
        warningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.record(.warning) }
        }
    }

    /// Called whenever a session ends; stops observing once none remain.
    public func sessionsChanged(running: Int) {
        guard running == 0 else { return }
        source?.cancel()
        source = nil
        if let warningObserver { NotificationCenter.default.removeObserver(warningObserver) }
        warningObserver = nil
        level = .normal
        Self.critical.lock.lock(); Self.critical.until = nil; Self.critical.lock.unlock()
    }

    /// A session ended without a user close. Attributed to memory only when
    /// pressure was raised in the last `criticalHold` seconds; never guessed.
    public func sessionEndedUnexpectedly(_ name: String) {
        guard raisedRecently else { return }
        terminatedUnderPressure = Array((terminatedUnderPressure + [name]).suffix(5))
        log(.closedByIOS, name)
        LCLaunchDiagnostics.record("memory-pressure-termination", detail: name)
    }

    public func clearTerminations() { terminatedUnderPressure = [] }

    public var raisedRecently: Bool {
        guard level >= .warning, let lastEvent else { return false }
        return Date().timeIntervalSince(lastEvent) < Self.criticalHold
    }

    /// True while a further concurrent session should not be admitted.
    public var refusesAdditionalSession: Bool {
        guard level == .critical, let lastEvent else { return false }
        return Date().timeIntervalSince(lastEvent) < Self.criticalHold
    }

    private final class CriticalBox: @unchecked Sendable {
        let lock = NSLock()
        var until: Date?
    }
    private nonisolated static let critical = CriticalBox()

    /// Thread-safe form of `refusesAdditionalSession` for the admission checks.
    public nonisolated static var refusesAdditionalSessionNow: Bool {
        critical.lock.lock(); defer { critical.lock.unlock() }
        return (critical.until ?? .distantPast) > Date()
    }

    func record(_ new: Level) {
        defer { level = new }
        if new == .critical {
            Self.critical.lock.lock()
            Self.critical.until = Date().addingTimeInterval(Self.criticalHold)
            Self.critical.lock.unlock()
        }
        if new >= .warning {
            if level != new || lastEvent.map({ Date().timeIntervalSince($0) > 10 }) ?? true { log(new == .critical ? .critical : .warning) }
            lastEvent = Date()
            LCLaunchDiagnostics.record("memory-pressure", detail: new == .critical ? "critical" : "warning")
        }
    }
}

/// Build 85: memory available to each guest when it started, as LiveProcess
/// measured it before guest code ran, kept with whether the installed runtime
/// was signed with Increased Memory Limit at the time. Only real readings;
/// the newest 20 of each kind.
public enum ZagMemoryStartLog {
    public struct Entry: Codable, Sendable, Equatable {
        public let bytes: Int64
        public let increasedLimit: Bool
        public let date: Date
    }
    static let key = "ZagStore.memory.guestStarts"
    static let kept = 20

    public static func entries(defaults: UserDefaults = .standard) -> [Entry] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    public static func record(_ bytes: Int64, increasedLimit: Bool, at date: Date = Date(), defaults: UserDefaults = .standard) {
        guard bytes > 0 else { return }
        var all = entries(defaults: defaults) + [Entry(bytes: bytes, increasedLimit: increasedLimit, date: date)]
        let with = all.filter(\.increasedLimit).suffix(kept), without = all.filter { !$0.increasedLimit }.suffix(kept)
        all = (Array(with) + Array(without)).sorted { $0.date < $1.date }
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: key) }
    }

    /// Median and count of each kind; nil for a kind with no reading.
    public static func summary(defaults: UserDefaults = .standard) -> (with: (Int64, Int)?, without: (Int64, Int)?) {
        func median(_ values: [Int64]) -> (Int64, Int)? {
            guard !values.isEmpty else { return nil }
            let sorted = values.sorted(), mid = sorted.count / 2
            return (sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid], sorted.count)
        }
        let all = entries(defaults: defaults)
        return (median(all.filter(\.increasedLimit).map(\.bytes)), median(all.filter { !$0.increasedLimit }.map(\.bytes)))
    }

    @MainActor private static var runtimeSignedCache: Bool?
    /// Whether the installed LiveProcess signature has Increased Memory Limit.
    @MainActor static var runtimeHasIncreasedLimit: Bool {
        if let cached = runtimeSignedCache { return cached }
        let value = (ZagRuntimeMemory.installedRuntimeEntitlements()?[ZagRuntimeMemory.increasedMemoryLimitKey] as? Bool) == true
        runtimeSignedCache = value
        return value
    }

    /// Called after a guest launch returns: records the session's reading once
    /// LiveProcess has published it (it may take a moment).
    @MainActor static func recordLaunch(profile: String?) {
        guard #available(iOS 16.0, *), let profile else { return }
        func attempt(_ remaining: Int) {
            // The session may still be starting (no pid yet): try again shortly.
            guard let vc = AppSceneViewController.zagActiveControllers().first(where: { $0.dataUUID == profile }) else { return }
            let bytes = vc.pid > 0 ? LCLaunchDiagnostics.initialAvailableMemory(forPID: vc.pid) : 0
            if bytes > 0 { record(bytes, increasedLimit: runtimeHasIncreasedLimit); return }
            guard remaining > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { attempt(remaining - 1) } }
        }
        attempt(5)
    }
}
