// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagHandoff.swift — Zag Containers host
//
//  Direct handoff from Zag Store, replacing the share sheet:
//
//  zagcontainers://hello?reply=zagstore-<bundle id>
//      The host answers <reply>://containers-host with its public identity:
//      bundle identifier, team, the SHA-1 of each certificate its profile
//      allows, and the profile's expiry. Nothing secret: all of it is in the
//      host's embedded profile. Zag Store uses it to check, before preparing
//      a guest, that the selected certificate can sign for this host.
//
//  zagcontainers://install?port=P&token=T&size=S&sha256=H&name=N
//      Zag Store serves one prepared package on 127.0.0.1:P to the first
//      client that presents the one-time token T. The host fetches exactly
//      S bytes, checks their SHA-256 against H, and installs only after the
//      user confirms. The package itself carries no signing material, and the
//      installer checks every file again (ZagGuestInstaller).
//

import CryptoKit
import Foundation
import Network
import UIKit

enum ZagHandoff {
	static let scheme = "zagcontainers"
	static let maximumBytes: UInt64 = 8 << 30

	struct Offer {
		let port: UInt16
		let token: String
		let size: UInt64
		let sha256: String
		let name: String
		let reply: ZagReply
	}

	enum Failure: LocalizedError {
		case refused(String)
		var errorDescription: String? { if case .refused(let reason) = self { return reason }; return nil }
	}

	static func isHandoff(_ url: URL) -> Bool { url.scheme?.lowercased() == scheme }

	static func offer(from url: URL) -> Offer? {
		guard url.host?.lowercased() == "install",
			  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
		func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
		guard let port = value("port").flatMap(UInt16.init), port >= 1024,
			  let token = value("token"), token.count >= 32, token.count <= 128, token.allSatisfy({ $0.isLetter || $0.isNumber }),
			  let size = value("size").flatMap(UInt64.init), size > 16, size <= maximumBytes,
			  let digest = value("sha256")?.lowercased(), digest.count == 64, digest.allSatisfy(\.isHexDigit),
			  let reply = ZagReply(request: url, subject: "install/" + digest) else { return nil }
		let name = String((value("name") ?? "").prefix(80).filter { !$0.isNewline })
		return Offer(port: port, token: token, size: size, sha256: digest, name: name.isEmpty ? "an app" : name, reply: reply)
	}

	/// Answers a hello with the host's public identity.
	@MainActor
	static func answerHello(_ url: URL) {
		guard url.host?.lowercased() == "hello", let reply = ZagReply(request: url, subject: "hello") else { return }
		var fields = [
			"bundle": ZagHostIdentity.bundleIdentifier,
			"team": ZagHostIdentity.teamIdentifier ?? "",
			"certs": ZagHostIdentity.certificateFingerprints.joined(separator: ","),
			"version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
			"format": "2"
		]
		if let expiry = ZagHostIdentity.expirationDate {
			fields["expires"] = ISO8601DateFormatter().string(from: expiry)
		}
		if let target = reply.answer(fields) { UIApplication.shared.open(target) }
	}

	/// Fetches the offered package into `folder`. The result has exactly the
	/// offered size and digest, or the call fails and leaves nothing behind.
	static func fetch(_ offer: Offer, into folder: URL) async throws -> URL {
		let fm = FileManager.default
		try fm.createDirectory(at: folder, withIntermediateDirectories: true)
		let file = folder.appendingPathComponent(UUID().uuidString + ".zagguest")
		guard fm.createFile(atPath: file.path, contents: nil) else { throw Failure.refused("The transfer could not be stored.") }
		do {
			let output = try FileHandle(forWritingTo: file)
			defer { try? output.close() }
			let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: offer.port)!, using: .tcp)
			defer { connection.cancel() }
			try await start(connection)
			try await send(connection, Data("ZAGXFER1 \(offer.token)\n".utf8))
			var hasher = SHA256()
			var received: UInt64 = 0
			while received < offer.size {
				let chunk = try await receive(connection, max: Int(min(offer.size - received, 1 << 20)))
				hasher.update(data: chunk)
				try output.write(contentsOf: chunk)
				received += UInt64(chunk.count)
			}
			guard ZagDataArchive.hex(hasher.finalize()) == offer.sha256 else {
				throw Failure.refused("The transfer from Zag Store was damaged. Try again.")
			}
			return file
		} catch {
			try? fm.removeItem(at: file)
			throw error
		}
	}

	private static func start(_ connection: NWConnection) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			var resumed = false
			connection.stateUpdateHandler = { state in
				guard !resumed else { return }
				switch state {
				case .ready: resumed = true; continuation.resume()
				case .failed, .waiting:
					resumed = true
					continuation.resume(throwing: Failure.refused("Zag Store is no longer offering this app. Start the installation again from Zag Store."))
				default: break
				}
			}
			connection.start(queue: .global(qos: .userInitiated))
		}
	}

	private static func send(_ connection: NWConnection, _ data: Data) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			connection.send(content: data, completion: .contentProcessed { error in
				if let error { continuation.resume(throwing: error) } else { continuation.resume() }
			})
		}
	}

	private static func receive(_ connection: NWConnection, max: Int) async throws -> Data {
		try await withCheckedThrowingContinuation { continuation in
			connection.receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, isComplete, error in
				if let error { continuation.resume(throwing: error) }
				else if let data, !data.isEmpty { continuation.resume(returning: data) }
				else if isComplete { continuation.resume(throwing: Failure.refused("The transfer from Zag Store ended early. Try again.")) }
				else { continuation.resume(throwing: Failure.refused("The transfer from Zag Store stopped. Try again.")) }
			}
		}
	}
}
