// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagWorkspaceMemory.swift — Memory Management (Build 85, approved design 07)
//
//  An instrument, not a form. Each capability shows its real path, read from
//  the installed files: requested (the user's choice), granted by Apple (the
//  issued profile), signed into Zag Store, signed into the Containers
//  runtime, waiting for a refresh, or refused. Available memory is what iOS
//  reports for this process now, never the device's RAM. A comparison of
//  guest starts appears only once real starts of both kinds were measured.
//  Nothing promises a fixed increase, unlimited memory or background time.
//

import SwiftUI

public enum ZagMemoryStageState: Sendable, Equatable { case done, waiting, no, unknown, notApplicable }

public struct ZagMemoryDashboardCapability: Identifiable, Sendable {
	public let id: String
	public let title: String
	public let requested: Bool
	/// Apple's issued profile for Zag Store includes it.
	public let granted: ZagMemoryStageState
	public let storeSigned: ZagMemoryStageState
	/// Nil without an embedded runtime.
	public let runtimeSigned: ZagMemoryStageState?
	/// Apple refused the last request (within the retry delay).
	public let refused: Bool
	public init(id: String, title: String, requested: Bool, granted: ZagMemoryStageState, storeSigned: ZagMemoryStageState,
				runtimeSigned: ZagMemoryStageState?, refused: Bool) {
		self.id = id; self.title = title; self.requested = requested; self.granted = granted
		self.storeSigned = storeSigned; self.runtimeSigned = runtimeSigned; self.refused = refused
	}
}

public struct ZagMemoryDashboardEvent: Identifiable, Sendable {
	public enum Kind: Sendable { case warning, critical, closed }
	public let id: String
	public let date: Date
	public let kind: Kind
	public let name: String?
	public init(id: String, date: Date, kind: Kind, name: String?) { self.id = id; self.date = date; self.kind = kind; self.name = name }
}

public struct ZagMemoryDashboardSnapshot: Sendable {
	public var available: Int64?
	public var capabilities: [ZagMemoryDashboardCapability] = []
	public var signedApps = false
	public var with: (bytes: Int64, count: Int)?
	public var without: (bytes: Int64, count: Int)?
	public var running: [(name: String, bytes: Int64)] = []
	public var events: [ZagMemoryDashboardEvent] = []
	public var askAgainPending = false
	public var hasRefusals = false
	public init() {}
}

public struct ZagMemoryDashboardActions {
	public var setRequested: (String, Bool) -> Void
	public var setSignedApps: (Bool) -> Void
	public var askAgain: () -> Void
	public init(setRequested: @escaping (String, Bool) -> Void = { _, _ in }, setSignedApps: @escaping (Bool) -> Void = { _ in },
				askAgain: @escaping () -> Void = {}) {
		self.setRequested = setRequested; self.setSignedApps = setSignedApps; self.askAgain = askAgain
	}
}

@available(iOS 16.0, *)
public struct ZagMemoryDashboard: View {
	let snapshot: ZagMemoryDashboardSnapshot
	let actions: ZagMemoryDashboardActions
	/// The Store's localisation; English when absent.
	let text: (String) -> String
	@AppStorage("Feather.userTintColor") private var themeHex = "#3F8EF7"
	private var theme: Color { ZagWorkspaceTheme.color(hex: themeHex) }
	public init(snapshot: ZagMemoryDashboardSnapshot, actions: ZagMemoryDashboardActions, text: @escaping (String) -> String = { $0 }) {
		self.snapshot = snapshot; self.actions = actions; self.text = text
	}

	public var body: some View {
		ZagThemeReader {
			ScrollView {
				VStack(alignment: .leading, spacing: 12) {
					hero
					ForEach(snapshot.capabilities) { capability($0) }
					signedAppsPane
					if snapshot.with != nil || snapshot.without != nil || !snapshot.running.isEmpty { measured }
					if !snapshot.events.isEmpty { pressure }
					askAgain
				}
				.padding(.horizontal, 16)
				.padding(.bottom, 32)
				.frame(maxWidth: 720)
				.frame(maxWidth: .infinity)
			}
			.background(ZagWorkspaceGround())
		}
	}

	private func t(_ english: String, _ arguments: String...) -> String {
		var output = text(english)
		for (index, value) in arguments.enumerated() { output = output.replacingOccurrences(of: "{\(index)}", with: value) }
		return output
	}

	// MARK: Hero

	private var hero: some View {
		VStack(alignment: .leading, spacing: 10) {
			ZagEyebrow(text: t("Available to Zag Store now"))
			if let available = snapshot.available {
				ZagHeroNumber(text: ZagWorkspaceFormat.memory(available), size: 56)
			} else {
				Text(t("Not reported")).font(.zagRounded(.title, weight: .heavy)).foregroundStyle(.secondary)
			}
			Text(t("As iOS reports it at this moment. It changes with the device and with what else is running."))
				.font(.subheadline).foregroundStyle(.secondary)
			ZagFlow(spacing: 6) {
				ForEach(chips, id: \.0) { chip in ZagChip(text: chip.0, dot: chip.1, tint: chip.1) }
			}
			.padding(.top, 4)
		}
		.padding(18)
		.frame(maxWidth: .infinity, alignment: .leading)
		.zagPane(glow: true)
		.padding(.top, 8)
	}

