// SPDX-License-Identifier: AGPL-3.0-or-later
// Launch reports for Zag Store's Settings › Diagnostics › Container Diagnostics.

import Foundation

/// What Zag Store shows about recent Containers launches. Production shows a
/// plain summary per launch; the full report (stage timeline, pids) is only
/// copied with Copy Diagnostic. Reports never include credentials.
public enum ZagContainerDiagnostics {
	public struct Launch: Identifiable, Sendable {
		public enum Result: Sendable { case opened, failed, incomplete, inProgress }
		public enum Check: Sendable { case yes, no, notChecked }
		public let id: String
		public let app: String
		public let startedAt: String
		public let result: Result
		/// Stage 1: the app started in its own process (reported by that process).
		public let started: Check
		/// Stage 2: Zag Store verified its window is on screen and not covered.
		public let shown: Check
		/// Stage 3: confirmed visible and responding by a person (laboratory builds).
		public let confirmed: Check
		/// The complete report, for Copy Diagnostic.
		public let report: String
	}

	static let maxReportBytes = 262_144
	static let maxReports = 30

#if ZAG_RUNTIME_SECURITY_LAB || ZAG_RUNTIME_LAB_LEGACY_IMPORT
	/// Laboratory builds only: stage names in the launch window, the
	/// presentation-check alert and Files-visible reports.
	public static func enableLaboratoryPresentation() {
		LCLaunchDiagnostics.setLaboratoryPresentation(true)
	}
#endif

	/// Saved launches, newest first, at most 30, each read with a size limit.
	public static func recentLaunches() -> [Launch] {
		guard let dir = LCLaunchDiagnostics.reportsDirectory() else { return [] }
		let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
			.filter { $0.hasPrefix("launch-") && $0.hasSuffix(".txt") }
			.sorted(by: >)
			.prefix(maxReports)
		return names.compactMap { name in
			let url = dir.appendingPathComponent(name)
			guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxReportBytes,
				  let data = try? Data(contentsOf: url) else { return nil }
			return parse(id: name, report: String(decoding: data, as: UTF8.self))
		}
	}

	/// The report of the launch in progress or the last one this session.
	public static var currentReport: String { LCLaunchDiagnostics.currentReport() }

	static func parse(id: String, report: String) -> Launch {
		var fields: [String: String] = [:]
		for line in report.split(separator: "\n", omittingEmptySubsequences: false).prefix(16) {
			guard let colon = line.firstIndex(of: ":") else { continue }
			// "1. Guest initialised (…): yes" is stored under "1.".
			let stage = ["1.", "2.", "3."].first { line.hasPrefix($0) }
			let key = stage ?? String(line[..<colon])
			guard ["Guest", "Started", "Outcome", "1.", "2.", "3."].contains(key), fields[key] == nil else { continue }
			fields[key] = String(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).prefix(300))
		}
		let outcome = fields["Outcome"] ?? ""
		let result: Launch.Result
		if outcome.hasPrefix("presented") || outcome.hasPrefix("confirmed") { result = .opened }
		else if outcome.hasPrefix("failed") || outcome.hasPrefix("inconsistent") { result = .failed }
		else if outcome.hasPrefix("incomplete") { result = .incomplete }
		else { result = .inProgress }
		// "2026-12-20T10:00:00Z (3.0s ago)" → the timestamp only.
		let startedAt = fields["Started"].map { String($0.split(separator: " ").first ?? "") } ?? ""
		func check(_ value: String?) -> Launch.Check {
			guard let value else { return .notChecked }
			if value == "yes" || value.hasPrefix("yes") { return .yes }
			if value == "no" || value.hasPrefix("no ") || value.hasPrefix("no —") { return .no }
			return .notChecked
		}
		let visual = fields["3."]
		return Launch(id: id, app: fields["Guest"] ?? "", startedAt: startedAt, result: result,
					  started: check(fields["1."]), shown: check(fields["2."]),
					  confirmed: visual.map { $0.hasPrefix("visible") ? .yes : $0.hasPrefix("not visible") ? .no : .notChecked } ?? .notChecked,
					  report: report)
	}
}
