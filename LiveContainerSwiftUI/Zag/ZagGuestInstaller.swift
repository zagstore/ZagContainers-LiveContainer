// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagGuestInstaller.swift — Zag Containers host
//
//  Installs a guest package prepared by Zag Store (ZagContainerGuestPackage).
//  The package holds only a patched, signed bundle and metadata; the host
//  holds no signing identity. Everything is checked against the manifest
//  while it is written to a staging folder, and the guest only replaces the
//  installed copy in one atomic swap, so an interrupted, truncated or altered
//  transfer installs nothing. Replacing a guest keeps its data folder and
//  settings. Guest data folders are separate folders inside this host's
//  sandbox, not separate iOS sandboxes.
//

import CryptoKit
import Foundation
import Security

struct ZagGuestInstaller {
	static let fileExtension = "zagguest"
	static let stagingName = ".ZagIncoming"
	static let maximumManifestBytes = 8 << 20
	static let maximumFiles = 200_000
	static let maximumTotalBytes: UInt64 = 8 << 30

	struct Manifest: Decodable {
		struct File: Decodable { let path: String; let size: UInt64; let sha256: String; let executable: Bool }
		let format: Int
		let bundleIdentifier: String
		let bundleName: String
		let executable: String
		let version: String?
		let build: String?
		let teamIdentifier: String
		let hostIdentifier: String
		let segCountMismatch: Bool
		let displayName: String?
		let directories: [String]
		let files: [File]
	}

	struct Result { let bundleName: String; let replaced: Bool; let dataUUID: String; let manifest: Manifest }

	enum Failure: LocalizedError {
		case refused(String)
		var errorDescription: String? { if case .refused(let reason) = self { return reason }; return nil }
	}

	/// Where installed guests live (LCPath.bundlePath) and their data
	/// (LCPath.dataPath), and this host's bundle identifier.
	let applications: URL
	let data: URL
	let hostIdentifier: String
	/// The host's team. Code from another team cannot run in the host, so
	/// such a package is refused before anything is written.
	let teamIdentifier: String?
	let trustedKeys: [SecKey]
	/// Laboratory only (ZAG_RUNTIME_LAB_LEGACY_IMPORT): a package addressed to
	/// the retired standalone host is accepted only when its seal verifies with
	/// this install's own executable-signing key. Nil everywhere else.
	var legacyTarget: LegacyTarget? = nil

	struct LegacyTarget {
		let hostIdentifier: String
		let signerKey: SecKey
	}

	struct Review {
		let manifest: Manifest
		let digest: Data
		let installedVersion: String?
		let installedBuild: String?

		enum Change { case new, replacement, downgrade, unknown }
		var change: Change {
			guard let installedVersion else { return .new }
			guard let order = Self.compare(manifest.version, installedVersion) else { return .unknown }
			if order != .orderedSame { return order == .orderedAscending ? .downgrade : .replacement }
			guard let build = Self.compare(manifest.build, installedBuild) else { return .unknown }
			return build == .orderedAscending ? .downgrade : .replacement
		}

		static func compare(_ a: String?, _ b: String?) -> ComparisonResult? {
			func components(_ value: String?) -> [UInt64]? {
				guard let value, value.utf8.count <= 128 else { return nil }
				let parts = value.split(separator: ".", omittingEmptySubsequences: false)
				guard parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
				let numbers = parts.compactMap { UInt64($0) }
				return numbers.count == parts.count ? numbers : nil
			}
			guard let left = components(a), let right = components(b) else { return nil }
			for i in 0..<max(left.count, right.count) {
				let x = i < left.count ? left[i] : 0
				let y = i < right.count ? right[i] : 0
				if x != y { return x < y ? .orderedAscending : .orderedDescending }
			}
			return .orderedSame
		}
	}

	func inspect(package: URL) throws -> Review {
		let input = try FileHandle(forReadingFrom: package)
		defer { try? input.close() }
		return try review(input)
	}

	private func review(_ input: FileHandle) throws -> Review {
		let (manifest, digest) = try readManifest(input)
		let destination = applications.appendingPathComponent(manifest.bundleName)
		guard FileManager.default.fileExists(atPath: destination.path) else {
			return Review(manifest: manifest, digest: digest, installedVersion: nil, installedBuild: nil)
		}
		let bytes = try Data(contentsOf: destination.appendingPathComponent("Info.plist"))
		guard let info = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
			  info["CFBundleIdentifier"] as? String == manifest.bundleIdentifier else {
			throw Failure.refused("The installed guest identifier does not match. Its data was left untouched.")
		}
		return Review(manifest: manifest, digest: digest, installedVersion: info["CFBundleShortVersionString"] as? String ?? "?",
					  installedBuild: info["CFBundleVersion"] as? String)
	}

