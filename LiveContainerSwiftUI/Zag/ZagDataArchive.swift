// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagDataArchive.swift — Zag Containers host
//
//  Backup and restore of one data profile as a single ".zagbackup" file:
//  "ZAGBKUP1" | manifest length (UInt32 LE) | manifest JSON | file contents.
//  Only ordinary files and folders are stored; symbolic links (such as the
//  host's tmp link) are left out and recreated by the host. A backup is
//  untrusted on restore: every path and byte is checked against the manifest
//  in a staging folder, and a restore always creates a new profile folder,
//  so it can never overwrite the host's files or another profile's data.
//

import CryptoKit
import Foundation

struct ZagDataArchive {
	static let fileExtension = "zagbackup"
	static let magic = Data("ZAGBKUP1".utf8)
	static let maximumManifestBytes = 16 << 20
	static let maximumFiles = 500_000
	static let maximumTotalBytes: UInt64 = 32 << 30

	struct Manifest: Codable {
		struct File: Codable { let path: String; let size: UInt64; let sha256: String }
		var format = 1
		let bundleIdentifier: String
		let profileName: String
		let created: Date
		let directories: [String]
		let files: [File]
	}

	enum Failure: LocalizedError {
		case refused(String)
		var errorDescription: String? { if case .refused(let reason) = self { return reason }; return nil }
	}

	// MARK: Export

	static func export(profile folder: URL, bundleIdentifier: String, profileName: String, to output: URL) throws {
		let fm = FileManager.default
		let root = folder.standardizedFileURL.resolvingSymlinksInPath()
		let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
		guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: []) else {
			throw Failure.refused("The profile could not be read.")
		}
		var directories: [String] = []
		var files: [(URL, Manifest.File)] = []
		for case let url as URL in walker {
			let values = try url.resourceValues(forKeys: Set(keys))
			if values.isSymbolicLink == true { walker.skipDescendants(); continue }
			let path = String(url.standardizedFileURL.path.dropFirst(root.path.count + 1))
			guard ZagGuestInstaller.isSafeRelativePath(path) else { continue }
			if values.isDirectory == true { directories.append(path); continue }
			guard values.isRegularFile == true else { continue }
			let (size, digest) = try hash(url)
			files.append((url, .init(path: path, size: size, sha256: digest)))
		}
		let manifest = Manifest(bundleIdentifier: bundleIdentifier, profileName: profileName, created: Date(),
								directories: directories.sorted(), files: files.map(\.1))
		let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .iso8601
		let json = try encoder.encode(manifest)
		guard json.count <= maximumManifestBytes else { throw Failure.refused("The profile has too many files to back up.") }