	private var chips: [(String, Color)] {
		let store = snapshot.capabilities.filter { $0.storeSigned == .done }.count
		let runtimeWaiting = snapshot.capabilities.filter { $0.runtimeSigned == .waiting }.count
		let runtimeDone = snapshot.capabilities.filter { $0.runtimeSigned == .done }.count
		var result: [(String, Color)] = []
		let total = snapshot.capabilities.count
		result.append((store == total ? t("Zag Store · all signed") : store == 0 ? t("Zag Store · standard limit") : t("Zag Store · {0} of {1} signed", String(store), String(total)),
					   store > 0 ? ZagWorkspaceTheme.green : Color.secondary))
		if snapshot.capabilities.contains(where: { $0.runtimeSigned != nil }) {
			if runtimeWaiting > 0 { result.append((t("Runtime · {0} to sign", String(runtimeWaiting)), ZagWorkspaceTheme.orange)) }
			else { result.append((runtimeDone == total ? t("Runtime · all signed") : runtimeDone == 0 ? t("Runtime · standard limit") : t("Runtime · {0} of {1} signed", String(runtimeDone), String(total)),
								  runtimeDone > 0 ? ZagWorkspaceTheme.green : Color.secondary)) }
		}
		return result
	}

	// MARK: Capability path

	private func capability(_ item: ZagMemoryDashboardCapability) -> some View {
		var stages: [(String, ZagMemoryStageState)] = [
			(t("Requested"), item.requested ? .done : .no),
			(item.refused ? t("Refused by Apple") : t("Granted by Apple"), item.refused && item.granted != .done ? .no : item.granted),
			(t("Zag Store signed"), item.storeSigned)]
		if let runtime = item.runtimeSigned {
			stages.append((runtime == .waiting ? t("Runtime: next refresh") : t("Runtime signed"), runtime))
		}
		return VStack(alignment: .leading, spacing: 14) {
			Toggle(isOn: Binding(get: { item.requested }, set: { actions.setRequested(item.id, $0) })) {
				VStack(alignment: .leading, spacing: 2) {
					Text(t(item.title)).font(.zagRounded(.headline))
					Text(t("Requested at each Apple ID signing")).font(.caption).foregroundStyle(.secondary)
				}
			}
			.tint(theme)
			HStack(alignment: .top, spacing: 4) {
				ForEach(Array(stages.enumerated()), id: \.offset) { _, stage in
					VStack(alignment: .leading, spacing: 6) {
						Capsule().fill(color(stage.1)).frame(height: 4)
						Text(stage.0).font(.caption2.weight(.medium))
							.foregroundStyle(stage.1 == .waiting ? ZagWorkspaceTheme.orange : stage.1 == .no && item.refused ? ZagWorkspaceTheme.red : .secondary)
							.lineLimit(2).fixedSize(horizontal: false, vertical: true)
					}
					.frame(maxWidth: .infinity, alignment: .leading)
				}
			}
			.accessibilityElement(children: .ignore)
			.accessibilityLabel(Text(stages.map { $0.0 + ": " + stateWord($0.1) }.joined(separator: ", ")))
			summary(item)
		}
		.padding(16)
		.zagPane(radius: 24)
	}

	private func color(_ state: ZagMemoryStageState) -> Color {
		switch state {
		case .done: return ZagWorkspaceTheme.green
		case .waiting: return ZagWorkspaceTheme.orange.opacity(0.7)
		case .no, .notApplicable: return Color.primary.opacity(0.12)
		case .unknown: return Color.primary.opacity(0.25)
		}
	}

	private func stateWord(_ state: ZagMemoryStageState) -> String {
		switch state {
		case .done: return t("yes")
		case .waiting: return t("waiting for a refresh")
		case .no, .notApplicable: return t("no")
		case .unknown: return t("unknown")
		}
	}

	@ViewBuilder private func summary(_ item: ZagMemoryDashboardCapability) -> some View {
		let runtimeDone = item.runtimeSigned.map { $0 == .done } ?? true
		if item.storeSigned == .done && runtimeDone {
			Label(item.runtimeSigned == nil ? t("Active for Zag Store") : t("Active for Zag Store and its guests"), systemImage: "checkmark")
				.font(.footnote.weight(.medium)).foregroundStyle(ZagWorkspaceTheme.green)
		} else if item.granted == .done {
			Text(t("The profile allows it. Refresh Zag Store with Zag Loader, or install its next update, to sign it in."))
				.font(.footnote).foregroundStyle(.secondary)
		} else if item.refused {
			Text(t("Apple refused this capability for your team. Zag Store is signed without it and works as before."))
				.font(.footnote).foregroundStyle(.secondary)
		} else if item.requested {
			Text(t("Requested. Apple’s answer arrives with the next Apple ID signing or refresh."))
				.font(.footnote).foregroundStyle(.secondary)
		} else if item.storeSigned == .unknown {
			Text(t("The signature could not be read on this device.")).font(.footnote).foregroundStyle(.secondary)
		} else {
			Text(t("Not requested. iOS applies the standard limit.")).font(.footnote).foregroundStyle(.secondary)
		}
	}

