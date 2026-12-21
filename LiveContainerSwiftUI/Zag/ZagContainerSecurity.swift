// Shared by Zag Store and the execution host. No persistent secrets.
import CryptoKit
import Foundation

enum ZagGuestSeal {
	static func message(_ json: Data) -> Data {
		Data("ZAGGUEST/v2/manifest\0".utf8) + json
	}
}

/// One outstanding capability per operation in the initiating Store process.
/// A callback carries a MAC, never the capability itself.
struct ZagReply {
	let scheme: String
	let subject: String
	let id: String
	private let secret: Data
	private let deadline: Date

	init(scheme: String, subject: String, lifetime: TimeInterval) {
		self.scheme = scheme
		self.subject = subject
		id = UUID().uuidString
		secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
		deadline = Date().addingTimeInterval(lifetime)
	}

	var request: [URLQueryItem] {
		[URLQueryItem(name: "reply", value: scheme), URLQueryItem(name: "request", value: id),
		 URLQueryItem(name: "challenge", value: secret.base64EncodedString())]
	}

	init?(request: URL, subject: String) {
		guard let fields = Self.fields(request), let scheme = fields["reply"],
			  scheme.hasPrefix("zagstore-"), scheme.count <= 200,
			  scheme.utf8.allSatisfy({ "abcdefghijklmnopqrstuvwxyz0123456789-.".utf8.contains($0) }),
			  let id = fields["request"], UUID(uuidString: id) != nil,
			  let value = fields["challenge"], let key = Data(base64Encoded: value), key.count == 32 else { return nil }
		self.scheme = scheme
		self.subject = subject
		self.id = id
		secret = key
		deadline = .distantFuture
	}

	private static func fields(_ url: URL) -> [String: String]? {
		guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
		var fields = [String: String]()
		for item in items {
			guard let value = item.value, fields.updateValue(value, forKey: item.name) == nil else { return nil }
		}
		return fields
	}

	private func message(_ fields: [String: String]) throws -> Data {
		let pairs = fields.keys.sorted().flatMap { [$0, fields[$0]!] }
		return try JSONEncoder().encode(["ZagReply/2", scheme, subject, id] + pairs)
	}

	func answer(_ fields: [String: String]) -> URL? {
		guard let payload = try? message(fields) else { return nil }
		let tag = HMAC<SHA256>.authenticationCode(for: payload, using: SymmetricKey(data: secret))
		var url = URLComponents()
		url.scheme = scheme
		url.host = "containers-host"
		url.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) } + [
			URLQueryItem(name: "request", value: id), URLQueryItem(name: "mac", value: Data(tag).base64EncodedString())]
		return url.url
	}

	static func consume(_ url: URL, pending: inout ZagReply?, now: Date = Date()) -> [String: String]? {
		guard let active = pending, now < active.deadline, url.scheme?.lowercased() == active.scheme,
			  url.host == "containers-host", var fields = fields(url),
			  fields.removeValue(forKey: "request") == active.id,
			  let encoded = fields.removeValue(forKey: "mac"), let tag = Data(base64Encoded: encoded),
			  let payload = try? active.message(fields),
			  HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: payload, using: SymmetricKey(data: active.secret))
		else { return nil }
		pending = nil
		return fields
	}
}
