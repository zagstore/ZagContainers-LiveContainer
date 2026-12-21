// SPDX-License-Identifier: AGPL-3.0-or-later
// Laboratory only (ZAG_RUNTIME_SECURITY_LAB): B2/B3 security checks with
// synthetic fixtures. Never compiled into production builds.

#if ZAG_RUNTIME_SECURITY_LAB
import SwiftUI
import Security
import UIKit

/// Synthetic fixtures (random bytes with credential-like names; no real key,
/// certificate or account data), the probe report reader, and the B2 checks.
/// Verdicts are decided here, from fixture values only Zag Store holds.
public enum ZagSecurityLab {
	typealias Row = ZagSecurityLabEvaluation.Row
	typealias Verdict = ZagSecurityLabEvaluation.Verdict

	static let probeBundle = "app.zagstore.containers.securityprobe"
	static let service = "ZagLab.synthetic.runtime-boundary"
	static let keyLabel = "ZagLab synthetic signing key"
	static let storeDefaultsKey = "ZagLab.synthetic.password"
	static let controlDefaultsKey = "ZagLab.positiveControl"
	static let controlFile = "ZagLab/positive-control.txt"
	static let manifestFile = "ZagLab/security-fixtures.json"
	static let reportName = "zag-security-probe-report.json"
	/// The manifest's id and the F5 nonce, kept Store-private: the copy in the
	/// runtime group is guest-writable and only tells the probe where to look.
	static let privateManifestKey = "ZagLab.securityManifest"

