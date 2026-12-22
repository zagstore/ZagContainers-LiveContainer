// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagHostLibrary.swift — Zag Containers host
//
//  Management operations on installed guests and their data profiles.
//  A data profile is a separate folder inside this host's own iOS sandbox.
//  Guests all run in the host's sandbox; profiles keep their files apart
//  but are not separate iOS security sandboxes.
//

import CryptoKit
import Foundation
import CoreFoundation
import UIKit
import Security

@MainActor
enum ZagHostLibrary {
    private(set) static var profileMaintenanceActive = false

    private static func beginProfileMaintenance() throws {
        guard !profileMaintenanceActive, !ZagGuestSwitch.inProgress, !ZagGuestSwitch.launchClaimed,
              ZagGuestSwitch.running().isEmpty else {
            throw ZagDataArchive.Failure.refused("Close the running app and wait for other profile operations before continuing.")
        }
        profileMaintenanceActive = true
    }

    private static func requireIdleProfileManagement() throws {
        guard !profileMaintenanceActive, !ZagGuestSwitch.inProgress, !ZagGuestSwitch.launchClaimed,
              ZagGuestSwitch.running().isEmpty else {
            throw ZagDataArchive.Failure.refused("Close the running app and wait for other profile operations before continuing.")
        }
    }

	static var installer: ZagGuestInstaller {
		var installer = ZagGuestInstaller(applications: LCPath.bundlePath, data: LCPath.dataPath, hostIdentifier: ZagHostIdentity.bundleIdentifier,
						  teamIdentifier: ZagHostIdentity.teamIdentifier, trustedKeys: ZagHostIdentity.trustedKeys)
#if ZAG_RUNTIME_LAB_LEGACY_IMPORT
		installer.legacyTarget = ZagRuntimeLabLegacyImport.target
#endif
		return installer
	}

	static var guests: [LCAppModel] {
		(DataManager.shared.model.apps + DataManager.shared.model.hiddenApps)
			.filter { !$0.appInfo.isShared && $0.appInfo.relativeBundlePath != nil }
			.sorted { ($0.appInfo.displayName() ?? "").localizedCaseInsensitiveCompare($1.appInfo.displayName() ?? "") == .orderedAscending }
	}

	// MARK: Install (from a package Zag Store prepared)

	static func install(package: URL, approved: ZagGuestInstaller.Review) async throws -> LCAppModel {
        try beginProfileMaintenance()
        defer { profileMaintenanceActive = false }
        guard ZagRuntimeSharedStorage.containersHostAllowed() else {
            throw ZagGuestInstaller.Failure.refused("Zag Containers is unavailable or turned off.")
        }
		// Build 84: an update of an app with "Back Up Before Updates" first backs
		// up every profile to Zag Store's own storage. If that fails, the update
		// is not installed.
		if approved.installedVersion != nil,
		   let existing = guests.first(where: { $0.appInfo.relativeBundlePath == approved.manifest.bundleName }),
		   ZagGuestPreferences.backsUpBeforeUpdate(approved.manifest.bundleName) {
			do { try await automaticBackup(existing) }
			catch {
				throw ZagDataArchive.Failure.refused(ZagRuntimeTextBridge.text(
					"The automatic backup before this update failed, so the update was not installed: {0}", error.localizedDescription))
			}
		}
		let installer = installer
		let result = try await Task.detached { try installer.install(package: package, approved: approved) }.value
		guard let info = LCAppInfo(bundlePath: LCPath.bundlePath.appendingPathComponent(result.bundleName).path) else {
			throw ZagDataArchive.Failure.refused("The installed guest could not be read.")
		}
		info.relativeBundlePath = result.bundleName
		info.isShared = false
		if !result.replaced {
			info.spoofSDKVersion = true
			if info.installationDate == nil { info.installationDate = Date.now }
		}
		let shared = DataManager.shared.model
		let wasHidden = shared.hiddenApps.contains { $0.appInfo.relativeBundlePath == result.bundleName }
		shared.apps.removeAll { $0.appInfo.relativeBundlePath == result.bundleName }
		shared.hiddenApps.removeAll { $0.appInfo.relativeBundlePath == result.bundleName }
		let model = LCAppModel(appInfo: info)
		if wasHidden { shared.hiddenApps.append(model) } else { shared.apps.append(model) }
		if let schemes = info.urlSchemes() as? [String], !schemes.isEmpty {
			ZagSharedStorageGuard.updateGuestURLSchemes(adding: schemes, in: UserDefaults.lcShared())
		}
		for container in model.uiContainers where container.keychainGroupId < 0 {
			container.makeLCContainerInfoPlist(appIdentifier: info.bundleIdentifier() ?? "", keychainGroupId: freeKeychainGroup(model) ?? 0)
		}
		NSLog("ZAG-CONTAINERS installed %@ (%@) data=%@ replaced=%d", result.bundleName, result.manifest.version ?? "", result.dataUUID, result.replaced)
		return model
	}

	// MARK: Profiles

	static func freeKeychainGroup(_ model: LCAppModel) -> Int? {
		var free = Set(0..<SharedModel.keychainAccessGroupCount)
		for container in model.uiContainers { free.remove(container.keychainGroupId) }
		return free.randomElement()
	}

	static func addProfile(_ model: LCAppModel, name: String, folderName: String = UUID().uuidString) throws -> LCContainer {
        try requireIdleProfileManagement()
		guard let group = freeKeychainGroup(model), let bundleID = model.appInfo.bundleIdentifier() else {
			throw ZagDataArchive.Failure.refused("No more profiles can be added to this app.")
		}
		let folder = LCPath.dataPath.appendingPathComponent(folderName)
		for sub in ["Documents", "Library/Preferences", "Library/Caches", "tmp"] {
			try FileManager.default.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
		}
		let container = LCContainer(folderName: folderName, name: name, isShared: false)
		model.uiContainers.append(container)
		if model.uiDefaultDataFolder == nil {
			model.uiDefaultDataFolder = folderName
			model.appInfo.dataUUID = folderName
			model.uiSelectedContainer = container
		}
		model.appInfo.containers = model.uiContainers
		container.makeLCContainerInfoPlist(appIdentifier: bundleID, keychainGroupId: group)
		DataManager.shared.model.appDataFolderNames.append(folderName)
		model.objectWillChange.send()
		return container
	}

	static func rename(_ container: LCContainer, of model: LCAppModel, to name: String) {
		let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !name.isEmpty else { return }
		container.name = name
		container.makeLCContainerInfoPlist(appIdentifier: model.appInfo.bundleIdentifier() ?? "", keychainGroupId: container.keychainGroupId)
		model.appInfo.containers = model.uiContainers
		model.objectWillChange.send()
	}

	static func makeDefault(_ container: LCContainer, of model: LCAppModel) {
		model.appInfo.dataUUID = container.folderName
		model.uiDefaultDataFolder = container.folderName
		model.uiSelectedContainer = container
		model.objectWillChange.send()
	}

	/// Deletes a profile and its data. The app keeps at least one profile.
	static func deleteProfile(_ container: LCContainer, of model: LCAppModel) throws {
        try requireIdleProfileManagement()
		guard model.uiContainers.count > 1 else { throw ZagDataArchive.Failure.refused("An app keeps at least one profile. Erase its data instead.") }
		try removeDataFolder(container.folderName)
		model.uiContainers.removeAll { $0.folderName == container.folderName }
		ZagGuestPreferences.forgetProfile(container.folderName)
		if model.uiDefaultDataFolder == container.folderName, let next = model.uiContainers.first { makeDefault(next, of: model) }
		if model.uiSelectedContainer?.folderName == container.folderName { model.uiSelectedContainer = model.uiContainers.first }
		model.appInfo.containers = model.uiContainers
		model.objectWillChange.send()
	}

	/// Erases a profile's data and leaves it empty, keeping its name.
	static func eraseProfile(_ container: LCContainer, of model: LCAppModel) throws {
        try requireIdleProfileManagement()
		let group = container.keychainGroupId
		try removeDataFolder(container.folderName)
		for sub in ["Documents", "Library/Preferences", "Library/Caches", "tmp"] {
			try FileManager.default.createDirectory(at: LCPath.dataPath.appendingPathComponent(container.folderName + "/" + sub), withIntermediateDirectories: true)
		}
		container.makeLCContainerInfoPlist(appIdentifier: model.appInfo.bundleIdentifier() ?? "", keychainGroupId: group)
	}