	private var signedAppsPane: some View {
		Toggle(isOn: Binding(get: { snapshot.signedApps }, set: actions.setSignedApps)) {
			VStack(alignment: .leading, spacing: 2) {
				Text(t("Also for Apps That Request Them")).font(.subheadline.weight(.semibold))
				Text(t("Apps you sign with an Apple ID can keep the memory entitlements they already request."))
					.font(.caption).foregroundStyle(.secondary)
			}
		}
		.tint(theme)
		.padding(.horizontal, 16).padding(.vertical, 14)
		.zagPane(radius: 22)
	}

	// MARK: Measured

	private var measured: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text(t("Guest starts, measured")).font(.zagRounded(.headline)).accessibilityAddTraits(.isHeader)
			if let with = snapshot.with, let without = snapshot.without {
				let top = Double(max(with.bytes, without.bytes))
				bar(t(without.count == 1 ? "Without increased limit · 1 start" : "Without increased limit · {0} starts", String(without.count)),
					without.bytes, fraction: Double(without.bytes) / top, color: Color.secondary)
				bar(t(with.count == 1 ? "With increased limit · 1 start" : "With increased limit · {0} starts", String(with.count)),
					with.bytes, fraction: Double(with.bytes) / top, color: theme)
				Text(t("Medians of real guest starts on this device, measured before each app runs. Not a fixed increase."))
					.font(.caption).foregroundStyle(.secondary)
			} else {
				let only = snapshot.with ?? snapshot.without
				if let only {
					Text(t(only.count == 1 ? "1 start measured so far: {0} available at start (median)." : "{1} starts measured so far: {0} available at start (median).",
						   ZagWorkspaceFormat.memory(only.bytes), String(only.count)))
						.font(.footnote).foregroundStyle(.secondary)
				}
				Text(t("A comparison appears once guests have started both with and without the increased limit."))
					.font(.caption).foregroundStyle(.secondary)
			}
			if !snapshot.running.isEmpty {
				Divider()
				ForEach(Array(snapshot.running.enumerated()), id: \.offset) { _, item in
					HStack {
						Text(item.name).font(.subheadline)
						Spacer()
						Text(t("{0} at start", ZagWorkspaceFormat.memory(item.bytes))).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
					}
					.frame(minHeight: 32)
				}
			}
		}
		.padding(16)
		.zagPane(radius: 24)
	}

	private func bar(_ title: String, _ bytes: Int64, fraction: Double, color: Color) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack {
				Text(title).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
				Spacer()
				Text(ZagWorkspaceFormat.memory(bytes)).font(.footnote.weight(.semibold)).monospacedDigit()
			}
			ZagBar(fraction: fraction, color: color, height: 10)
		}
		.accessibilityElement(children: .combine)
	}

	// MARK: Pressure

	private var pressure: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text(t("Memory pressure")).font(.zagRounded(.headline)).accessibilityAddTraits(.isHeader)
			ForEach(snapshot.events.reversed()) { event in
				HStack(alignment: .top, spacing: 12) {
					Text(event.date.formatted(date: .omitted, time: .shortened)).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
						.frame(width: 52, alignment: .leading)
					VStack(alignment: .leading, spacing: 2) {
						switch event.kind {
						case .critical:
							Text(t("Critical, reported by iOS")).font(.subheadline.weight(.semibold)).foregroundStyle(ZagWorkspaceTheme.orange)
							Text(t("A further app couldn’t open alongside the running ones for 90 seconds.")).font(.caption).foregroundStyle(.secondary)
						case .warning:
							Text(t("Warning, reported by iOS")).font(.subheadline.weight(.semibold))
						case .closed:
							Text(t("{0} was closed by iOS", event.name ?? "")).font(.subheadline.weight(.semibold))
							Text(t("Its profile data is kept.")).font(.caption).foregroundStyle(.secondary)
						}
					}
				}
				.accessibilityElement(children: .combine)
			}
		}
		.padding(16)
		.frame(maxWidth: .infinity, alignment: .leading)
		.zagPane(radius: 24)
	}

	private var askAgain: some View {
		VStack(spacing: 6) {
			Button(snapshot.askAgainPending ? t("Will Ask Again at the Next Refresh") : t("Ask Apple Again"), action: actions.askAgain)
				.buttonStyle(ZagWorkspaceButtonStyle(kind: .plain, fill: true))
				.disabled(snapshot.askAgainPending || !snapshot.hasRefusals)
			Text(t("After Apple refuses a capability, Zag Store waits a day before asking again."))
				.font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
		}
		.padding(.top, 8)
	}
}
