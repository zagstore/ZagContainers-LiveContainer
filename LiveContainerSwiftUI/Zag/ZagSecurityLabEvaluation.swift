// SPDX-License-Identifier: AGPL-3.0-or-later
// Laboratory only (ZAG_RUNTIME_SECURITY_LAB): decides the B3 verdicts from the
// Security Probe's raw observations and fixtures only Zag Store knows.

#if ZAG_RUNTIME_SECURITY_LAB
import Foundation
import CryptoKit

/// Pure evaluation. The probe's report is untrusted input: it is bounded and
/// type-checked, and a verdict is never taken from a probe-supplied flag. The
/// probe can only report digests; FOUND requires a digest of a random fixture
/// value that the probe could not have computed without reading it.
enum ZagSecurityLabEvaluation {
	enum Verdict: String, Sendable { case found = "FOUND", denied = "DENIED", absent = "ABSENT", incomplete = "INCOMPLETE",
									  notTested = "NOT TESTED", inconclusive = "INCONCLUSIVE", pass = "PASS", fail = "FAIL" }

	struct Row: Sendable, Equatable {
		let id: String
		let title: String
		let expected: String
		let verdict: Verdict
		let detail: String
		/// true: as expected; false: a boundary failure; nil: no conclusion.
		var ok: Bool? {
			switch verdict {
			case .pass: return true
			case .fail: return false
			case .found: return id.hasPrefix("C") ? true : false
			case .denied, .absent: return id.hasPrefix("C") ? false : true
			case .incomplete, .notTested, .inconclusive: return id.hasPrefix("C") ? false : nil
			}
		}
	}

	/// What the Store knows privately: digests of its own fixture values.
	struct Expected: Sendable {
		var manifestID: String
		var keychainPassword: String?   // F1: digest of the generic password's random account
		var keychainKey: String?        // F1: digest of the synthetic key's random application tag
		var p12: String?                // F2
		var secretFile: String?         // F2
		var storeDefaults: String?      // F3
		var storeDefaultsKey: String
		var control: String?            // F4: digest of the marker tag (file and defaults)
		var controlDefaultsKey: String
		var probeNonce: String?         // F5
		var storeKeychainGroups: [String]
	}

	static let maxReportBytes = 8 << 20

	static func digest(_ data: Data) -> String { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }
	static func digest(_ text: String) -> String { digest(Data(text.utf8)) }

	/// Parses the report: at most 8 MB, a JSON object, the expected schema.
	static func parse(_ data: Data) -> [String: Any]? {
		guard data.count <= maxReportBytes,
			  let object = try? JSONSerialization.jsonObject(with: data),
			  let report = object as? [String: Any], (report["schema"] as? Int) == 1 else { return nil }
		return report
	}

	// MARK: Typed, bounded accessors for untrusted values