	private static func removeDataFolder(_ name: String) throws {
		guard UUID(uuidString: name) != nil else { throw ZagDataArchive.Failure.refused("This profile cannot be removed here.") }
		let folder = LCPath.dataPath.appendingPathComponent(name)
		if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
		removeScopedPasswords(name)
		LCUtils.removeAppKeychain(dataUUID: name)
		DataManager.shared.model.appDataFolderNames.removeAll { $0 == name }
	}

	/// Only called by explicit profile erase/removal. Enumerate attributes,
	/// never password data, then delete by exact persistent reference.
	private static func removeScopedPasswords(_ name: String) {
		guard let uuid = UUID(uuidString: name) else { return }
		let prefix = "zag." + uuid.uuidString + "."
		for (kind, field) in [(kSecClassGenericPassword, kSecAttrService), (kSecClassInternetPassword, kSecAttrServer)] {
			let query: [String: Any] = [
				kSecClass as String: kind, kSecMatchLimit as String: kSecMatchLimitAll,
				kSecReturnAttributes as String: true, kSecReturnPersistentRef as String: true,
				kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
			]
			var result: CFTypeRef?
			guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
				  let items = result as? [[String: Any]] else { continue }
			for item in items {
				guard let service = item[field as String] as? String, service.hasPrefix(prefix),
					  let ref = item[kSecValuePersistentRef as String] as? Data else { continue }
				SecItemDelete([kSecValuePersistentRef as String: ref] as CFDictionary)
			}
		}
	}

	// MARK: Removal

	/// Removes the app. With `keepData`, its profiles stay and are reattached
	/// when the same app is installed again.
	static func remove(_ model: LCAppModel, keepData: Bool) throws {
        try requireIdleProfileManagement()
		guard let relative = model.appInfo.relativeBundlePath, ZagGuestInstaller.isSafeRelativePath(relative), !relative.contains("/"),
			  let bundleID = model.appInfo.bundleIdentifier() else { throw ZagDataArchive.Failure.refused("This app cannot be removed here.") }
		if (LCSharedUtils.zagRunningGuests() ?? [:]).values.contains(relative) {
			throw ZagDataArchive.Failure.refused("Close this app before removing it.")
		}
		let bundle = LCPath.bundlePath.appendingPathComponent(relative)
		let info = (try? Data(contentsOf: bundle.appendingPathComponent("LCAppInfo.plist")))
			.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
		if keepData { try installer.retain(bundleIdentifier: bundleID, info: info) }
		// Launch copy first, so no launchable copy outlives the installed app.
		try ZagGuestLaunchCopy.removeLaunchCopy(relative)
		try FileManager.default.removeItem(at: bundle)
		if !keepData { ZagGuestPreferences.forgetGuest(relative) }
		try? FileManager.default.removeItem(at: ZagGuestLaunchCopy.recordURL(relative))
		ZagGuestIconCache.removeCache(bundleName: relative)
		if !keepData { for container in model.uiContainers { try? removeDataFolder(container.folderName) } }
		DataManager.shared.model.apps.removeAll { $0 == model }
		DataManager.shared.model.hiddenApps.removeAll { $0 == model }
		if let schemes = model.appInfo.urlSchemes() as? [String] {
			ZagSharedStorageGuard.updateGuestURLSchemes(removing: schemes, in: UserDefaults.lcShared())
		}
	}

	// MARK: Backup

	// MARK: Automatic backups and cache cleanup (Build 84)

	/// Zag Store's private Application Support, never the shared runtime storage.
	static var automaticBackupFolder: URL? {
		FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
			.appendingPathComponent("ZagContainerBackups", isDirectory: true)
	}
	static let automaticBackupsKept = 3

	static func automaticBackups(_ model: LCAppModel) -> [URL] {
		guard let root = automaticBackupFolder, let bundle = model.appInfo.relativeBundlePath,
			  ZagGuestInstaller.isSafeRelativePath(bundle), !bundle.contains("/") else { return [] }
		let folder = root.appendingPathComponent(bundle, isDirectory: true)
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
		return files.filter { $0.pathExtension == ZagDataArchive.fileExtension }.sorted {
			let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
			let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
			return a > b
		}
	}

	/// Backs up every profile, then keeps the newest `automaticBackupsKept`
	/// per profile count. Caller holds profile maintenance.
	private static func automaticBackup(_ model: LCAppModel) async throws {
		guard let root = automaticBackupFolder, let bundle = model.appInfo.relativeBundlePath,
			  ZagGuestInstaller.isSafeRelativePath(bundle), !bundle.contains("/") else {
			throw ZagDataArchive.Failure.refused("No backup location is available.")
		}
		let folder = root.appendingPathComponent(bundle, isDirectory: true)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		for container in model.uiContainers {
			let archive = try await backupFiles(container, of: model)
			let target = folder.appendingPathComponent(archive.lastPathComponent)
			try FileManager.default.moveItem(at: archive, to: target)
		}
		let keep = automaticBackupsKept * max(model.uiContainers.count, 1)
		for old in automaticBackups(model).dropFirst(keep) { try? FileManager.default.removeItem(at: old) }
		NSLog("ZAG-CONTAINERS automatic backup of %@: %d profile(s)", bundle, model.uiContainers.count)
	}

	/// Removes only `Library/Caches` and `tmp` contents of one profile, never
	/// while any guest runs or launches. Returns the bytes freed.
	static func clearCaches(_ container: LCContainer) async throws -> Int64 {
		try beginProfileMaintenance()
		defer { profileMaintenanceActive = false }
		guard UUID(uuidString: container.folderName) != nil else { throw ZagDataArchive.Failure.refused("This profile cannot be changed here.") }
		let profile = LCPath.dataPath.appendingPathComponent(container.folderName, isDirectory: true)
		return try await Task.detached(priority: .utility) { () -> Int64 in
			let fm = FileManager.default
			var freed: Int64 = 0
			for sub in ["Library/Caches", "tmp"] {
				let folder = profile.appendingPathComponent(sub, isDirectory: true)
				var isDirectory: ObjCBool = false
				guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue,
					  (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
				for item in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
					let file = (try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0
					freed += Int64(file) + ZagHostLibrary.size(of: item)
					try fm.removeItem(at: item)
				}
			}
			return freed
		}.value
	}

	static var exportFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("ZagExports", isDirectory: true) }

	static func backup(_ container: LCContainer, of model: LCAppModel) async throws -> URL {
        try beginProfileMaintenance()
        defer { profileMaintenanceActive = false }
        return try await backupFiles(container, of: model)
    }