	func install(package: URL, approved: Review) throws -> Result {
		let fm = FileManager.default
		let staging = applications.deletingLastPathComponent().appendingPathComponent(Self.stagingName)
		try? fm.removeItem(at: staging)                 // leftovers of an interrupted install never affect installed guests
		let work = staging.appendingPathComponent(UUID().uuidString)
		try fm.createDirectory(at: work, withIntermediateDirectories: true)
		defer { try? fm.removeItem(at: staging) }

		let input = try FileHandle(forReadingFrom: package)
		defer { try? input.close() }
		let current = try review(input)
		guard approved.digest == current.digest, approved.installedVersion == current.installedVersion,
			  approved.installedBuild == current.installedBuild else {
			throw Failure.refused("The package or installed version changed. Review the install again.")
		}
		let manifest = current.manifest
		let bundle = work.appendingPathComponent(manifest.bundleName)
		try extract(manifest, from: input, into: bundle)
		let bytes = try Data(contentsOf: bundle.appendingPathComponent("Info.plist"))
		guard let app = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
			  app["CFBundleIdentifier"] as? String == manifest.bundleIdentifier,
			  app["CFBundleExecutable"] as? String == manifest.executable,
			  app["CFBundleShortVersionString"] as? String == manifest.version,
			  app["CFBundleVersion"] as? String == manifest.build else {
			throw Failure.refused("The guest does not match its signed version or identity.")
		}

		let destination = applications.appendingPathComponent(manifest.bundleName)
		let existing = (try? Data(contentsOf: destination.appendingPathComponent("LCAppInfo.plist")))
			.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
		let replaced = fm.fileExists(atPath: destination.path)
		var info = existing ?? [:]
		// Package-controlled keys only; data folder, containers and the user's
		// per-app settings carry over from the installed copy.
		info["LCPatchRevision"] = 7
		info["dontSign"] = true
		info["dontInjectTweakLoader"] = true
		info["ZagPresigned"] = true
		// Installed with a private install record (Build 62 and later): a
		// missing record is then an error, never a reason to trust the copy.
		info[ZagGuestLaunchCopy.recordMarker] = true
		info["isJITNeeded"] = false
		info["segCountMismatch"] = manifest.segCountMismatch
		info["LCOrignalBundleIdentifier"] = manifest.bundleIdentifier
		if existing == nil, let kept = retained(manifest.bundleIdentifier) {
			// The guest was removed earlier with its data kept: reattach it.
			info["LCDataUUID"] = kept["LCDataUUID"]
			info["LCContainers"] = kept["LCContainers"]
		}
		var dataUUID = info["LCDataUUID"] as? String ?? ""
		if UUID(uuidString: dataUUID) == nil {
			dataUUID = UUID().uuidString
			info["LCDataUUID"] = dataUUID
			info["LCContainers"] = [["folderName": dataUUID, "name": "Default"]]
		}
		let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
		try plist.write(to: bundle.appendingPathComponent("LCAppInfo.plist"))
		let folder = data.appendingPathComponent(dataUUID)
		for sub in ["Documents", "Library/Preferences", "Library/Caches", "tmp"] {
			// Existing data is left exactly as it is: the host turns tmp into a
			// symbolic link, and lstat sees the link itself, not its target.
			var info = stat()
			if lstat(folder.appendingPathComponent(sub).path, &info) == 0 { continue }
			try fm.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
		}

		// Private install record: the SHA-256 of every packaged file. Launches
		// verify the installed copy against it before publishing a launch copy.
		let records = applications.deletingLastPathComponent().appendingPathComponent(ZagGuestLaunchCopy.recordsName)
		try fm.createDirectory(at: records, withIntermediateDirectories: true)
		let record = records.appendingPathComponent(manifest.bundleName + ".plist")
		let pendingRecord = records.appendingPathComponent(".pending-" + UUID().uuidString)
		var recorded: [String: String] = [:]
		for file in manifest.files { recorded[file.path] = file.sha256.lowercased() }
		try ZagGuestLaunchCopy.recordData(files: recorded, origin: "package").write(to: pendingRecord, options: .atomic)
		defer { try? fm.removeItem(at: pendingRecord) }

		try fm.createDirectory(at: applications, withIntermediateDirectories: true)
		if replaced {
			// One atomic swap: the path holds either the old or the new guest, never a partial one.
			guard renamex_np(bundle.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
				throw Failure.refused("The guest could not be replaced (\(String(cString: strerror(errno)))).")
			}
		} else {
			try fm.moveItem(at: bundle, to: destination)
		}
		// After the swap: a failure here leaves the old record, so the next
		// launch refuses (fail closed) until the guest is reinstalled.
		guard rename(pendingRecord.path, record.path) == 0 else {
			throw Failure.refused("The guest was installed but its install record could not be saved (\(String(cString: strerror(errno)))). Install it again before launching it.")
		}
		try? fm.removeItem(at: retainedRecord(manifest.bundleIdentifier))
		// A replaced guest gets its icon generated again from the new bundle.
		ZagGuestIconCache.removeCache(bundleName: manifest.bundleName)
		return Result(bundleName: manifest.bundleName, replaced: replaced, dataUUID: dataUUID, manifest: manifest)
	}

