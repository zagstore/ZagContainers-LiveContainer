// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagWorkspaceRunning.swift — running-app overview (Build 85, design 04)
//
//  Every session with its real state (running, minimized, starting), the
//  session limit, the low-memory pause when iOS reported pressure, and
//  per-session Bring to Front, Minimize and Close, plus Close All. Previews
//  are drawn from the app's colour and icon, never from guest screenshots.
//

import SwiftUI

@available(iOS 16.0, *)
struct ZagRunningActions {
	var bringToFront: (String) -> Void = { _ in }
	var minimize: (String) -> Void = { _ in }
	var close: (String) -> Void = { _ in }
	var closeAll: () -> Void = {}
	var done: () -> Void = {}
}

@available(iOS 16.0, *)
struct ZagRunningOverview: View {
	let sessions: [ZagWorkspaceSession]
	let sessionLimit: Int
	let experimental: Bool
	/// Seconds since iOS reported critical memory pressure, while the
	/// additional-session pause is in force; nil otherwise.
	let lowMemorySince: TimeInterval?
	let actions: ZagRunningActions
	@Environment(\.zagTheme) private var theme
	@Environment(\.horizontalSizeClass) private var sizeClass

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 12) {
				header
				meter
				if let since = lowMemorySince { lowMemory(since) }
				if sessions.isEmpty {
					Text(ZagRuntimeTextBridge.text("No apps are running."))
						.font(.subheadline).foregroundStyle(.secondary)
						.frame(maxWidth: .infinity).padding(.vertical, 32)
				}
				LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .regular ? 320 : 280), spacing: 12)], spacing: 12) {
					ForEach(sessions) { card($0) }
				}
				if sessions.count > 1 {
					Button(ZagRuntimeTextBridge.text("Close All"), role: .destructive, action: actions.closeAll)
						.buttonStyle(ZagWorkspaceButtonStyle(kind: .danger, fill: true))
				}
			}
			.padding(16)
			.frame(maxWidth: 760)
			.frame(maxWidth: .infinity)
		}
		.background(ZagWorkspaceGround())
	}

	private var header: some View {
		HStack(spacing: 10) {
			Text(ZagRuntimeTextBridge.text("Running")).font(.zagRounded(.title, weight: .heavy)).accessibilityAddTraits(.isHeader)
			if experimental { ZagChip(text: ZagRuntimeTextBridge.text("Experimental"), tint: ZagWorkspaceTheme.orange) }
			Spacer()
			Button(ZagRuntimeTextBridge.text("Done"), action: actions.done)
				.buttonStyle(ZagWorkspaceButtonStyle(kind: .plain, compact: true))
		}
		.padding(.top, 8)
	}

	private var meter: some View {
		VStack(alignment: .leading, spacing: 8) {
			HStack(alignment: .firstTextBaseline) {
				Text(ZagRuntimeTextBridge.text("{0} of {1} sessions", String(sessions.count), String(sessionLimit)))
					.font(.subheadline.weight(.semibold))
				Spacer()
				Text(ZagRuntimeTextBridge.text("Limit for this build")).font(.caption).foregroundStyle(.secondary)
			}
			ZagSegmentMeter(total: sessionLimit, filled: sessions.map { state in
				state.state == .running ? ZagWorkspaceTheme.green : state.state == .minimized ? Color.secondary.opacity(0.6) : theme
			}, height: 8)
			HStack(spacing: 14) {
				legend(ZagWorkspaceTheme.green, "Running")
				legend(Color.secondary.opacity(0.6), "Minimized")
				legend(theme, "Starting", dashed: true)
			}
			.font(.caption.weight(.medium)).foregroundStyle(.secondary)
		}
		.padding(.horizontal, 14).padding(.vertical, 12)
		.zagPane(radius: 20)
		.accessibilityElement(children: .combine)
	}

	private func legend(_ color: Color, _ title: String, dashed: Bool = false) -> some View {
		HStack(spacing: 5) { ZagDot(color: color, dashed: dashed); Text(ZagRuntimeTextBridge.text(title)) }
	}

	private func lowMemory(_ since: TimeInterval) -> some View {
		HStack(alignment: .top, spacing: 10) {
			Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(ZagWorkspaceTheme.orange)
			Text(since < 60
				 ? ZagRuntimeTextBridge.text("iOS reported low memory moments ago. New apps can’t open alongside these for about a minute.")
				 : ZagRuntimeTextBridge.text("iOS reported low memory a minute ago. New apps can’t open alongside these for a few more seconds."))
				.font(.footnote.weight(.medium))
		}
		.padding(12)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(ZagWorkspaceTheme.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
	}

	private func card(_ session: ZagWorkspaceSession) -> some View {
		VStack(alignment: .leading, spacing: 10) {
			ZagSessionPreview(session: session, height: 120)
			HStack(spacing: 10) {
				session.icon.frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
				VStack(alignment: .leading, spacing: 2) {
					Text([session.appName, session.profileName].compactMap { $0 }.joined(separator: " · "))
						.font(.subheadline.weight(.semibold)).lineLimit(1)
					if let memory = session.startMemory {
						Text(ZagRuntimeTextBridge.text("Started with {0} available", ZagWorkspaceFormat.memory(memory)))
							.font(.caption).monospacedDigit().foregroundStyle(.secondary)
					} else if session.state == .starting {
						Text(ZagRuntimeTextBridge.text("Starting…")).font(.caption).foregroundStyle(.secondary)
					}
				}
			}
			HStack(spacing: 8) {
				switch session.state {
				case .running:
					Button(ZagRuntimeTextBridge.text("Bring to Front")) { actions.bringToFront(session.id) }
						.buttonStyle(ZagWorkspaceButtonStyle(kind: .primary, compact: true, fill: true))
					iconButton("minus", ZagRuntimeTextBridge.text("Minimize {0}", session.appName), .plain) { actions.minimize(session.id) }
				case .minimized:
					Button(ZagRuntimeTextBridge.text("Restore")) { actions.bringToFront(session.id) }
						.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, compact: true, fill: true))
				case .starting:
					Text(ZagRuntimeTextBridge.text("Opens when ready")).font(.footnote).foregroundStyle(.secondary)
						.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
				}
				iconButton("xmark", ZagRuntimeTextBridge.text("Close {0}", session.appName), .danger) { actions.close(session.id) }
			}
		}
		.padding(12)
		.zagPane(radius: 24)
	}

	private func iconButton(_ symbol: String, _ label: String, _ kind: ZagWorkspaceButtonKind, action: @escaping () -> Void) -> some View {
		Button(action: action) { Image(systemName: symbol).font(.body.weight(.bold)).frame(width: 20) }
			.buttonStyle(ZagWorkspaceButtonStyle(kind: kind, compact: true))
			.accessibilityLabel(Text(label))
	}
}