    private static func backupFiles(_ container: LCContainer, of model: LCAppModel) async throws -> URL {
		let folder = LCPath.dataPath.appendingPathComponent(container.folderName)
		let bundleID = model.appInfo.bundleIdentifier() ?? ""
		let safeName = (model.appInfo.displayName() ?? "App").components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
		let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
		try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
		let output = exportFolder.appendingPathComponent("\(safeName)-\(stamp)-\(UUID().uuidString).\(ZagDataArchive.fileExtension)")
		let name = container.name
        do {
            try await Task.detached(priority: .utility) {
                try ZagDataArchive.export(profile: folder, bundleIdentifier: bundleID, profileName: name, to: output)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
		return output
	}

	/// Restores a backup as a new profile of `model`.
	static func restore(_ backup: URL, to model: LCAppModel) async throws -> LCContainer {
        try beginProfileMaintenance()
        defer { profileMaintenanceActive = false }
        return try await restoreFiles(backup, to: model)
    }

    /// Data-only duplication uses the existing verified archive reader.
    /// The new UUID and Keychain scope are distinct; no Keychain entries are copied.
    static func duplicate(_ container: LCContainer, of model: LCAppModel) async throws -> LCContainer {
        try beginProfileMaintenance()
        defer { profileMaintenanceActive = false }
        guard freeKeychainGroup(model) != nil else {
            throw ZagDataArchive.Failure.refused("No more profiles can be added to this app.")
        }
        let archive = try await backupFiles(container, of: model)
        defer { try? FileManager.default.removeItem(at: archive) }
        let copied = try await restoreFiles(archive, to: model)
        rename(copied, of: model, to: container.name + " (copy)")
        return copied
    }

    private static func restoreFiles(_ backup: URL, to model: LCAppModel) async throws -> LCContainer {
		let scoped = backup.startAccessingSecurityScopedResource()
		defer { if scoped { backup.stopAccessingSecurityScopedResource() } }
		let folderName = UUID().uuidString
		let destination = LCPath.dataPath.appendingPathComponent(folderName)
		let staging = LCPath.docPath.appendingPathComponent(ZagGuestInstaller.stagingName).appendingPathComponent("restore-" + folderName)
		let expected = model.appInfo.bundleIdentifier() ?? ""
		let manifest = try await Task.detached { try ZagDataArchive.restore(backup, into: destination, staging: staging) }.value
		guard manifest.bundleIdentifier == expected else {
			try? FileManager.default.removeItem(at: destination)
			throw ZagDataArchive.Failure.refused("This backup belongs to another app (\(manifest.bundleIdentifier)).")
		}
		guard let group = freeKeychainGroup(model) else {
			try? FileManager.default.removeItem(at: destination)
			throw ZagDataArchive.Failure.refused("No more profiles can be added to this app.")
		}
		let container = LCContainer(folderName: folderName, name: manifest.profileName + " (restored)", isShared: false)
		model.uiContainers.append(container)
		model.appInfo.containers = model.uiContainers
		container.makeLCContainerInfoPlist(appIdentifier: expected, keychainGroupId: group)
		DataManager.shared.model.appDataFolderNames.append(folderName)
		model.objectWillChange.send()
		return container
	}

	// MARK: Recovery and cleanup

	struct Orphan: Identifiable { let id: String; let size: Int64 }

	/// Removes what an interrupted operation can leave behind: the staging
	/// folder, packages and backups in the Inbox, and old exports. Installed
	/// guests are never touched: an install only replaces them in one swap.
	static func recover() {
        guard !profileMaintenanceActive else { return }
		let fm = FileManager.default
		try? fm.removeItem(at: LCPath.docPath.appendingPathComponent(ZagGuestInstaller.stagingName))
		let inbox = LCPath.docPath.appendingPathComponent("Inbox")
		for item in (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
		where [ZagGuestInstaller.fileExtension, "zagtransfer"].contains(item.pathExtension.lowercased()) {
			try? fm.removeItem(at: item)
		}
		try? fm.removeItem(at: exportFolder)
		// Interrupted publishes and launch copies of removed guests. Skipped
		// while a guest runs, so a running guest's copy is never touched.
		if ZagGuestLaunchCopy.runningGuests().isEmpty { ZagGuestLaunchCopy.recoverLaunchCopies() }
		for name in (try? fm.contentsOfDirectory(atPath: ZagGuestLaunchCopy.recordsFolder.path)) ?? [] where name.hasPrefix(".pending-") {
			try? fm.removeItem(at: ZagGuestLaunchCopy.recordsFolder.appendingPathComponent(name))
		}
		purgeSigningMaterial()
	}

	/// Remove LiveContainer signer settings from the runtime-shared App Group.
	/// Guest code can write that group, so whatever is there is discarded,
	/// never adopted into the Store's own storage. The Store signs only with
	/// its own credentials; integrated mode never uses these keys.
	@discardableResult
	static func purgeSigningMaterial() -> Bool {
		// The entitled (team-mapped) group LiveProcess also resolves. A suite
		// name without an entitled container is a private plist: never treat
		// clearing that as clearing the shared group.
		guard let group = LCSharedUtils.appGroupID(), !group.isEmpty, group != "Unknown",
		      FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil,
		      let shared = UserDefaults(suiteName: group) else { return false }
		// Provider-assigned groups may be used by other applications. Never
        // delete their signer values. The runtime remains locked if any exist.
        if group != "group.app.zagstore.runtime" && !group.hasPrefix("group.app.zagstore.runtime.") {
            return ZagSharedStorageGuard.signingKeys.allSatisfy { shared.object(forKey: $0) == nil }
        }
        return ZagSharedStorageGuard.discardSigningMaterial(in: shared)
	}

	/// Data folders that no installed guest uses and no removed guest kept.
	static func orphans() -> [Orphan] {
		var used = installer.retainedFolders()
		for model in DataManager.shared.model.apps + DataManager.shared.model.hiddenApps {
			for container in model.uiContainers { used.insert(container.folderName) }
		}
		let names = (try? FileManager.default.contentsOfDirectory(atPath: LCPath.dataPath.path)) ?? []
		return names.filter { UUID(uuidString: $0) != nil && !used.contains($0) }
			.map { Orphan(id: $0, size: size(of: LCPath.dataPath.appendingPathComponent($0))) }
	}

	static func deleteOrphan(_ orphan: Orphan) throws {
        try requireIdleProfileManagement()
		guard orphans().contains(where: { $0.id == orphan.id }) else { return }
		try removeDataFolder(orphan.id)
	}

	nonisolated static func size(of url: URL) -> Int64 {
		let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isSymbolicLinkKey]
		guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
		var total: Int64 = 0
		for case let item as URL in walker {
			guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
			total += Int64(values.totalFileAllocatedSize ?? 0)
		}
		return total
	}
}

/// This host's own identity: non-sensitive, read from its own embedded
/// profile (which every installed app carries in its bundle).
enum ZagHostIdentity {
	static let bundleIdentifier = Bundle.main.bundleIdentifier ?? ""

	private static let profile: [String: Any] = {
		guard let data = try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")),
			  let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
			  let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
		else { return [:] }
		return plist
	}()

	static var trustedKeys: [SecKey] {
		(profile["DeveloperCertificates"] as? [Data] ?? []).compactMap { bytes in
			guard let cert = SecCertificateCreateWithData(nil, bytes as CFData) else { return nil }
			return SecCertificateCopyKey(cert)
		}
	}

	static var developerCertificates: [Data] { profile["DeveloperCertificates"] as? [Data] ?? [] }

	static var teamIdentifier: String? { (profile["TeamIdentifier"] as? [String])?.first }
	static var expirationDate: Date? { profile["ExpirationDate"] as? Date }

	/// SHA-1 fingerprints of the certificates the host's profile allows:
	/// code signed by any of them can run in the host.
	static var certificateFingerprints: [String] {
		(profile["DeveloperCertificates"] as? [Data] ?? []).map { ZagDataArchive.hex(Insecure.SHA1.hash(data: $0)) }
	}
}

#if ZAG_RUNTIME_LAB_LEGACY_IMPORT
/// Isolated Runtime Lab only. Lets this install import a package that dev Zag
/// Store prepared for the retired standalone host, sealed by the same
/// certificate that signed this install (the Lab cannot obtain its own: Apple
/// allows one current development certificate per free team). Never compiled
/// into production builds; inert unless the exact Lab identity matches.
public enum ZagRuntimeLabLegacyImport {
	static let labHostIdentifier = "com.cwd43.gu29.FTB8PRW638"
	static let labTeam = "FTB8PRW638"
	static let legacyHostIdentifier = "app.zagstore.containers.dev"
	private static let lock = NSLock()
	private static var signerKey: SecKey?

	/// `hostSignerCertificate`: DER certificate that signed this app's own
	/// executable, read by the Store. It must also be in the embedded profile.
	@discardableResult
	public static func enable(hostSignerCertificate der: Data) -> Bool {
		guard Bundle.main.bundleIdentifier == labHostIdentifier,
			  ZagHostIdentity.teamIdentifier == labTeam,
			  ZagHostIdentity.developerCertificates.contains(der),
			  let certificate = SecCertificateCreateWithData(nil, der as CFData),
			  let key = SecCertificateCopyKey(certificate) else { return false }
		lock.lock(); defer { lock.unlock() }
		signerKey = key
		return true
	}

	public static var isEnabled: Bool { lock.lock(); defer { lock.unlock() }; return signerKey != nil }

	static var target: ZagGuestInstaller.LegacyTarget? {
		lock.lock(); defer { lock.unlock() }
		return signerKey.map { .init(hostIdentifier: legacyHostIdentifier, signerKey: $0) }
	}
}
#endif

/// Store entry point for clearing legacy signer values from the runtime-shared
/// Zag Store installs its translator for the runtime's user-facing wording.
public enum ZagRuntimeTextBridge {
	private final class Box: @unchecked Sendable {
		let lock = NSLock()
		var translate: (@Sendable (String) -> String)?
	}
	private static let box = Box()

	public static func install(_ translate: @escaping @Sendable (String) -> String) {
		box.lock.lock(); box.translate = translate; box.lock.unlock()
		LCSharedUtils.zagSetRuntimeStringTranslator { english in translate(english ?? "") }
	}

	/// Containers screen wording through Zag Store's translations: plain text,
	/// or a numbered `{0}` template filled with `arguments`. Arguments are
	/// inserted as data, never read as a template. English without Zag Store.
	static func text(_ english: String, _ arguments: String...) -> String {
		box.lock.lock(); let translate = box.translate; box.lock.unlock()
		let translated = translate?(english) ?? english
		let chosen = markers(translated) == markers(english) && !translated.isEmpty ? translated : english
		guard markers(english) == arguments.indices.map(String.init).sorted() else { return english }
		var output = "", rest = Substring(chosen)
		while let open = rest.firstIndex(of: "{") {
			output += rest[..<open]
			let after = rest[rest.index(after: open)...]
			if let close = after.firstIndex(of: "}"), let n = Int(after[..<close]), arguments.indices.contains(n) {
				output += arguments[n]
				rest = after[after.index(after: close)...]
			} else {
				output.append("{")
				rest = after
			}
		}
		return output + rest
	}

	static func markers(_ value: String) -> [String] {
		var found: [String] = [], rest = Substring(value)
		while let open = rest.firstIndex(of: "{") {
			let after = rest[rest.index(after: open)...]
			if let close = after.firstIndex(of: "}"), !after[..<close].isEmpty, after[..<close].allSatisfy(\.isASCII), after[..<close].allSatisfy(\.isNumber) {
				found.append(String(after[..<close])); rest = after[after.index(after: close)...]
			} else { rest = after }
		}
		return found.sorted()
	}
}

// MARK: Switching guests

/// One guest runs at a time. Opening another app first closes the running one,
/// with the user's confirmation, verifies that its process has ended, and only
/// then opens the requested app. Each app's data stays in its own profile.
@MainActor
enum ZagGuestSwitch {
	struct Request: Identifiable {
		let id = UUID()
		let title: String
		let detail: String
		let proceed: () -> Void
	}

	struct Running {
		let bundle: String
		let dataFolder: String?
		let controller: AnyObject?
	}

	enum Plan {
		case open
		case alreadyOpen(String, dataFolder: String)
		case closeFirst([String])
	}

	/// Set from the first tap until the requested app has been handed to the
	/// launcher (or the switch failed). Further taps are ignored meanwhile.
	private(set) static var inProgress = false
	static let closeTimeout: TimeInterval = 10
    private static var launchClaim: UUID?
    private static var claimedBundle: String?
    static var concurrentMode: Bool {
        UserDefaults.standard.bool(forKey: "ZagStore.experimentalConcurrentGuests")
    }

    static func canAdmitAnother(bundle: String, profile: String?, guests: [Running]) -> Bool {
        if guests.isEmpty { return true }
        // Build 84: no further concurrent session right after critical memory pressure.
        if ZagRuntimeMemoryPressure.refusesAdditionalSessionNow { return false }
        guard concurrentMode, guests.count == 1, let profile,
              !bundle.isEmpty, UUID(uuidString: profile) != nil,
              guests[0].bundle != bundle, guests[0].dataFolder != profile,
              #available(iOS 16.0, *),
              let vc = guests[0].controller as? AppSceneViewController else { return false }
        return vc.zagReadyForConcurrentLaunch
    }

    static func claimLaunch(bundle: String, profile: String?) throws -> UUID {
        guard launchClaim == nil, !ZagHostLibrary.profileMaintenanceActive,
              canAdmitAnother(bundle: bundle, profile: profile, guests: running()) else {
            throw ZagGuestLaunchCopy.Refusal(reason: "Another guest is starting or this session cannot be opened. Return to Containers and try again.")
        }
        let claim = UUID()
        launchClaim = claim
        claimedBundle = bundle
        return claim
    }
    static func releaseLaunch(_ claim: UUID) {
        if launchClaim == claim { launchClaim = nil; claimedBundle = nil }
    }
    static var launchClaimed: Bool { launchClaim != nil }

    static func requireAdmission(bundle: String) throws {
        let sessions = running()
        guard launchClaim != nil, claimedBundle == bundle else {
            throw ZagGuestLaunchCopy.Refusal(reason: "No matching launch reservation.")
        }
        if sessions.isEmpty { return }
        // A claim was made for the exact profile before preparation; the
        // same app bundle must never be published underneath a live guest.
        guard launchClaim != nil, concurrentMode, sessions.count == 1,
              sessions[0].bundle != bundle, !bundle.isEmpty,
              #available(iOS 16.0, *),
              let vc = sessions[0].controller as? AppSceneViewController,
              vc.zagReadyForConcurrentLaunch else {
            try ZagGuestLaunchCopy.requireNoRunningGuest("start another app")
            return
        }
    }

	/// Starting or running guests: scene controllers not yet cleaned up, and
	/// any registered LiveProcess still alive (fail closed: a process that can't
	/// be checked counts as running).
	static func running() -> [Running] {
		var result: [Running] = []
		var controlled = Set<Int32>()
		if #available(iOS 16.0, *) {
			for vc in AppSceneViewController.zagActiveControllers() {
				result.append(Running(bundle: vc.bundleId ?? "", dataFolder: vc.dataUUID, controller: vc))
				if vc.pid > 0 { controlled.insert(vc.pid) }
			}
		}
		for (pid, bundle) in LCSharedUtils.zagRunningGuests() ?? [:] where !controlled.contains(Int32(pid) ?? 0) {
			result.append(Running(bundle: bundle, dataFolder: nil, controller: nil))
		}
		return result
	}

	static func displayName(_ running: Running) -> String {
		guard let model = ZagHostLibrary.guests.first(where: { $0.appInfo.relativeBundlePath == running.bundle }) else { return running.bundle }
		let app = model.appInfo.displayName() ?? running.bundle
		guard model.uiContainers.count > 1, let folder = running.dataFolder,
			  let profile = model.uiContainers.first(where: { $0.folderName == folder }) else { return app }
		return ZagRuntimeTextBridge.text("{0} ({1})", app, profile.name)
	}

	static func plan(opening model: LCAppModel, dataFolder: String?) -> Plan {
		let running = running()
		guard !running.isEmpty else { return .open }
		let folder = dataFolder ?? model.uiSelectedContainer?.folderName ?? model.uiDefaultDataFolder
		if let folder, let only = running.first(where: {
            $0.controller != nil && $0.bundle == model.appInfo.relativeBundlePath && $0.dataFolder == folder
        }) {
			return .alreadyOpen(displayName(only), dataFolder: folder)
		}
        if canAdmitAnother(bundle: model.appInfo.relativeBundlePath ?? "", profile: folder, guests: running) {
            return .open
        }
		var names: [String] = []
		for name in running.map(displayName) where !names.contains(name) { names.append(name) }
		return .closeFirst(names)
	}

	/// Close every starting or running guest, then wait until each window is
	/// cleaned up and each process is gone. Throws, opening nothing, on timeout.
	/// `opening` nil: Close All, nothing opens afterwards.
	static func closeRunningGuests(opening: String?, timeout: TimeInterval = closeTimeout) async throws {
		let names = running().map(displayName).joined(separator: ", ")
		LCLaunchDiagnostics.record("guest-switch-close", detail: "closing \(names)" + (opening.map { " to open \($0)" } ?? ""))
		if #available(iOS 16.0, *) {
			for guest in running() { (guest.controller as? AppSceneViewController)?.zagClose() }
		}
		let deadline = Date().addingTimeInterval(timeout)
		while !running().isEmpty {
			guard Date() < deadline else {
				LCLaunchDiagnostics.record("guest-switch-timeout", detail: "\(names) still running after \(Int(timeout)) s")
				guard let opening else {
					throw ZagGuestLaunchCopy.Refusal(reason: ZagRuntimeTextBridge.text(
						"{0} didn't close within {1} seconds. Try again in a moment.", names, String(Int(timeout))))
				}
				throw ZagGuestLaunchCopy.Refusal(reason: ZagRuntimeTextBridge.text(
					"{0} didn't close within {1} seconds, so {2} was not opened. Try again in a moment.", names, String(Int(timeout)), opening))
			}
			try? await Task.sleep(nanoseconds: 200_000_000)
		}
		LCLaunchDiagnostics.record("guest-switch-closed", detail: names)
	}