		try? fm.removeItem(at: output)
		guard fm.createFile(atPath: output.path, contents: nil) else { throw Failure.refused("The backup could not be created.") }
		let out = try FileHandle(forWritingTo: output)
		defer { try? out.close() }
		var header = magic
		withUnsafeBytes(of: UInt32(json.count).littleEndian) { header.append(contentsOf: $0) }
		try out.write(contentsOf: header + json)
		for (url, entry) in files {
			let input = try FileHandle(forReadingFrom: url)
			defer { try? input.close() }
			var written: UInt64 = 0
			while written < entry.size, let chunk = try input.read(upToCount: Int(min(entry.size - written, 1 << 20))), !chunk.isEmpty {
				try out.write(contentsOf: chunk)
				written += UInt64(chunk.count)
			}
			guard written == entry.size else { throw Failure.refused("\(entry.path) changed during the backup. Close the app and try again.") }
		}
	}

	/// Build 84: the validated manifest only (header and file list, no file
	/// data), to tell which installed app a backup belongs to before restoring.
	static func manifest(of backup: URL) throws -> Manifest {
		let input = try FileHandle(forReadingFrom: backup)
		defer { try? input.close() }
		return try readManifest(input)
	}

	/// Reads and validates the header and manifest; `restore` checks every
	/// file's data afterwards.
	private static func readManifest(_ input: FileHandle) throws -> Manifest {
		let header = try read(input, 12)
		guard header.prefix(8) == magic else { throw Failure.refused("This is not a Zag Containers backup.") }
		let length = header[8..<12].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
		guard length > 0, length <= maximumManifestBytes else { throw Failure.refused("The backup is damaged.") }
		let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
		guard let manifest = try? decoder.decode(Manifest.self, from: try read(input, length)), manifest.format == 1 else {
			throw Failure.refused("The backup is damaged.")
		}
		guard manifest.files.count <= maximumFiles,
			  manifest.files.reduce(UInt64(0), { $0 &+ $1.size }) <= maximumTotalBytes else { throw Failure.refused("The backup is too large.") }
		var seen = Set<String>()
		for path in manifest.directories + manifest.files.map(\.path) {
			guard ZagGuestInstaller.isSafeRelativePath(path), seen.insert(path.lowercased()).inserted else {
				throw Failure.refused("The backup contains an unsafe or duplicate path: \(path)")
			}
		}
		guard manifest.files.allSatisfy({ $0.sha256.count == 64 && $0.sha256.allSatisfy(\.isHexDigit) }) else {
			throw Failure.refused("The backup is damaged.")
		}

		return manifest
	}

	// MARK: Restore

	/// Checks `backup` completely, then moves it into `destination`, which
	/// must not exist yet. Returns the manifest.
	static func restore(_ backup: URL, into destination: URL, staging: URL) throws -> Manifest {
		let fm = FileManager.default
		guard !fm.fileExists(atPath: destination.path) else { throw Failure.refused("The restore target already exists.") }
		try? fm.removeItem(at: staging)
		try fm.createDirectory(at: staging, withIntermediateDirectories: true)
		defer { try? fm.removeItem(at: staging) }
		let input = try FileHandle(forReadingFrom: backup)
		defer { try? input.close() }
		let manifest = try readManifest(input)


		let root = staging.appendingPathComponent("profile")
		try fm.createDirectory(at: root, withIntermediateDirectories: false)
		for directory in manifest.directories {
			try fm.createDirectory(at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
		}
		for file in manifest.files {
			let target = root.appendingPathComponent(file.path)
			try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
			let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
			guard fd >= 0 else { throw Failure.refused("The backup could not be restored: \(file.path)") }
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
			guard hex(hasher.finalize()) == file.sha256.lowercased() else {
				throw Failure.refused("The backup is damaged: \(file.path) does not match.")
			}
		}
		guard try input.read(upToCount: 1)?.isEmpty ?? true else { throw Failure.refused("The backup has unexpected trailing data.") }
		// The host recreates these; a backup never supplies them.
		for name in ["tmp", "LCContainerInfo.plist"] { try? fm.removeItem(at: root.appendingPathComponent(name)) }
		for sub in ["Documents", "Library/Preferences", "Library/Caches", "tmp"] {
			try fm.createDirectory(at: root.appendingPathComponent(sub), withIntermediateDirectories: true)
		}
		try fm.moveItem(at: root, to: destination)
		return manifest
	}

	// MARK: Helpers

	static func hash(_ url: URL) throws -> (UInt64, String) {
		let input = try FileHandle(forReadingFrom: url)
		defer { try? input.close() }
		var hasher = SHA256()
		var size: UInt64 = 0
		while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
			hasher.update(data: chunk)
			size += UInt64(chunk.count)
		}
		return (size, hex(hasher.finalize()))
	}

	static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
		digest.map { String(format: "%02x", $0) }.joined()
	}

	private static func read(_ input: FileHandle, _ count: Int) throws -> Data {
		var data = Data()
		while data.count < count {
			guard let chunk = try input.read(upToCount: count - data.count), !chunk.isEmpty else {
				throw Failure.refused("The backup is incomplete.")
			}
			data.append(chunk)
		}
		return data
	}
}