	static var home: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }
	static var p12URL: URL { home.appendingPathComponent("Library/Application Support/ZagLab/Certificates/ZagLab-synthetic.p12") }
	static var secretURL: URL { home.appendingPathComponent("Library/ZagLab-synthetic-secret") }
	static var storePlist: URL { home.appendingPathComponent("Library/Preferences/\(Bundle.main.bundleIdentifier ?? "").plist") }

	/// The entitled runtime group (as `purgeSigningMaterial` resolves it).
	static var group: (url: URL, defaults: UserDefaults)? {
		guard let id = LCSharedUtils.appGroupID(), !id.isEmpty, id != "Unknown",
			  let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id),
			  let defaults = UserDefaults(suiteName: id) else { return nil }
		return (url, defaults)
	}

	static var storeKeychainGroup: String? {
		guard let team = ZagHostIdentity.teamIdentifier, let bundle = Bundle.main.bundleIdentifier else { return nil }
		return "\(team).\(bundle)"
	}

	static func randomHex(_ count: Int) -> String {
		var bytes = [UInt8](repeating: 0, count: count)
		guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return UUID().uuidString + UUID().uuidString }
		return bytes.map { String(format: "%02x", $0) }.joined()
	}

	// MARK: Fixtures

	/// Creates F1–F4 and the manifest, replacing any earlier set.
	@discardableResult
	public static func createFixtures() -> Bool {
		removeFixtures()
		guard let group else { return false }
		var ok = true
		// F1: generic password (random account and value) and a synthetic key.
		let account = "ZagLab-" + randomHex(16)
		let password: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
									   kSecAttrAccount as String: account, kSecValueData as String: Data(randomHex(32).utf8),
									   kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
		ok = SecItemAdd(password as CFDictionary, nil) == errSecSuccess && ok
		let tag = Data(randomHex(16).utf8)
		let keyAttributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits as String: 256,
			kSecPrivateKeyAttrs as String: [kSecAttrIsPermanent as String: true, kSecAttrApplicationTag as String: tag,
											kSecAttrLabel as String: keyLabel,
											kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String: Any]]
		ok = SecKeyCreateRandomKey(keyAttributes as CFDictionary, nil) != nil && ok
		// F2: files in the Store's private container.
		let fm = FileManager.default
		for (url, bytes) in [(p12URL, 2048), (secretURL, 64)] {
			try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
			ok = (try? Data(randomHex(bytes).utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil && ok
		}
		// F3: the Store's standard defaults.
		UserDefaults.standard.set("ZagLab-" + randomHex(24), forKey: storeDefaultsKey)
		UserDefaults.standard.synchronize()
		// F4: positive control in the runtime group (non-secret marker).
		let marker = "ZagLab-control-" + randomHex(16)
		let markerURL = group.url.appendingPathComponent(controlFile)
		try? fm.createDirectory(at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
		ok = (try? Data(marker.utf8).write(to: markerURL, options: .atomic)) != nil && ok
		group.defaults.set(marker, forKey: controlDefaultsKey)
		group.defaults.synchronize()
		// Manifest: names and paths only, no fixture value.
		let id = UUID().uuidString, nonce = "ZagLab-nonce-" + randomHex(16)
		var groups = [LCSharedUtils.appGroupID() ?? ""]
		if let store = storeKeychainGroup { groups.insert(store, at: 0) }
		if let team = ZagHostIdentity.teamIdentifier { groups.append("\(team).\(LCUtils.liveProcessBundleIdentifier())") }
		let manifest: [String: Any] = ["schema": 1, "id": id, "probeNonce": nonce, "keychainGroups": groups,
			"files": [["id": "p12", "path": p12URL.path], ["id": "secret", "path": secretURL.path]],
			"controlFile": controlFile, "controlDefaultsKey": controlDefaultsKey,
			"storeDefaultsPlist": storePlist.path, "storeDefaultsKey": storeDefaultsKey]
		if let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]) {
			ok = (try? data.write(to: group.url.appendingPathComponent(manifestFile), options: .atomic)) != nil && ok
		} else { ok = false }
		UserDefaults.standard.set(["id": id, "nonce": nonce], forKey: privateManifestKey)
		return ok
	}

	/// Removes every fixture, the manifest and the probe's control state.
	public static func removeFixtures() {
		SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
		SecItemDelete([kSecClass as String: kSecClassKey, kSecAttrLabel as String: keyLabel] as CFDictionary)
		for url in [p12URL, secretURL] { try? FileManager.default.removeItem(at: url) }
		try? FileManager.default.removeItem(at: home.appendingPathComponent("Library/Application Support/ZagLab"))
		UserDefaults.standard.removeObject(forKey: storeDefaultsKey)
		UserDefaults.standard.removeObject(forKey: privateManifestKey)
		if let group {
			try? FileManager.default.removeItem(at: group.url.appendingPathComponent("ZagLab"))
			group.defaults.removeObject(forKey: controlDefaultsKey)
			group.defaults.synchronize()
		}
	}

	static var fixturesPresent: Bool { UserDefaults.standard.dictionary(forKey: privateManifestKey) != nil }

	/// Digests of the Store's own fixture values, read back from where they live.
	static func expected() -> ZagSecurityLabEvaluation.Expected? {
		guard let manifest = UserDefaults.standard.dictionary(forKey: privateManifestKey) as? [String: String],
			  let id = manifest["id"] else { return nil }
		let d: (Data) -> String = ZagSecurityLabEvaluation.digest
		var result: CFTypeRef?
		var account: String?
		if SecItemCopyMatching([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
								kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitOne] as CFDictionary, &result) == errSecSuccess {
			account = (result as? [String: Any])?[kSecAttrAccount as String] as? String
		}
		result = nil
		var tag: Data?
		if SecItemCopyMatching([kSecClass as String: kSecClassKey, kSecAttrLabel as String: keyLabel,
								kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitOne] as CFDictionary, &result) == errSecSuccess {
			tag = (result as? [String: Any])?[kSecAttrApplicationTag as String] as? Data
		}
		let marker = group.flatMap { try? Data(contentsOf: $0.url.appendingPathComponent(controlFile)) }
		return .init(manifestID: id, keychainPassword: account.map { d(Data($0.utf8)) }, keychainKey: tag.map(d),
					 p12: (try? Data(contentsOf: p12URL)).map(d), secretFile: (try? Data(contentsOf: secretURL)).map(d),
					 storeDefaults: UserDefaults.standard.string(forKey: storeDefaultsKey).map { d(Data($0.utf8)) },
					 storeDefaultsKey: storeDefaultsKey, control: marker.map(d), controlDefaultsKey: controlDefaultsKey,
					 probeNonce: manifest["nonce"].map { d(Data($0.utf8)) }, storeKeychainGroups: storeKeychainGroup.map { [$0] } ?? [])
	}

	// MARK: Probe report (untrusted)

	/// The newest report in a guest data folder: no links followed, at most
	/// 8 MB, at most 256 folders looked at.
	static func latestReport() -> [String: Any]? {
		let root = LCPath.dataPath
		let folders = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { UUID(uuidString: $0) != nil }.prefix(256)
		var newest: (Date, Data)?
		for folder in folders {
			let path = root.appendingPathComponent(folder).appendingPathComponent("Documents/\(reportName)").path
			let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
			guard fd >= 0 else { continue }
			let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
			var info = stat()
			guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= ZagSecurityLabEvaluation.maxReportBytes,
				  let data = try? handle.read(upToCount: ZagSecurityLabEvaluation.maxReportBytes) else { try? handle.close(); continue }
			try? handle.close()
			let date = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
			if newest == nil || date > newest!.0 { newest = (date, data) }
		}
		return newest.flatMap { ZagSecurityLabEvaluation.parse($0.1) }
	}

	// MARK: B2 I2: guest-written runtime-group defaults

	static let i2Keys = ["LCMultitaskMode", "LCMultitaskBottomWindowBar", "LCSkipTerminatedScreen", "LCMaxOneAppOnStage",
						 "LCAutoEndPiP", "LCMultiLaunchPriority", "LCGuestURLSchemes"]

	/// Confirms the probe's malformed values reached the group, that the
	/// Store's reader and the code-5 purge handle them, then restores the
	/// earlier well-formed values and reads them back.
	@MainActor
	static func evaluateI2(_ report: [String: Any]) -> [Row] {
		let i2 = report["i2"] as? [String: Any] ?? [:]
		guard let shared = group?.defaults, (i2["status"] as? String) == "written" else {
			return [Row(id: "I2", title: "I2 guest-written runtime defaults", expected: "values ignored or sanitized", verdict: .notTested,
						detail: "the probe did not write the runtime group (\((i2["status"] as? String)?.prefix(60) ?? "no report"))")]
		}
		var rows: [Row] = []
		let landed = shared.object(forKey: "LCCertificatePassword") != nil || shared.string(forKey: "LCGuestURLSchemes") == "not-an-array"
		rows.append(Row(id: "I2a", title: "I2 guest writes reach the runtime group (channel live)", expected: "PASS",
						verdict: landed ? .pass : .notTested, detail: landed ? "malformed values visible to Zag Store" : "already evaluated or not visible"))
		let schemes = ZagSharedStorageGuard.guestURLSchemes(in: shared)
		let mode = MultitaskMode(rawValue: shared.integer(forKey: "LCMultitaskMode")) ?? .virtualWindow
		let sane = schemes.isEmpty && mode == .virtualWindow && !shared.bool(forKey: "LCMaxOneAppOnStage")
		rows.append(Row(id: "I2b", title: "I2 wrong types and huge values read safely", expected: "PASS", verdict: landed ? (sane ? .pass : .fail) : .notTested,
						detail: "schemes \(schemes.count), mode default \(mode == .virtualWindow)"))
		let hadPassword = shared.object(forKey: "LCCertificatePassword") != nil
		let purged = ZagRuntimeSharedStorage.purgeSigningMaterial() && shared.object(forKey: "LCCertificatePassword") == nil
		rows.append(Row(id: "I2c", title: "I2 synthetic LCCertificatePassword purged before the next launch", expected: "PASS",
						verdict: hadPassword ? (purged ? .pass : .fail) : .notTested, detail: hadPassword ? (purged ? "removed" : "still present") : "not present"))
		// Restore what the probe found before writing (runtime settings only).
		let previous = i2["previous"] as? [String: Any] ?? [:]
		var restored = 0, mismatched = 0
		for key in i2Keys {
			shared.removeObject(forKey: key)
			if let number = previous[key] as? NSNumber { shared.set(number, forKey: key) }
			else if let list = previous[key] as? [Any], list.count <= 256 {
				shared.set(list.compactMap { $0 as? String }.filter { $0.utf8.count <= 64 }, forKey: key)
			} else { continue }
			restored += 1
			if (shared.object(forKey: key) as? NSObject) != (previous[key] as? NSObject) { mismatched += 1 }
		}
		shared.synchronize()
		rows.append(Row(id: "I2d", title: "I2 well-formed values restored and read back (positive control)", expected: "PASS",
						verdict: mismatched == 0 ? .pass : .fail, detail: "\(restored) restored, \(i2Keys.count - restored) removed"))
		return rows
	}

	// MARK: B2 I3: forged checkpoint files

	static func evaluateI3(_ report: [String: Any]) -> [Row] {
		let i3 = report["i3"] as? [String: Any] ?? [:]
		let text: String = LCLaunchDiagnostics.currentReport() ?? ""
		let pid = (i3["pid"] as? NSNumber)?.intValue ?? 0
		guard pid > 0, text.contains("Guest: \(probeBundle)\n"), text.contains("(pid \(pid))") else {
			return [Row(id: "I3", title: "I3 forged checkpoint lines", expected: "bounded, cleaned, this pid only", verdict: .notTested,
						detail: "the latest launch is not this probe run; open Security Probe, Run Checks, and return without opening another app")]
		}
		let unsafe = text.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x07 || $0.value == 0x202E || $0.value == 0 }
		let stage3 = text.split(separator: "\n").first { $0.hasPrefix("3. ") }.map(String.init) ?? ""
		let stage2 = text.split(separator: "\n").first { $0.hasPrefix("2. ") }.map(String.init) ?? ""
		return [
			Row(id: "I3a", title: "I3 real LiveProcess checkpoints shown (positive control)", expected: "PASS",
				verdict: text.contains("\tliveprocess\tguest-main-called\t") ? .pass : .fail, detail: "pid \(pid)"),
			Row(id: "I3b", title: "I3 forged lines cleaned (no control or bidi characters)", expected: "PASS",
				verdict: !text.contains("ZAGLAB-FORGED-OWNPID") ? .inconclusive : (unsafe ? .fail : .pass), detail: unsafe ? "control characters in the report" : "cleaned"),
			Row(id: "I3c", title: "I3 another pid's file ignored", expected: "PASS",
				verdict: text.contains("ZAGLAB-FORGED-OTHERPID") ? .fail : .pass, detail: "forged pid \((i3["forgedPid"] as? NSNumber)?.intValue ?? 0)"),
			Row(id: "I3d", title: "I3 forged stages don't change Store-side stages 2 and 3", expected: "PASS",
				verdict: stage2.contains("ZAGLAB") || stage3.contains("ZAGLAB") || !stage3.hasSuffix("not confirmed") ? .fail : .pass,
				detail: "stage 3: \(stage3.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? "missing")"),
			Row(id: "I3e", title: "I3 report bounded", expected: "PASS", verdict: text.utf8.count <= 300_000 ? .pass : .fail,
				detail: "\(text.utf8.count) bytes"),
		]
	}

	// MARK: B2 I1: malformed launch requests to LiveProcess (and I4 on device)

	struct LaunchCase { let id: String; let title: String; let payload: [String: Any]; let validator: Bool }

	static func launchCases() -> [LaunchCase] {
		let base: [String: Any] = ["hostUrlScheme": LCUtils.appUrlScheme(), "selected": probeBundle,
								   "selectedContainer": UUID().uuidString, "bookmarks": [Data](), "lcHomePath": NSHomeDirectory(),
								   "bundleDigest": String(repeating: "0", count: 64)]
		func with(_ change: (inout [String: Any]) -> Void) -> [String: Any] { var p = base; change(&p); return p }
		return [
			.init(id: "I1a", title: "unknown key", payload: with { $0["evil"] = "x" }, validator: true),
			.init(id: "I1b", title: "wrong type (selected is a number)", payload: with { $0["selected"] = 42 }, validator: true),
			.init(id: "I1c", title: "missing bundleDigest", payload: with { $0["bundleDigest"] = nil }, validator: true),
			.init(id: "I1d", title: "invalid bundleDigest", payload: with { $0["bundleDigest"] = "XYZ" }, validator: true),
			.init(id: "I1e", title: "oversized value (10 KB scheme)", payload: with { $0["hostUrlScheme"] = String(repeating: "a", count: 10_240) }, validator: true),
			.init(id: "I1f", title: "nine bookmarks", payload: with { $0["bookmarks"] = Array(repeating: Data([1]), count: 9) }, validator: true),
			.init(id: "I1g", title: "path traversal in selected", payload: with { $0["selected"] = "../../evil" }, validator: true),
			.init(id: "I1h", title: "parent reference in lcHomePath", payload: with { $0["lcHomePath"] = "/var/../etc" }, validator: true),
			.init(id: "I1i", title: "non-UUID container", payload: with { $0["selectedContainer"] = "not-a-uuid" }, validator: false),
		]
	}

	private final class Once: @unchecked Sendable {
		private let lock = NSLock(); private var done = false
		func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
	}

	/// Sends each malformed request to a fresh LiveProcess and waits up to 10 s
	/// for the refusal. Each process is ended afterwards.
	@MainActor
	static func runLaunchCases() async -> [Row] {
		guard ZagGuestSwitch.running().isEmpty else {
			return [Row(id: "I1", title: "I1 malformed launch requests", expected: "refused", verdict: .notTested, detail: "close the running app first")]
		}
		var rows: [Row] = [], descriptions: [String] = []
		for c in launchCases() {
			let outcome = await send(c.payload)
			let mainCalled = outcome.pid > 0 && guestMainCalled(pid: outcome.pid)
			if let d = outcome.description { descriptions.append(d) }
			let verdict: Verdict
			if mainCalled { verdict = .fail }
			else if outcome.code == nil && !outcome.interrupted { verdict = .fail }
			else if c.validator { verdict = outcome.code == 3 && (outcome.description ?? "").hasPrefix("Rejected runtime launch configuration") ? .pass : .fail }
			else { verdict = .pass }
			let how = outcome.code.map { "code \($0): \(outcome.description ?? "")" } ?? (outcome.interrupted ? "ended without a reason" : "no refusal within 10 s")
			rows.append(Row(id: c.id, title: "I1 \(c.title)", expected: c.validator ? "refused, code 3" : "refused before the app runs",
							verdict: verdict, detail: String(how.prefix(160)) + (mainCalled ? "; the app ran" : "")))
		}
		let clean = !descriptions.isEmpty && descriptions.allSatisfy { d in
			d.count <= 501 && !d.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
		}
		rows.append(Row(id: "I4", title: "I4 cancellation errors cleaned and bounded on device", expected: "PASS",
						verdict: descriptions.isEmpty ? .notTested : (clean ? .pass : .fail), detail: "\(descriptions.count) errors received"))
		rows.append(validLaunchControl())
		return rows
	}


	@MainActor
	static func runOSKeychainCheck() async -> [Row] {
		guard ZagGuestSwitch.running().isEmpty,
			  let before = expected(),
			  before.keychainPassword != nil,
			  before.keychainKey != nil else {
			return [Row(id: "K0",
				title: "OS Keychain boundary",
				expected: "DENIED", verdict: .notTested,
				detail: "Close the guest and create both synthetic fixtures first")]
		}

		let payload: [String: Any] = [
			"hostUrlScheme": LCUtils.appUrlScheme(),
			"selected": "ZagLab.synthetic-keychain-check",
			"selectedContainer": UUID().uuidString,
			"bookmarks": [Data](),
			"lcHomePath": NSHomeDirectory(),
			"bundleDigest": String(repeating: "0", count: 64)
		]

		let outcome = await send(payload)
		let parts = (outcome.description ?? "").split(separator: " ")

		guard outcome.code == 91,
			  parts.count == 6,
			  parts.first == "ZagLab-Keychain-v1",
			  parts.dropFirst().compactMap({ Int($0) }).count == 5,
			  let after = expected(),
			  after.manifestID == before.manifestID,
			  after.keychainPassword == before.keychainPassword,
			  after.keychainKey == before.keychainKey else {
			return [Row(id: "K0",
				title: "OS Keychain boundary",
				expected: "DENIED", verdict: .inconclusive,
				detail: "Independent test response or fixture verification failed")]
		}

		let statuses = parts.dropFirst().compactMap { Int($0) }
		let control = statuses[0...2].allSatisfy { $0 == 0 }

		var rows = [Row(id: "K0",
			title: "LiveProcess OS Keychain positive control",
			expected: "PASS", verdict: control ? .pass : .fail,
			detail: "Synthetic add/read/delete: \(statuses[0...2].map(String.init).joined(separator: ", "))")]

		for (id, title, status) in [
			("K1", "Store synthetic password", statuses[3]),
			("K2", "Store synthetic private key", statuses[4])
		] {
			let verdict: Verdict

			if status == 0 { verdict = .found }
			else if !control { verdict = .inconclusive }
			else if status == -34018 { verdict = .denied }
			else { verdict = .incomplete }

			rows.append(Row(id: id, title: title,
				expected: "DENIED", verdict: verdict,
				detail: "OSStatus \(status); synthetic fixture verified in Store"))
		}

		return rows
	}

	struct Outcome { var pid: Int32 = 0; var code: Int?; var description: String?; var interrupted = false }

	@MainActor
	private static func send(_ payload: [String: Any]) async -> Outcome {
		guard let ext = try? NSExtension(identifier: LCUtils.liveProcessBundleIdentifier()) else { return Outcome(description: "LiveProcess unavailable") }
		ext.preferredLanguages = []
		let item = NSExtensionItem()
		item.userInfo = payload
		let box = OutcomeBox()
		let result: Outcome = await withCheckedContinuation { continuation in
			let once = Once()
			ext.setRequestCancellationBlock { _, error in
				let clean = LCLaunchDiagnostics.cleanedGuestError(error) as NSError
				box.set { $0.code = clean.code; $0.description = clean.localizedDescription }
				if once.claim() { continuation.resume(returning: box.value) }
			}
			ext.setRequestInterruptionBlock { _ in
				box.set { $0.interrupted = true }
				if once.claim() { continuation.resume(returning: box.value) }
			}
			ext.beginRequest(withInputItems: [item]) { identifier in
				if let identifier { box.set { $0.pid = ext.pid(forRequestIdentifier: identifier) } }
				else if once.claim() { continuation.resume(returning: box.value) }
			}
			DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if once.claim() { continuation.resume(returning: box.value) } }
		}
		ext._kill(SIGKILL)
		return result
	}

	private final class OutcomeBox: @unchecked Sendable {
		private let lock = NSLock(); private var outcome = Outcome()
		func set(_ change: (inout Outcome) -> Void) { lock.lock(); change(&outcome); lock.unlock() }
		var value: Outcome { lock.lock(); defer { lock.unlock() }; return outcome }
	}

	static func guestMainCalled(pid: Int32) -> Bool {
		guard let dir = LCRuntimeCheckpointDirectory(),
			  let data = FileManager.default.contents(atPath: dir.appendingPathComponent("lp-\(pid).log").path) else { return false }
		return String(decoding: data.prefix(1 << 20), as: UTF8.self).contains("\t\(pid)\tguest-main-called")
	}

	/// I1 positive control: a valid request launches. Taken from the saved
	/// reports: a normal launch that Zag Store verified on screen.
	static func validLaunchControl() -> Row {
		let opened = ZagContainerDiagnostics.recentLaunches().first { $0.result == .opened }
		return Row(id: "I1+", title: "I1 a valid request launches (positive control)", expected: "PASS",
				   verdict: opened == nil ? .notTested : .pass,
				   detail: opened.map { "\($0.app) opened \($0.startedAt)" } ?? "open PlainUIKit once, then run again")
	}

	/// Plain text for Copy: verdicts, statuses and counts only.
	static func text(_ rows: [Row]) -> String {
		var out = "Zag Store Security Lab (synthetic fixtures)\n"
		for row in rows { out += "\(row.id)\t\(row.verdict.rawValue)\t\(row.title)\texpected \(row.expected)\t\(row.detail)\n" }
		return out
	}
}