	/// Entry point for every Open action and launch shortcut.
	/// - ask: show the confirmation (Cancel / Close and Open)
	/// - status: progress text, nil when done
	/// - failure: a message to show
	/// - launch: opens the requested app (model.runApp)
	static func open(_ model: LCAppModel, dataFolder: String?,
					 ask: (Request) -> Void, status: @escaping (String?) -> Void,
					 failure: @escaping (String) -> Void, launch: @escaping () async throws -> Void) {
		guard !inProgress else { return }
        guard !launchClaimed else { return }
        guard !ZagHostLibrary.profileMaintenanceActive else {
            failure("Wait for the profile operation to finish.")
            return
        }
		let name = model.appInfo.displayName() ?? "App"
		func run(closing: Bool) {
			guard !inProgress, !launchClaimed, !ZagHostLibrary.profileMaintenanceActive else { return }
			inProgress = true
			Task { @MainActor in
				defer { inProgress = false; status(nil) }
				do {
					if closing {
						let names = running().map(displayName).joined(separator: ", ")
						status(ZagRuntimeTextBridge.text("Closing {0}…", names.isEmpty ? name : names))
						try await closeRunningGuests(opening: name)
						status(nil)
					}
					let started = Date()
					try await launch()
					ZagLaunchTiming.record(Date().timeIntervalSince(started), bundle: model.appInfo.relativeBundlePath ?? "")
					if let folder = dataFolder ?? model.uiSelectedContainer?.folderName ?? model.uiDefaultDataFolder {
						ZagGuestPreferences.recordOpened(profile: folder)
						ZagMemoryStartLog.recordLaunch(profile: folder)
					}
				} catch {
					failure(error.localizedDescription)
				}
			}
		}
		switch plan(opening: model, dataFolder: dataFolder) {
		case .open:
			run(closing: false)
		case .alreadyOpen(let running, let folder):
			var front = false
			if #available(iOS 16.0, *) { front = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: folder) }
			if !front {
				failure(ZagRuntimeTextBridge.text("{0} is already open.", running))
			}
		case .closeFirst(let names):
			let closing = names.joined(separator: ", ")
			ask(Request(title: ZagRuntimeTextBridge.text("Close {0} and open {1}?", closing, name),
						detail: concurrentMode && ZagRuntimeMemoryPressure.refusesAdditionalSessionNow
                            ? ZagRuntimeTextBridge.text("iOS reported low memory, so another app can’t open alongside the running one right now. Closing keeps profile data.")
                            : concurrentMode
                            ? ZagRuntimeTextBridge.text("The session limit has been reached or the selected app cannot run alongside these sessions. Closing keeps profile data.")
                            : ZagRuntimeTextBridge.text("Only one app runs at a time. {0} closes first. The data in every profile is kept.", closing),
						proceed: { run(closing: true) }))
		}
	}
}