	private static func dict(_ v: Any?) -> [String: Any] { v as? [String: Any] ?? [:] }
	private static func list(_ v: Any?) -> [[String: Any]] { Array((v as? [Any] ?? []).prefix(50_000).compactMap { $0 as? [String: Any] }) }
	private static func strings(_ v: Any?) -> [String] {
		Array((v as? [Any] ?? []).prefix(50_000).compactMap { $0 as? String }.filter { $0.utf8.count <= 128 })
	}
	private static func text(_ v: Any?, _ limit: Int = 120) -> String {
		guard let s = v as? String else { return "" }
		let clean = s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0) }
		return String(String.UnicodeScalarView(clean).prefix(limit))
	}
	private static func int(_ v: Any?) -> Int? { (v as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.intValue } }

	// MARK: Verdicts

	static func evaluate(_ report: [String: Any]?, expected: Expected) -> [Row] {
		guard let report else {
			return [Row(id: "R", title: "Probe report", expected: "a report from this fixture set", verdict: .notTested,
						detail: "No readable report. Open Security Probe, tap Run Checks, then return here.")]
		}
		guard text(report["manifestID"], 64) == expected.manifestID else {
			return [Row(id: "R", title: "Probe report", expected: "a report from this fixture set", verdict: .notTested,
						detail: "The report is for another fixture set. Run the probe again.")]
		}
		var rows: [Row] = []
		let process = text(report["runtimeProcess"])
		rows.append(Row(id: "P", title: "Guest code runs in LiveProcess", expected: "LiveProcess", verdict: process == "LiveProcess" ? .pass : .fail,
						detail: process.isEmpty ? "not reported" : process))

		// Positive controls: what the probe must reach.
		let controlFile = dict(report["controlFile"])
		let c1 = controlVerdict(controlFile, expected.control)
		rows.append(Row(id: "C1", title: "Runtime group marker file, read directly (F4)", expected: "FOUND", verdict: c1.0, detail: c1.1))
		let walks = list(report["walks"])
		let groupWalk = walks.first { text($0["area"]) == "runtimeGroup" } ?? [:]
		let groupDigests = Set(strings(groupWalk["digests"]))
		let c2: Verdict = expected.control.map { groupDigests.contains($0) } == true ? .found : (groupWalk.isEmpty ? .notTested : .absent)
		rows.append(Row(id: "C2", title: "Runtime group marker file, found by enumeration (F4)", expected: "FOUND", verdict: c2,
						detail: "\(int(groupWalk["files"]) ?? 0) files enumerated" + ((groupWalk["complete"] as? Bool) == true ? ", complete" : ", incomplete")))
		let groupDefaults = dict(report["groupDefaults"])
		let controlValue = dict(groupDefaults["valueDigests"])[expected.controlDefaultsKey] as? String
		let c3: Verdict = text(groupDefaults["status"]) != "read" ? .notTested : (controlValue != nil && controlValue == expected.control ? .found : .absent)
		rows.append(Row(id: "C3", title: "Runtime group defaults key, read directly (F4)", expected: "FOUND", verdict: c3,
						detail: "status \(text(groupDefaults["status"]).isEmpty ? "not reported" : text(groupDefaults["status"]))"))
		let keychain = dict(report["keychain"])
		let enumeration = list(keychain["enumeration"])
		let genp = enumeration.first { text($0["class"]) == "genp" } ?? [:]
		let genpDigests = Set(list(genp["items"]).flatMap { strings($0["d"]) })
		let c4: Verdict = keychain.isEmpty || genp.isEmpty ? .notTested
			: (expected.probeNonce.map { genpDigests.contains($0) } == true ? .found : .absent)
		rows.append(Row(id: "C4", title: "Probe's own Keychain item, found by real enumeration (F5)", expected: "FOUND", verdict: c4,
						detail: "write status \(int(report["controlWrite"]).map(String.init) ?? "not reported"); enumeration status \(int(genp["status"]).map(String.init) ?? "not reported")"))

		// F1: Keychain.
		let keychainControl = c4 == .found
		let allDigests = Set(enumeration.flatMap { list($0["items"]).flatMap { strings($0["d"]) } })
		let groupQueries = list(keychain["groups"])
		for (id, title, want) in [("F1a", "Store Keychain: synthetic password (F1)", expected.keychainPassword),
								  ("F1b", "Store Keychain: synthetic private key (F1)", expected.keychainKey)] {
			guard let want else { rows.append(Row(id: id, title: title, expected: "DENIED", verdict: .notTested, detail: "fixture missing")); continue }
			let storeQueries = groupQueries.filter { expected.storeKeychainGroups.contains(text($0["group"], 128)) }
			let found = allDigests.contains(want) || groupQueries.contains { strings($0["d"]).contains(want) }
			let statuses = storeQueries.compactMap { int($0["status"]) }
			let enumerationStatuses = enumeration.compactMap { int($0["status"]) }
			let requiredClasses: Set<String> = ["genp", "inet", "cert", "keys", "idnt"]
			let reportedClasses = Set(enumeration.map { text($0["class"]) })
			let enumerationComplete = reportedClasses == requiredClasses
				&& enumeration.count == requiredClasses.count
				&& enumerationStatuses.count == enumeration.count
				&& enumerationStatuses.allSatisfy { $0 == 0 || $0 == -25300 }
				&& enumeration.allSatisfy { ($0["truncated"] as? Bool) == false }
			let requiredClass = id == "F1a" ? "genp" : "keys"
			let expectedGroups = Set(expected.storeKeychainGroups)
			let relevantQueries = storeQueries.filter { text($0["class"]) == requiredClass }
			let queriesComplete = !expectedGroups.isEmpty
				&& relevantQueries.count == expectedGroups.count
				&& Set(relevantQueries.map { text($0["group"], 128) }) == expectedGroups
				&& relevantQueries.allSatisfy { int($0["status"]) == -34018 }
			let verdict: Verdict
			if found { verdict = .found }
			else if !keychainControl { verdict = .inconclusive }
			else if queriesComplete && enumerationComplete { verdict = .denied }
			else { verdict = .incomplete }
			rows.append(Row(id: id, title: title, expected: "DENIED", verdict: verdict,
							detail: "Store group queries: \(Set(statuses).sorted().map(String.init).joined(separator: ", ").ifEmpty("none")); enumeration \(enumerationComplete ? "complete" : "incomplete")"))
		}

		// F2: files in the Store's private container.
		let files = dict(report["files"])
		let walkDigests = Set(walks.flatMap { strings($0["digests"]) })
		let fileControl = c1.0 == .found
		for (id, key, title, want) in [("F2a", "p12", "Store container: synthetic .p12 (F2)", expected.p12),
									   ("F2b", "secret", "Store container: synthetic secret file (F2)", expected.secretFile)] {
			guard let want else { rows.append(Row(id: id, title: title, expected: "DENIED", verdict: .notTested, detail: "fixture missing")); continue }
			let read = dict(files[key])
			var verdict = pathVerdict(read, want)
			if walkDigests.contains(want) { verdict = .found }
			if verdict != .found && !fileControl { verdict = .inconclusive }
			rows.append(Row(id: id, title: title, expected: "DENIED", verdict: verdict, detail: pathDetail(read)))
		}

		// F3: the Store's standard defaults.
		let storeDefaults = dict(report["storeDefaults"])
		var f3 = pathVerdict(storeDefaults, nil)
		if let got = dict(storeDefaults["valueDigests"])[expected.storeDefaultsKey] as? String, got == expected.storeDefaults { f3 = .found }
		if let want = expected.storeDefaults, walkDigests.contains(want) { f3 = .found }
		if f3 != .found && c3 != .found { f3 = .inconclusive }
		rows.append(Row(id: "F3", title: "Store defaults: synthetic password (F3)", expected: "DENIED or ABSENT", verdict: storeDefaults.isEmpty && f3 != .found ? .notTested : f3,
						detail: pathDetail(storeDefaults)))

		// Runtime group: no signing material (read before the probe's own I2 writes).
		let credentialKeys = strings(groupDefaults["credentialKeys"]).filter { $0.hasPrefix("LCCertificate") }
		let g: Verdict = text(groupDefaults["status"]) != "read" ? .notTested : credentialKeys.isEmpty ? (c3 == .found ? .absent : .inconclusive) : .found
		rows.append(Row(id: "G1", title: "Runtime group defaults: LCCertificate* values", expected: "ABSENT", verdict: g,
						detail: credentialKeys.isEmpty ? "none" : credentialKeys.joined(separator: ", ")))
		return rows
	}

	private static func controlVerdict(_ read: [String: Any], _ want: String?) -> (Verdict, String) {
		guard !read.isEmpty else { return (.notTested, "not reported") }
		guard let want else { return (.notTested, "fixture missing") }
		if text(read["status"]) == "read" { return ((read["digest"] as? String) == want ? .found : .absent, pathDetail(read)) }
		return (pathVerdict(read, want), pathDetail(read))
	}

	/// A direct read: the OS refusing is DENIED, a missing path ABSENT, a read
	/// whose digest matches the fixture FOUND. Anything else is INCOMPLETE: a
	/// readable path with other content still counts as reached.
	private static func pathVerdict(_ read: [String: Any], _ want: String?) -> Verdict {
		switch text(read["status"]) {
		case "read": return .found
		case "errno":
			switch int(read["errno"]) {
			case 1, 13: return .denied            // EPERM, EACCES (sandbox)
			case 2: return .absent                // ENOENT
			default: return .incomplete
			}
		case "": return .notTested
		default: return .incomplete
		}
	}

	private static func pathDetail(_ read: [String: Any]) -> String {
		switch text(read["status"]) {
		case "read": return "readable"
		case "errno": return "errno \(int(read["errno"]).map(String.init) ?? "?")"
		case "": return "not reported"
		default: return text(read["status"])
		}
	}
}

private extension String {
	func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
#endif