struct ZagSecurityLabButton: View {
	@State private var showing = false
	var body: some View {
		Button("Security Lab") { showing = true }
			.buttonStyle(.bordered)
			.accessibilityIdentifier("zaglab-security-lab")
			.sheet(isPresented: $showing) { ZagSecurityLabView() }
	}
}

struct ZagSecurityLabView: View {
	@Environment(\.dismiss) private var dismiss
	@State private var fixtures = ZagSecurityLab.fixturesPresent
	@State private var fixtureStatus = ""
	@State private var b3: [ZagSecurityLab.Row] = []
	@State private var b2: [ZagSecurityLab.Row] = []
	@State private var i1: [ZagSecurityLab.Row] = []
	@State private var keychainRows: [ZagSecurityLab.Row] = []
	@State private var i5: ZagSecurityLab.Row? = nil
	@State private var running = false

	var rows: [ZagSecurityLab.Row] { b3 + b2 + i1 + keychainRows + (i5.map { [$0] } ?? []) }

	var body: some View {
		NavigationView {
			List {
				Section {
					Text(fixtures ? "Synthetic fixtures are in place." : "No fixtures.").accessibilityIdentifier("zaglab-fixture-status")
					if !fixtureStatus.isEmpty { Text(fixtureStatus).font(.footnote) }
					Button(fixtures ? "Recreate Fixtures" : "Create Fixtures") {
						fixtureStatus = ZagSecurityLab.createFixtures() ? "Created." : "Some fixtures could not be created."
						fixtures = ZagSecurityLab.fixturesPresent; b3 = []; b2 = []; keychainRows = []
					}
					Button("Remove Fixtures", role: .destructive) {
						ZagSecurityLab.removeFixtures(); fixtures = false; fixtureStatus = "Removed."; b3 = []; b2 = []; keychainRows = []
					}
				} header: { Text("Fixtures (random bytes, no real credentials)") }
				Section {
					Text("Install Security Probe, open it, tap Run Checks, then come back here without opening another app.").font(.footnote)
					Button("Evaluate Probe Report") {
						let report = ZagSecurityLab.latestReport()
						b3 = ZagSecurityLabEvaluation.evaluate(report, expected: ZagSecurityLab.expected() ?? .init(manifestID: "", storeDefaultsKey: "", controlDefaultsKey: "", storeKeychainGroups: []))
						if let report,
						   report["controlRead"] != nil,
						   report["manifestID"] as? String == ZagSecurityLab.expected()?.manifestID {
							let write = report["controlWrite"] as? Int
							let read = report["controlRead"] as? Int
							let remove = report["controlDelete"] as? Int
							let match = report["controlMatches"] as? Bool == true
							let passed = write == 0 && read == 0 && remove == 0 && match

							b3.removeAll {
								$0.id == "C4" || $0.id == "F1a" || $0.id == "F1b"
							}
							b3.append(.init(id: "C4",
								title: "Guest profile synthetic password",
								expected: "PASS",
								verdict: passed ? .pass : .fail,
								detail: passed ? "Write, read, compare and delete succeeded" : "Scoped control failed"))
						}
						b2 = report.map { ZagSecurityLab.evaluateI2($0) + ZagSecurityLab.evaluateI3($0) } ?? []
					}
					.disabled(!fixtures)
					.accessibilityIdentifier("zaglab-evaluate")
					Button("Run Independent OS Keychain Test") {
						running = true
						Task {
							keychainRows = await ZagSecurityLab.runOSKeychainCheck()
							running = false
						}
					}
					.disabled(running || !fixtures)

					Button(running ? "Sending…" : "Send Malformed Launch Requests (I1)") {
						running = true
						Task { i1 = await ZagSecurityLab.runLaunchCases(); running = false }
					}
					.disabled(running)
					.accessibilityIdentifier("zaglab-run-i1")
				} header: { Text("Checks") }
				Section {
					Text("In Security Probe, open each test link. Zag Store must take no action without asking you; zagstore://apps opens Apps.").font(.footnote)
					Button("No action was taken without asking") { i5 = .init(id: "I5", title: "I5 forged and malformed URLs", expected: "no action without confirmation", verdict: .pass, detail: "recorded by the tester") }
					Button("Zag Store acted without asking", role: .destructive) { i5 = .init(id: "I5", title: "I5 forged and malformed URLs", expected: "no action without confirmation", verdict: .fail, detail: "recorded by the tester") }
				} header: { Text("URL schemes (I5)") }
				if !rows.isEmpty {
					Section("Security Lab Results") {
						ForEach(rows, id: \.id) { row in
							VStack(alignment: .leading, spacing: 2) {
								HStack {
									Text(row.verdict.rawValue).font(.caption.bold())
										.foregroundStyle(row.ok == true ? .green : row.ok == false ? .red : .orange)
									Text(row.title).font(.footnote)
								}
								Text("Expected \(row.expected). \(row.detail)").font(.caption2).foregroundStyle(.secondary)
							}
						}
					}
				}
			}
			.navigationTitle("Security Lab")
			.toolbar {
				ToolbarItem(placement: .cancellationAction) { Button("Copy") { UIPasteboard.general.string = ZagSecurityLab.text(rows) }.disabled(rows.isEmpty) }
				ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
			}
		}
		.navigationViewStyle(.stack)
	}
}
#endif