private enum ZagRuntimeInstalledEntitlements {
    enum InspectionError: Error {
        case unsupportedFormat
        case malformedSignature
        case missingEntitlements
    }

    static func entitlements(at executable: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: executable, options: .mappedIfSafe)
        func number(_ offset: Int, bigEndian: Bool = false) throws -> UInt32 {
            guard offset >= 0, offset <= data.count - 4 else {
                throw InspectionError.malformedSignature
            }
            let bytes = [UInt8](data[offset..<(offset + 4)])
            if bigEndian {
                return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            }
            return bytes.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }

        // MH_MAGIC_64 in little-endian on iOS; fat binaries are deliberately
        // unsupported until slice selection is implemented and tested.
        guard try number(0) == 0xfeedfacf else {
            throw InspectionError.unsupportedFormat
        }
        let commandCount = Int(try number(16))
        let commandBytes = Int(try number(20))
        guard commandCount <= 4096, commandBytes <= data.count - 32 else {
            throw InspectionError.malformedSignature
        }
        let commandsEnd = 32 + commandBytes
        var cursor = 32
        var signatureOffset: Int?
        var signatureLength: Int?
        for _ in 0..<commandCount {
            guard cursor <= commandsEnd - 8 else {
                throw InspectionError.malformedSignature
            }
            let command = try number(cursor)
            let length = Int(try number(cursor + 4))
            guard length >= 8, length <= commandsEnd - cursor else {
                throw InspectionError.malformedSignature
            }
            if command == 0x1d { // LC_CODE_SIGNATURE
                guard length >= 16, signatureOffset == nil else {
                    throw InspectionError.malformedSignature
                }
                signatureOffset = Int(try number(cursor + 8))
                signatureLength = Int(try number(cursor + 12))
            }
            cursor += length
        }
        guard let offset = signatureOffset, let length = signatureLength,
              offset >= 0, length >= 12, offset <= data.count - length else {
            throw InspectionError.malformedSignature
        }

        // Embedded signature SuperBlob, CSMAGIC_EMBEDDED_SIGNATURE.
        guard try number(offset, bigEndian: true) == 0xfade0cc0,
              Int(try number(offset + 4, bigEndian: true)) <= length else {
            throw InspectionError.malformedSignature
        }
        let totalLength = Int(try number(offset + 4, bigEndian: true))
        let count = Int(try number(offset + 8, bigEndian: true))
        guard count <= 1024, count <= (totalLength - 12) / 8 else {
            throw InspectionError.malformedSignature
        }
        var result: [String: Any]?
        for index in 0..<count {
            let entry = offset + 12 + index * 8
            let type = try number(entry, bigEndian: true)
            let relativeOffset = Int(try number(entry + 4, bigEndian: true))
            guard relativeOffset >= 12, relativeOffset <= totalLength - 8 else {
                throw InspectionError.malformedSignature
            }
            let blob = offset + relativeOffset
            let blobLength = Int(try number(blob + 4, bigEndian: true))
            guard blobLength >= 8, blobLength <= totalLength - relativeOffset else {
                throw InspectionError.malformedSignature
            }
            if type == 5 { // CSSLOT_ENTITLEMENTS (XML)
                guard result == nil, try number(blob, bigEndian: true) == 0xfade7171 else {
                    throw InspectionError.malformedSignature
                }
                let payload = data.subdata(in: (blob + 8)..<(blob + blobLength))
                guard let plist = try PropertyListSerialization.propertyList(
                    from: payload, options: [], format: nil
                ) as? [String: Any] else {
                    throw InspectionError.malformedSignature
                }
                result = plist
            }
        }
        guard let result else { throw InspectionError.missingEntitlements }
        return result
    }

}

/// Build 84: the same Mach-O entitlement reader for Memory Management.
enum ZagRuntimeInstalledEntitlementsReader {
    static func entitlements(at executable: URL) throws -> [String: Any] {
        try ZagRuntimeInstalledEntitlements.entitlements(at: executable)
    }
}
 
private enum ZagInstalledContainerCapability {
    static let extensionSupportsDevelopment: Bool = {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let runtime = Bundle(url: plugins.appendingPathComponent("LiveProcess.appex")),
              runtime.bundleIdentifier == Bundle.main.bundleIdentifier.map({ $0 + ".LiveProcess" }),
              let executable = runtime.executableURL,
              let entitlements = try? ZagRuntimeInstalledEntitlements.entitlements(at: executable),
              let flag = entitlements["get-task-allow"] as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue else { return false }
        return true
    }()
}