	// MARK: Data kept after removing a guest

	static let retainedName = ".ZagRetained"

	private func retainedRecord(_ bundleIdentifier: String) -> URL {
		applications.deletingLastPathComponent().appendingPathComponent(Self.retainedName)
			.appendingPathComponent(bundleIdentifier + ".plist")
	}

	/// Records the data profiles of a guest that is being removed with its
	/// data kept, so installing it again reattaches them.
	func retain(bundleIdentifier: String, info: [String: Any]) throws {
		guard Self.isSafeRelativePath(bundleIdentifier), !bundleIdentifier.contains("/") else { return }
		let kept: [String: Any] = ["LCDataUUID": info["LCDataUUID"] ?? "", "LCContainers": info["LCContainers"] ?? []]
		let record = retainedRecord(bundleIdentifier)
		try FileManager.default.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
		try PropertyListSerialization.data(fromPropertyList: kept, format: .xml, options: 0).write(to: record, options: .atomic)
	}

	/// The kept profiles of a removed guest, if their folders still exist.
	func retained(_ bundleIdentifier: String) -> [String: Any]? {
		guard let raw = try? Data(contentsOf: retainedRecord(bundleIdentifier)),
			  let kept = try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any],
			  let uuid = kept["LCDataUUID"] as? String, UUID(uuidString: uuid) != nil,
			  let containers = kept["LCContainers"] as? [[String: Any]],
			  containers.allSatisfy({ ($0["folderName"] as? String).flatMap(UUID.init(uuidString:)) != nil }),
			  FileManager.default.fileExists(atPath: data.appendingPathComponent(uuid).path) else { return nil }
		return kept
	}

	/// Every data folder named by a retained record.
	func retainedFolders() -> Set<String> {
		let folder = applications.deletingLastPathComponent().appendingPathComponent(Self.retainedName)
		var names = Set<String>()
		for record in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
			guard let raw = try? Data(contentsOf: record),
				  let kept = try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any] else { continue }
			for container in kept["LCContainers"] as? [[String: Any]] ?? [] {
				if let name = container["folderName"] as? String { names.insert(name) }
			}
		}
		return names
	}

	private func readManifest(_ input: FileHandle) throws -> (Manifest, Data) {
		let header = try read(input, 16)
		guard header.prefix(8) == Data("ZAGGUEST".utf8) else { throw Failure.refused("This is not a Zag Containers guest package.") }
		let signatureSize = Int(header[10]) | Int(header[11]) << 8
		guard header[8] == 2, header[9] == 0, (1...1024).contains(signatureSize) else {
			throw Failure.refused("A signed guest package is required. Prepare it again in the updated Zag Store.")
		}
		let length = header[12..<16].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
		guard length > 0, length <= Self.maximumManifestBytes else { throw Failure.refused("The guest package's manifest is invalid.") }
		let json = try read(input, length)
		let signature = try read(input, signatureSize)
		let payload = ZagGuestSeal.message(json)
		guard let teamIdentifier, !teamIdentifier.isEmpty, trustedKeys.contains(where: {
			SecKeyVerifySignature($0, .rsaSignatureMessagePKCS1v15SHA256, payload as CFData, signature as CFData, nil)
		}) else {
			throw Failure.refused("The host profile could not verify this package. Prepare it with a compatible signing identity.")
		}
		let manifest: Manifest
		do { manifest = try JSONDecoder().decode(Manifest.self, from: json) }
		catch { throw Failure.refused("The guest package's manifest is invalid.") }

		let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.")
		guard manifest.format == 2,
			  !manifest.bundleIdentifier.isEmpty, manifest.bundleIdentifier.count <= 255, !manifest.bundleIdentifier.hasPrefix("."),
			  manifest.bundleIdentifier.unicodeScalars.allSatisfy(allowed.contains),
			  manifest.bundleName == manifest.bundleIdentifier + ".app" else { throw Failure.refused("The guest package's manifest is invalid.") }
		let sealedForLegacyTarget = legacyTarget.map {
			manifest.hostIdentifier == $0.hostIdentifier &&
				SecKeyVerifySignature($0.signerKey, .rsaSignatureMessagePKCS1v15SHA256, payload as CFData, signature as CFData, nil)
		} ?? false
		guard manifest.hostIdentifier == hostIdentifier || sealedForLegacyTarget else {
			throw Failure.refused("This guest was prepared for another container host (\(manifest.hostIdentifier)).")
		}
		if manifest.teamIdentifier != teamIdentifier {
			throw Failure.refused("This guest was signed by team \(manifest.teamIdentifier), not by this host's team \(teamIdentifier). It could not run here.")
		}
		guard manifest.files.count <= Self.maximumFiles else { throw Failure.refused("The guest is too large.") }
		var remaining = Self.maximumTotalBytes
		for file in manifest.files {
			guard file.size <= remaining else { throw Failure.refused("The guest is too large.") }
			remaining -= file.size
		}
		var seen = Set<String>()
		for path in manifest.directories + manifest.files.map(\.path) {
			guard Self.isSafeRelativePath(path), path.lowercased().split(separator: "/").first != "lcappinfo.plist", seen.insert(path.lowercased()).inserted else {
				throw Failure.refused("The guest package contains an unsafe or duplicate path: \(path)")
			}
		}
		let files = Set(manifest.files.map(\.path))
		guard files.contains(manifest.executable), !manifest.executable.contains("/"), files.contains("Info.plist"),
			  manifest.files.allSatisfy({ $0.sha256.count == 64 && $0.sha256.allSatisfy(\.isHexDigit) }) else {
			throw Failure.refused("The guest package's manifest is invalid.")
		}
		return (manifest, Data(SHA256.hash(data: json)))
	}

	private func extract(_ manifest: Manifest, from input: FileHandle, into bundle: URL) throws {
		let fm = FileManager.default
		try fm.createDirectory(at: bundle, withIntermediateDirectories: false)
		for directory in manifest.directories {
			try fm.createDirectory(at: bundle.appendingPathComponent(directory), withIntermediateDirectories: true)
		}
		for file in manifest.files {
			let target = bundle.appendingPathComponent(file.path)
			try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
			let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, file.executable ? 0o755 : 0o644)
			guard fd >= 0 else { throw Failure.refused("The guest could not be written: \(file.path)") }
			let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
			var hasher = SHA256()
			var remaining = file.size
			while remaining > 0 {
				let chunk = try read(input, Int(min(remaining, 1 << 20)))
				hasher.update(data: chunk)
				try output.write(contentsOf: chunk)
				remaining -= UInt64(chunk.count)
			}
			try output.close()
			guard hasher.finalize().map({ String(format: "%02x", $0) }).joined() == file.sha256.lowercased() else {
				throw Failure.refused("The guest package is damaged: \(file.path) does not match.")
			}
		}
		guard try input.read(upToCount: 1)?.isEmpty ?? true else { throw Failure.refused("The guest package has unexpected trailing data.") }
	}

	private func read(_ input: FileHandle, _ count: Int) throws -> Data {
		var data = Data()
		while data.count < count {
			guard let chunk = try input.read(upToCount: count - data.count), !chunk.isEmpty else {
				throw Failure.refused("The guest package is incomplete.")
			}
			data.append(chunk)
		}
		return data
	}

	static func isSafeRelativePath(_ path: String) -> Bool {
		guard !path.isEmpty, path.utf8.count <= 1024, !path.hasPrefix("/"), !path.contains("\\") else { return false }
		guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return false }
		return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { $0 != "" && $0 != "." && $0 != ".." }
	}
}