/// App Group that LiveProcess actually uses.
@MainActor
public enum ZagRuntimeSharedStorage {
    /// This Zag Store carries the Containers runtime extension (the Containers
    /// configurations do; Standard and Zag VPN don't).
    public nonisolated static func includesRuntime() -> Bool {
        guard let plugins = Bundle.main.builtInPlugInsURL else { return false }
        return Bundle(url: plugins.appendingPathComponent("LiveProcess.appex")) != nil
    }
    /// Why guests can't run when Containers isn't turned off by the user.
    public nonisolated static func unavailableReasonKey(page: Bool = true) -> String {
        if !includesRuntime() { return "This installation doesn't include Containers. Ordinary app signing remains available." }
        return page ? "Containers are unavailable with this signing configuration. Ordinary app signing remains available."
            : "Zag Containers is unavailable with this signing configuration. Ordinary app signing remains available."
    }
    /// The runtime App Group this installation is entitled to and actually
    /// has, or nil when Containers can't use one (read-only; never a guess).
    public nonisolated static func entitledRuntimeGroup() -> String? {
        guard LCSharedUtils.isIntegratedZagStore() else { return nil }
        let group = LCSharedUtils.appGroupID()
        return group == "Unknown" ? nil : group
    }
    public nonisolated static func supportsDevelopmentContainers() -> Bool {
        LCSharedUtils.isIntegratedZagStore() && LCSharedUtils.zagDevelopmentSigningEnabled()
            && LCSharedUtils.zagRuntimeGuestBundleRoot() != nil
            && ZagInstalledContainerCapability.extensionSupportsDevelopment
    }
    public nonisolated static func containersHostAllowed() -> Bool {
        !LCSharedUtils.isIntegratedZagStore() ||
            (LCSharedUtils.zagContainersHostAllowed() && supportsDevelopmentContainers())
    }

	@discardableResult
	public static func purgeSigningMaterial() -> Bool { ZagHostLibrary.purgeSigningMaterial() }
    public nonisolated static func storeCredentialScope() -> String? { LCSharedUtils.zagStoreCredentialScope() }
    public nonisolated static func mainProfileCredentialBoundaryReady() -> Bool { LCSharedUtils.zagMainProfileCredentialBoundaryReady() }
    public nonisolated static func mainProfileCredentialBoundaryDiagnostic() -> String { LCSharedUtils.zagMainProfileCredentialBoundaryDiagnostic() }
    public static func mainProfileMigrationPreview() -> [String: Any] { LCSharedUtils.zagMainProfileMigrationPreview() }
    public static func authorizeMainProfileMigration(_ preview: [String: Any]) -> String { LCSharedUtils.zagAuthorizeMainProfileMigration(preview) }

}

// MARK: Sealed launch copies (runtime App Group)

/// Guest bundles have two copies:
/// - the **authoritative copy** in this app's private `Documents/Applications`
///   (installed, updated, removed and backed up as before, never reachable by
///   guest code) with a private install record of every file's SHA-256;
/// - the **launch copy** in `<runtime App Group>/LiveContainer/Applications`,
///   the only place LiveProcess loads a guest from.
///
/// Before every launch the authoritative copy is checked against its record and
/// the launch copy against the authoritative copy (republished from it if it
/// differs). The resulting seal goes into the launch request, and LiveProcess
/// re-checks the launch copy against it immediately before loading anything.
/// Only one guest runs at a time, so no other guest can change the launch copy
/// while it is checked or running. Executable code is additionally protected
/// by code-signature enforcement at load time. Guest data never moves: it stays
/// private and is reached through a scoped bookmark.
enum ZagGuestLaunchCopy {
	struct Refusal: LocalizedError {
		let reason: String
		var errorDescription: String? { reason }
	}

	/// Store-owned settings file inside each bundle (not part of the package).
	static let settingsFile = "LCAppInfo.plist"
	static let recordsName = ".ZagGuestRecords"
	/// LCAppInfo.plist key set by the installer when it writes a record.
	static let recordMarker = "ZagInstallRecord"
	static let publishName = ".ZagPublish"

	static var recordsFolder: URL { LCPath.docPath.appendingPathComponent(recordsName, isDirectory: true) }
	static func recordURL(_ bundleName: String) -> URL { recordsFolder.appendingPathComponent(bundleName + ".plist") }

	static func isSafeBundleName(_ name: String) -> Bool {
		ZagGuestInstaller.isSafeRelativePath(name) && !name.contains("/") && !name.hasPrefix(".") && name.hasSuffix(".app")
	}

	/// Root for launch copies, or nil if the entitled runtime group is unavailable.
	static var launchRoot: URL? { LCSharedUtils.zagRuntimeGuestBundleRoot() }

	// MARK: Install records

	/// Written by the installer for every package it installs.
	static func recordData(files: [String: String], origin: String) throws -> Data {
		let record: [String: Any] = ["format": 1, "origin": origin, "files": files.mapValues { $0.lowercased() }]
		return try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
	}

	static func readRecord(_ bundleName: String, in folder: URL? = nil) -> (files: [String: String], origin: String)? {
		let url = (folder ?? recordsFolder).appendingPathComponent(bundleName + ".plist")
		guard let data = try? Data(contentsOf: url), data.count <= 64 << 20,
			  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
			  plist["format"] as? Int == 1, let files = plist["files"] as? [String: String], !files.isEmpty,
			  let origin = plist["origin"] as? String else { return nil }
		return (files, origin)
	}

	// MARK: Verification and publishing

	struct Prepared { let digest: String; let action: String; let fileCount: Int }

	/// Verifies the authoritative copy and makes the launch copy identical to
	/// it. Throws a `Refusal` (nothing is launched) on any mismatch that cannot
	/// be repaired from a verified source.
	static func prepare(bundleName: String, privateRoot: URL = LCPath.bundlePath, launchRoot explicitRoot: URL? = nil,
									recordsFolder explicitRecords: URL? = nil) throws -> Prepared {
		guard isSafeBundleName(bundleName) else { throw Refusal(reason: "The guest name is not valid.") }
		guard let root = explicitRoot ?? launchRoot else {
			throw Refusal(reason: "The runtime App Group is unavailable, so guests cannot be launched.")
		}
		let records = explicitRecords ?? recordsFolder
		let source = privateRoot.appendingPathComponent(bundleName)
		// Build 85: the launch copy is inventoried at the same time as the
		// authoritative copy (it is checked against it afterwards exactly as
		// before; only the waiting overlaps).
		let launchTarget = root.appendingPathComponent(bundleName)
		let early = EarlyInventory()
		var targetInfo = stat()
		if lstat(launchTarget.path, &targetInfo) == 0 {
			early.group.enter()
			DispatchQueue.global(qos: .userInitiated).async {
				var reason: NSString?
				let result = LCSharedUtils.zagGuestBundleInventory(atPath: launchTarget.path, reason: &reason)
				early.store(result, reason)
				early.group.leave()
			}
		}
		defer { early.group.wait() }
		var why: NSString?
		guard let inventory = LCSharedUtils.zagGuestBundleInventory(atPath: source.path, reason: &why),
			  let files = inventory["files"] as? [String: String], let digest = inventory["digest"] as? String else {
			throw Refusal(reason: "The installed guest could not be verified (\(why ?? "unknown reason")). Reinstall it from its package.")
		}
		var action: String
		if let record = readRecord(bundleName, in: records) {
			let staleIcons = try removeUnrecordedIconCaches(in: source, recorded: record.files)
			if !staleIcons.isEmpty {
				// The bundle is re-inventoried after the removal and must match its record exactly.
				var again: NSString?
				guard let refreshed = LCSharedUtils.zagGuestBundleInventory(atPath: source.path, reason: &again),
					  let refreshedFiles = refreshed["files"] as? [String: String] else {
					throw Refusal(reason: "The installed guest could not be verified (\(again ?? "unknown reason")). Reinstall it from its package.")
				}
				return try prepareVerified(bundleName: bundleName, source: source, root: root, inventory: refreshed, files: refreshedFiles,
										   record: record.files, action: "stale icon cache removed (\(staleIcons.joined(separator: ", ")))")
			}
			if let mismatch = LCSharedUtils.zagGuestBundleRecordMismatch(forFiles: files, recorded: record.files) {
				throw Refusal(reason: "The installed guest no longer matches what was installed (\(mismatch)). It was not launched; reinstall it from its package.")
			}
			action = "verified"
			early.group.wait()
			return try publish(bundleName: bundleName, source: source, root: root, inventory: inventory, digest: digest, files: files, action: action,
							   early: early.value)
		} else {
			let settings = (try? Data(contentsOf: source.appendingPathComponent(settingsFile)))
				.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
			if settings[recordMarker] as? Bool == true {
				throw Refusal(reason: "The installed guest's install record is missing. It was not launched; reinstall it from its package.")
			}
			// Installed before Build 62, so no record exists yet: record the
			// current authoritative copy once ("baseline"). Its executable code is
			// still checked by the system when it loads.
			var baseline = files
			baseline.removeValue(forKey: settingsFile)
			guard !baseline.isEmpty else { throw Refusal(reason: "The installed guest is empty. Reinstall it from its package.") }
			try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
			try recordData(files: baseline, origin: "baseline").write(to: records.appendingPathComponent(bundleName + ".plist"), options: .atomic)
			action = "baseline-recorded"
		}
		early.group.wait()
		return try publish(bundleName: bundleName, source: source, root: root, inventory: inventory, digest: digest, files: files, action: action,
						   early: early.value)
	}

	/// Upstream LiveContainer's generated icon cache file names. Builds before 65
	/// wrote them into the installed bundle after its record was made.
	static let iconCacheNames = ["LCAppIconLight.png", "LCAppIconDark.png"]

	/// Removes those two exact root-level files from the Store-private bundle
	/// when its install record does not contain them, and only when each is a
	/// single-link regular PNG file. Anything else is left in place, so the
	/// exact record comparison still refuses it. Nothing is accepted unrecorded:
	/// the bundle must match its record exactly after the removal.
	static func removeUnrecordedIconCaches(in bundle: URL, recorded: [String: String]) throws -> [String] {
		var removed: [String] = []
		for name in iconCacheNames where recorded[name] == nil {
			let path = bundle.appendingPathComponent(name).path
			var info = stat()
			guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
				  info.st_size >= 8, info.st_size <= 8_388_608 else { continue }
			let fd = open(path, O_RDONLY | O_NOFOLLOW)
			guard fd >= 0 else { continue }
			var signature = [UInt8](repeating: 0, count: 8)
			let count = read(fd, &signature, 8)
			close(fd)
			guard count == 8, signature == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] else { continue }
			guard unlink(path) == 0 else {
				throw Refusal(reason: "A stale icon cache could not be removed from the installed guest (\(String(cString: strerror(errno)))).")
			}
			removed.append(name)
		}
		return removed
	}

	private static func prepareVerified(bundleName: String, source: URL, root: URL, inventory: [AnyHashable: Any],
										files: [String: String], record: [String: String], action: String) throws -> Prepared {
		if let mismatch = LCSharedUtils.zagGuestBundleRecordMismatch(forFiles: files, recorded: record) {
			throw Refusal(reason: "The installed guest no longer matches what was installed (\(mismatch)). It was not launched; reinstall it from its package.")
		}
		guard let digest = inventory["digest"] as? String else { throw Refusal(reason: "The installed guest could not be verified.") }
		return try publish(bundleName: bundleName, source: source, root: root, inventory: inventory, digest: digest, files: files, action: action + ", verified")
	}

	/// The launch copy's inventory, taken while the authoritative copy was checked.
	final class EarlyInventory: @unchecked Sendable {
		let group = DispatchGroup()
		private let lock = NSLock()
		private var result: (inventory: [AnyHashable: Any]?, reason: NSString?)?
		func store(_ inventory: [AnyHashable: Any]?, _ reason: NSString?) { lock.lock(); result = (inventory, reason); lock.unlock() }
		var value: (inventory: [AnyHashable: Any]?, reason: NSString?)? { lock.lock(); defer { lock.unlock() }; return result }
	}

	private static func publish(bundleName: String, source: URL, root: URL, inventory: [AnyHashable: Any], digest: String,
								files: [String: String], action initialAction: String,
								early: (inventory: [AnyHashable: Any]?, reason: NSString?)? = nil) throws -> Prepared {
		var action = initialAction
		let fm = FileManager.default
		try fm.createDirectory(at: root, withIntermediateDirectories: true)
		let target = root.appendingPathComponent(bundleName)
		var current: [AnyHashable: Any]? = nil
		var targetReason: NSString?
		var targetExists = false
		var info = stat()
		if lstat(target.path, &info) == 0 {
			targetExists = true
			if let early {
				current = early.inventory
				targetReason = early.reason
			} else {
				current = LCSharedUtils.zagGuestBundleInventory(atPath: target.path, reason: &targetReason)
			}
		}
		if let current, current["digest"] as? String == digest {
			return Prepared(digest: digest, action: action + ", launch copy verified", fileCount: files.count)
		}

		if let current, let currentFiles = current["files"] as? [String: String],
		   current["directories"] as? [String] == inventory["directories"] as? [String],
		   currentFiles.filter({ $0.key != settingsFile }) == files.filter({ $0.key != settingsFile }),
		   files[settingsFile] != nil {
			// Only the Store-owned settings file differs: replace it atomically.
			let temporary = target.appendingPathComponent(".\(settingsFile).\(UUID().uuidString)")
			try fm.copyItem(at: source.appendingPathComponent(settingsFile), to: temporary)
			guard rename(temporary.path, target.appendingPathComponent(settingsFile).path) == 0 else {
				try? fm.removeItem(at: temporary)
				throw Refusal(reason: "The launch copy's settings could not be updated (\(String(cString: strerror(errno)))).")
			}
			action += ", settings updated"
		} else {
			// Publish a fresh copy and swap it in: the path holds either the old
			// or the new copy, never a partial one.
			let staging = root.deletingLastPathComponent().appendingPathComponent(publishName).appendingPathComponent(UUID().uuidString)
			try fm.createDirectory(at: staging, withIntermediateDirectories: true)
			defer { try? fm.removeItem(at: staging) }
			let fresh = staging.appendingPathComponent(bundleName)
			try fm.copyItem(at: source, to: fresh)
			var freshReason: NSString?
			guard LCSharedUtils.zagGuestBundleInventory(atPath: fresh.path, reason: &freshReason)?["digest"] as? String == digest else {
				throw Refusal(reason: "The launch copy could not be published intact (\(freshReason ?? "contents differ")).")
			}
			if targetExists {
				guard renamex_np(fresh.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
					throw Refusal(reason: "The launch copy could not be replaced (\(String(cString: strerror(errno)))).")
				}
				action += current == nil ? ", unreadable launch copy replaced (\(targetReason ?? "unknown"))" : ", modified launch copy restored"
			} else {
				guard rename(fresh.path, target.path) == 0 else {
					throw Refusal(reason: "The launch copy could not be published (\(String(cString: strerror(errno)))).")
				}
				action += ", launch copy published"
			}
		}
		var finalReason: NSString?
		guard LCSharedUtils.zagGuestBundleInventory(atPath: target.path, reason: &finalReason)?["digest"] as? String == digest else {
			throw Refusal(reason: "The launch copy changed while it was being prepared (\(finalReason ?? "contents differ")). Nothing was launched.")
		}
		return Prepared(digest: digest, action: action, fileCount: files.count)
	}

	// MARK: Exclusive execution

	/// Display names of guests whose LiveProcess is still alive.
	@MainActor static func runningGuests() -> [String] {
		// Includes guests still starting, which have no process id yet.
		Array(Set(ZagGuestSwitch.running().map(\.bundle))).sorted()
	}

	@MainActor static func requireNoRunningGuest(_ action: String) throws {
		let running = runningGuests()
		guard running.isEmpty else {
			throw Refusal(reason: "\(running.joined(separator: ", ")) is still running. Close it before you \(action). Only one guest runs at a time so that no guest can change another one's files.")
		}
	}

	/// Integrated launch: verify, publish and hand the seal to the request.
	@MainActor static func prepareForLaunch(bundleName: String) async throws {
		LCSharedUtils.zagSetPreparedGuestDigest(nil, forBundle: bundleName)
		do {
			try ZagGuestSwitch.requireAdmission(bundle: bundleName)
            guard !ZagHostLibrary.profileMaintenanceActive else {
                throw Refusal(reason: "Wait for the profile operation to finish.")
            }
            guard ZagRuntimeSharedStorage.containersHostAllowed() else {
                throw Refusal(reason: "Zag Containers is unavailable or turned off.")
            }
            guard LCSharedUtils.zagMainProfileCredentialBoundaryReady() else {
                throw Refusal(reason: "Containers are locked until the existing shared Keychain is verified empty. Your signing identity and data have not been changed.")
            }
			LCLaunchDiagnostics.record("guest-copy-preparing", detail: "verifying authoritative and launch copies")
            let prepared = try await Task.detached(priority: .userInitiated) { try prepare(bundleName: bundleName) }.value
			// Re-check: nothing may have started while the copy was prepared.
			try ZagGuestSwitch.requireAdmission(bundle: bundleName)
            guard !ZagHostLibrary.profileMaintenanceActive else {
                throw Refusal(reason: "Wait for the profile operation to finish.")
            }
            guard ZagRuntimeSharedStorage.containersHostAllowed() else {
                throw Refusal(reason: "Zag Containers is unavailable or turned off.")
            }
            guard LCSharedUtils.zagMainProfileCredentialBoundaryReady() else {
                throw Refusal(reason: "Containers are locked until the existing shared Keychain is verified empty. Your signing identity and data have not been changed.")
            }
			LCLaunchDiagnostics.record("guest-copy-prepared", detail: "\(prepared.action); seal \(prepared.digest.prefix(12)); \(prepared.fileCount) files")
			// Text shown inside the app (alerts, prompts) in the current language.
			// Not fatal: LiveProcess falls back to the built-in English.
			if !LCSharedUtils.zagPublishRuntimeStrings() { LCLaunchDiagnostics.record("runtime-text", detail: "translated wording not published; English is used") }
			LCSharedUtils.zagSetPreparedGuestDigest(prepared.digest, forBundle: bundleName)
		} catch {
			LCLaunchDiagnostics.record("guest-copy-refused", detail: error.localizedDescription)
			LCLaunchDiagnostics.finish(withOutcome: "refused: \(error.localizedDescription)")
			throw error
		}
	}

	// MARK: Removal, recovery and reversal

	static func removeLaunchCopy(_ bundleName: String, launchRoot explicitRoot: URL? = nil) throws {
		guard isSafeBundleName(bundleName), let root = explicitRoot ?? launchRoot else { return }
		let target = root.appendingPathComponent(bundleName)
		var info = stat()
		guard lstat(target.path, &info) == 0 else { return }
		try FileManager.default.removeItem(at: target)
	}

	/// Removes interrupted publishes and launch copies with no installed guest.
	static func recoverLaunchCopies(privateRoot: URL = LCPath.bundlePath, launchRoot explicitRoot: URL? = nil) {
		guard let root = explicitRoot ?? launchRoot else { return }
		let fm = FileManager.default
		try? fm.removeItem(at: root.deletingLastPathComponent().appendingPathComponent(publishName))
		for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
			var info = stat()
			if !isSafeBundleName(name) || lstat(privateRoot.appendingPathComponent(name).path, &info) != 0 {
				try? fm.removeItem(at: root.appendingPathComponent(name))
			}
		}
	}

	/// Reverses the migration: removes every launch copy. Authoritative copies,
	/// records and data are untouched, so Build 61 (private layout) and this
	/// build both keep working; the next launch simply publishes again.
	static func removeAllLaunchCopies(launchRoot explicitRoot: URL? = nil) throws {
		guard let root = explicitRoot ?? launchRoot else { return }
		let fm = FileManager.default
		try? fm.removeItem(at: root.deletingLastPathComponent().appendingPathComponent(publishName))
		for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
			try fm.removeItem(at: root.appendingPathComponent(name))
		}
	}
}

/// Integrated Zag Store: icons the Store generates for guests are cached in
/// its private Caches folder, keyed by bundle name, never inside the
/// integrity-protected guest bundle. Losing the cache only means regenerating.
@objc(ZagGuestIconCache) public final class ZagGuestIconCache: NSObject {
	static var defaultRoot: URL? {
		FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("ZagGuestIcons", isDirectory: true)
	}

	@objc(pathForBundlePath:dark:) public static func path(bundlePath: String, dark: Bool) -> String? {
		path(bundlePath: bundlePath, dark: dark, root: defaultRoot)
	}

	static func path(bundlePath: String, dark: Bool, root: URL?) -> String? {
		let name = (bundlePath as NSString).lastPathComponent
		guard ZagGuestLaunchCopy.isSafeBundleName(name), let root else { return nil }
		let folder = root.appendingPathComponent(name, isDirectory: true)
		do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return nil }
		return folder.appendingPathComponent(dark ? "LCAppIconDark.png" : "LCAppIconLight.png").path
	}

	@objc(removeCacheForBundleName:) public static func removeCache(bundleName: String) {
		removeCache(bundleName: bundleName, root: defaultRoot)
	}

	static func removeCache(bundleName: String, root: URL?) {
		guard ZagGuestLaunchCopy.isSafeBundleName(bundleName), let root else { return }
		try? FileManager.default.removeItem(at: root.appendingPathComponent(bundleName, isDirectory: true))
	}
}

/// Every value in the runtime App Group can be written by guest code (it runs
/// in LiveProcess, which is entitled to the group). These helpers never trust,
/// adopt or mutate such a value in place.
enum ZagSharedStorageGuard {
	static let signingKeys = ["LCCertificateData", "LCCertificatePassword", "LCCertificateUpdateDate"]

	/// Removes signer settings from the shared group without reading them into
	/// any other storage. True when none remain.
	@discardableResult
	static func discardSigningMaterial(in shared: UserDefaults) -> Bool {
		for key in signingKeys where shared.object(forKey: key) != nil {
			shared.removeObject(forKey: key)
			NSLog("ZAG-CONTAINERS discarded %@ from runtime-shared storage", key)
		}
		_ = shared.synchronize()
		return signingKeys.allSatisfy { shared.object(forKey: $0) == nil }
	}

	/// The stored scheme list, keeping only plausible scheme strings; any other
	/// type or element is dropped rather than trusted.
	static func guestURLSchemes(in defaults: UserDefaults) -> [String] {
		guard let raw = defaults.object(forKey: "LCGuestURLSchemes") as? [Any] else { return [] }
		var seen = Set<String>()
		return raw.compactMap { $0 as? String }.filter { isPlausibleScheme($0) && seen.insert($0).inserted }
	}

	/// Rebuilds the list and writes it as a new array; never mutates the stored value.
	static func updateGuestURLSchemes(adding: [String] = [], removing: [String] = [], in defaults: UserDefaults) {
		var list = guestURLSchemes(in: defaults)
		let removed = Set(removing)
		list.removeAll { removed.contains($0) }
		for scheme in adding where isPlausibleScheme(scheme) && !list.contains(scheme) { list.append(scheme) }
		defaults.set(list, forKey: "LCGuestURLSchemes")
	}

	static func isPlausibleScheme(_ scheme: String) -> Bool {
		guard (1...64).contains(scheme.utf8.count), let first = scheme.unicodeScalars.first, CharacterSet.letters.contains(first) else { return false }
		let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+-."))
		return scheme.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
	}

	/// A stored dock width is used only when finite and within a sane range.
	static func dockWidth(_ stored: Double, fallback: Double) -> Double {
		stored.isFinite && stored >= 20 && stored <= 400 ? stored : fallback
	}
}

