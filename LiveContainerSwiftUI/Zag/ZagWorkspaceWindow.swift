// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagWorkspaceWindow.swift — window controls and dock (Build 85, designs
//  05a, 05b, 06a and 06b)
//
//  Pure SwiftUI parts hosted by the UIKit window controller and the dock
//  manager: the window's app chip, the collapsed full-screen pill, the
//  options panel, the snap hint, the recovery panel and the dock rail.
//  Glass: native on iOS 26, material before, opaque with Reduce Transparency.
//

import SwiftUI

/// A session another window can switch to.
@available(iOS 16.0, *)
struct ZagWindowTarget: Identifiable {
	let id: String
	let name: String
	let detail: String
	let icon: AnyView
}

// MARK: Window tools (Build 88)

/// The right-hand group of a window's bar (and of the full-screen pill): the
/// guest's own icon, which switches to another running session or opens the
/// running overview, and Zag Store's signature-Z sliders, which open the
/// layout and scale panel directly. No name, no chevrons; the host gives the
/// group its single glass capsule.
@available(iOS 16.0, *)
struct ZagWindowTools: View {
	let name: String
	let profile: String?
	let icon: AnyView
	let targets: [ZagWindowTarget]
	var switchTo: (String) -> Void = { _ in }
	var overview: () -> Void = {}
	var options: () -> Void = {}

	var body: some View {
		HStack(spacing: 0) {
			Menu {
				if targets.isEmpty {
					Text(ZagRuntimeTextBridge.text("No other apps are running"))
				} else {
					Section(ZagRuntimeTextBridge.text("Switch to")) {
						ForEach(targets) { target in
							Button { switchTo(target.id) } label: { Text(target.name + " · " + target.detail) }
						}
					}
				}
				Button { overview() } label: { Label(ZagRuntimeTextBridge.text("Running Apps"), systemImage: "square.grid.2x2") }
			} label: {
				icon.frame(width: 28, height: 28)
					.clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
					.frame(width: 44, height: 44)
					.contentShape(Rectangle())
			}
			.accessibilityLabel(Text(profile.map { ZagRuntimeTextBridge.text("{0}, {1} profile. Switch app", name, $0) }
									 ?? ZagRuntimeTextBridge.text("{0}. Switch app", name)))
			Button(action: options) {
				ZagSymbol.image("zag.sliders", pointSize: 17, weight: .semibold)
					.foregroundStyle(.primary)
					.frame(width: 44, height: 44)
					.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Window Options")))
		}
		.tint(Color.primary)
		.padding(.horizontal, 2)
	}
}

// MARK: Traffic lights (Build 88)

/// Close, Minimise and Maximise/Restore as standalone circles (no panel
/// behind them): the same design as the window bar's UIKit buttons, used by
/// the full-screen pill. 26 pt of colour in a 44 pt touch target; the symbol
/// is always shown, in dark ink, so colour is never the only cue.
@available(iOS 16.0, *)
struct ZagTrafficLights: View {
	var maximized = false
	var close: () -> Void = {}
	var minimize: () -> Void = {}
	var maximize: () -> Void = {}
	var body: some View {
		HStack(spacing: 0) {
			light(Color(uiColor: .systemRed), "xmark", ZagRuntimeTextBridge.text("Close"), close)
			light(Color(uiColor: .systemYellow), "minus", ZagRuntimeTextBridge.text("Minimize"), minimize)
			light(Color(uiColor: .systemGreen), maximized ? "square.on.square" : "plus",
				  ZagRuntimeTextBridge.text(maximized ? "Restore Window" : "Full Screen"), maximize)
		}
	}
	private func light(_ color: Color, _ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Circle().fill(color)
				.overlay(Circle().strokeBorder(Color.black.opacity(0.22), lineWidth: 0.5))
				.overlay(Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(Color.black.opacity(0.72)))
				.frame(width: 26, height: 26)
				.shadow(color: .black.opacity(0.2), radius: 3, y: 1)
				.frame(width: 44, height: 44)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.accessibilityLabel(Text(label))
	}
}

// MARK: Collapsed pill (05b, Build 88)

/// A maximized window's controls, which never hide: the traffic lights
/// (standalone) beside the tools group in its glass capsule.
@available(iOS 16.0, *)
struct ZagWindowPill: View {
	let name: String
	let icon: AnyView
	var profile: String? = nil
	var targets: [ZagWindowTarget] = []
	var switchTo: (String) -> Void = { _ in }
	var overview: () -> Void = {}
	var action: () -> Void = {}
	var close: () -> Void = {}
	var minimize: () -> Void = {}
	var restore: () -> Void = {}
	var body: some View {
		HStack(spacing: 12) {
			ZagTrafficLights(maximized: true, close: close, minimize: minimize, maximize: restore)
			ZagWindowTools(name: name, profile: profile, icon: icon, targets: targets,
						   switchTo: switchTo, overview: overview, options: action)
				.frame(height: 44)
				.zagGlass(Capsule())
				.shadow(color: .black.opacity(0.18), radius: 10, y: 4)
		}
		.accessibilityElement(children: .contain)
		.accessibilityLabel(Text(ZagRuntimeTextBridge.text("{0} window controls", name)))
	}
}

// MARK: Options panel (05b)

@available(iOS 16.0, *)
struct ZagWindowOptions: View {
	/// 0 full, 1 compact, 2 top/left, 3 bottom/right; nil when free-form.
	let layout: Int?
	let wide: Bool
	let scale: Double
	var applyLayout: (Int) -> Void = { _ in }
	var setScale: (Double) -> Void = { _ in }
	/// Picture in Picture: nil when this device doesn't support it.
	var pip: PiPState? = nil
	var togglePiP: () -> Void = {}
	@Environment(\.zagTheme) private var theme

	struct PiPState {
		var active: Bool
		/// Another window shown in Picture in Picture now.
		var otherWindow: String?
		var running: Bool
	}

	static let scales: [Double] = [0.5, 0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0]

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			ZagEyebrow(text: ZagRuntimeTextBridge.text("Layout"))
			HStack(spacing: 8) {
				layoutButton(0, "full", ZagRuntimeTextBridge.text("Full"))
				layoutButton(1, "compact", ZagRuntimeTextBridge.text("Compact"))
				layoutButton(2, wide ? "left" : "top", ZagRuntimeTextBridge.text(wide ? "Left" : "Top"))
				layoutButton(3, wide ? "right" : "bottom", ZagRuntimeTextBridge.text(wide ? "Right" : "Bottom"))
			}
			Divider()
			HStack {
				Text(ZagRuntimeTextBridge.text("Content Scale")).font(.subheadline.weight(.medium))
				Spacer()
				HStack(spacing: 0) {
					stepButton("minus", ZagRuntimeTextBridge.text("Smaller"), enabled: scale > Self.scales.first! + 0.001) {
						setScale(Self.scales.last { $0 < scale - 0.001 } ?? scale)
					}
					Text((scale * 100).formatted(.number.precision(.fractionLength(0))) + "%")
						.font(.subheadline.weight(.semibold)).monospacedDigit().frame(width: 56)
					stepButton("plus", ZagRuntimeTextBridge.text("Larger"), enabled: scale < Self.scales.last! - 0.001) {
						setScale(Self.scales.first { $0 > scale + 0.001 } ?? scale)
					}
				}
				.background(Color.primary.opacity(0.08), in: Capsule())
				.accessibilityElement(children: .contain)
				.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Content Scale")))
			}
			if let pip {
				Divider()
				pipRow(pip)
			}
		}
		.padding(18)
		.frame(maxWidth: 400)
		.zagGlass(RoundedRectangle(cornerRadius: 28, style: .continuous))
		.shadow(color: .black.opacity(0.25), radius: 24, y: 10)
	}

	private func layoutButton(_ index: Int, _ glyph: String, _ title: String) -> some View {
		let selected = layout == index
		return Button { applyLayout(index) } label: {
			VStack(spacing: 6) {
				ZagWindowGlyph(mode: glyph == "left" ? "top" : glyph == "right" ? "bottom" : glyph, selected: selected, width: 56)
					.rotationEffect(.degrees(glyph == "left" || glyph == "right" ? -90 : 0))
					.frame(width: 56, height: 80)
				Text(title).font(.caption.weight(.semibold)).foregroundStyle(selected ? theme : .secondary)
			}
			.frame(maxWidth: .infinity)
		}
		.buttonStyle(.plain)
		.accessibilityLabel(Text(title))
		.accessibilityAddTraits(selected ? .isSelected : [])
	}

	private func pipRow(_ pip: PiPState) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			Button(action: togglePiP) {
				Label(ZagRuntimeTextBridge.text(pip.active ? "Stop Picture in Picture" : "Picture in Picture"),
					  systemImage: pip.active ? "pip.exit" : "pip.enter")
					.font(.subheadline.weight(.semibold))
					.frame(maxWidth: .infinity, alignment: .leading)
					.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.foregroundStyle(theme)
			.disabled(!pip.running && !pip.active)
			.accessibilityIdentifier("zag-window-pip")
			Text(caption(pip)).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
		}
	}

	private func caption(_ pip: PiPState) -> String {
		if let other = pip.otherWindow, !pip.active {
			return ZagRuntimeTextBridge.text("{0} is in Picture in Picture now. Starting it here replaces it.", other)
		}
		return ZagRuntimeTextBridge.text("Keeps this app visible over other apps after you leave Zag Store. Picture in Picture only shows the app; to use it, return to Zag Store.")
	}

	private func stepButton(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
		Button(action: action) { Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 44, height: 36) }
			.buttonStyle(.plain)
			.disabled(!enabled)
			.opacity(enabled ? 1 : 0.35)
			.accessibilityLabel(Text(label))
	}
}

// MARK: Snap hint (05a)

@available(iOS 16.0, *)
struct ZagSnapHint: View {
	let text: String
	@Environment(\.zagTheme) private var theme
	var body: some View {
		RoundedRectangle(cornerRadius: 22, style: .continuous)
			.fill(theme.opacity(0.16))
			.overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(theme.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [8, 6])))
			.overlay(alignment: .center) {
				Text(text).font(.footnote.weight(.semibold)).padding(.horizontal, 12).frame(height: 32).zagGlass(Capsule())
			}
			.allowsHitTesting(false)
			.accessibilityHidden(true)
	}
}

// MARK: Recovery (iOS ended the guest)

@available(iOS 16.0, *)
struct ZagWindowRecovery: View {
	let name: String
	var reopen: (() -> Void)? = nil
	var close: () -> Void = {}
	var body: some View {
		VStack(spacing: 12) {
			Image(systemName: "exclamationmark.arrow.triangle.2.circlepath").font(.system(size: 34, weight: .semibold)).foregroundStyle(ZagWorkspaceTheme.orange)
			Text(ZagRuntimeTextBridge.text("{0} was closed by iOS", name)).font(.zagRounded(.title3)).multilineTextAlignment(.center)
			Text(ZagRuntimeTextBridge.text("Its profile data is kept. Anything not yet saved inside the app may be lost."))
				.font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
			HStack(spacing: 8) {
				if let reopen {
					Button(ZagRuntimeTextBridge.text("Reopen"), action: reopen).buttonStyle(ZagWorkspaceButtonStyle(kind: .primary, compact: true))
				}
				Button(ZagRuntimeTextBridge.text("Close Window"), action: close).buttonStyle(ZagWorkspaceButtonStyle(kind: .plain, compact: true))
			}
		}
		.padding(24)
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.background(Color(uiColor: .systemBackground))
	}
}

// MARK: Dock rail (06a, 06b)

@available(iOS 16.0, *)
struct ZagDockItem: Identifiable {
	let id: String
	let name: String
	let profile: String?
	let profileKey: String
	let state: ZagWorkspaceSession.State
	let icon: AnyView
}

@available(iOS 16.0, *)
enum ZagDockMetrics {
	static let railWidth: CGFloat = 70
	static let tabWidth: CGFloat = 30
	static let tabHeight: CGFloat = 84
	static func railHeight(count: Int) -> CGFloat { 10 + 28 + CGFloat(count) * 64 + 9 + 44 + 12 }
}

@available(iOS 16.0, *)
struct ZagDockRail: View {
	let items: [ZagDockItem]
	var collapsed = false
	var onRight = true
	var select: (String) -> Void = { _ in }
	var toggle: () -> Void = {}
	var overview: () -> Void = {}
	@State private var labelled: String?
	@Environment(\.zagTheme) private var theme

	var body: some View {
		if collapsed { tab } else { rail }
	}

	private var tab: some View {
		Button(action: toggle) {
			VStack(spacing: 6) {
				Image(systemName: onRight ? "chevron.left" : "chevron.right").font(.system(size: 10, weight: .heavy))
				Text(items.count.formatted()).font(.system(size: 14, weight: .heavy, design: .rounded)).monospacedDigit()
				ZagDot(color: items.contains { $0.state == .running } ? ZagWorkspaceTheme.green : Color.secondary, size: 6)
			}
			.foregroundStyle(.primary)
			.frame(width: ZagDockMetrics.tabWidth, height: ZagDockMetrics.tabHeight)
			.zagGlass(UnevenRoundedRectangleCompat(onRight: onRight, radius: 15))
		}
		.buttonStyle(.plain)
		.accessibilityLabel(Text(items.count == 1 ? ZagRuntimeTextBridge.text("Show dock, 1 app running")
								 : ZagRuntimeTextBridge.text("Show dock, {0} apps running", String(items.count))))
	}

	private var rail: some View {
		VStack(spacing: 10) {
			Button(action: toggle) {
				Image(systemName: onRight ? "chevron.right" : "chevron.left").font(.system(size: 13, weight: .heavy)).foregroundStyle(.secondary)
					.frame(width: 44, height: 28).contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Collapse dock")))
			ForEach(items) { item in icon(item) }
			Capsule().fill(Color.primary.opacity(0.18)).frame(width: 34, height: 0.75).padding(.vertical, 4).accessibilityHidden(true)
			Button(action: overview) {
				Image(systemName: "square.grid.2x2").font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary)
					.frame(width: 44, height: 44).background(Color.primary.opacity(0.08), in: Circle())
			}
			.buttonStyle(.plain)
			.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Running overview")))
		}
		.padding(.top, 10).padding(.bottom, 12)
		.frame(width: ZagDockMetrics.railWidth)
		.zagGlass(RoundedRectangle(cornerRadius: 35, style: .continuous))
	}

	private func icon(_ item: ZagDockItem) -> some View {
		Button { select(item.id) } label: {
			ZStack {
				item.icon
					.frame(width: 46, height: 46)
					.clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
					.opacity(item.state == .minimized ? 0.55 : 1)
				if item.state == .running {
					RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme, lineWidth: 2.5).frame(width: 54, height: 54)
				} else if item.state == .starting {
					RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme, style: StrokeStyle(lineWidth: 2, dash: [5, 4])).frame(width: 54, height: 54)
					ProgressView().controlSize(.small).tint(.white)
				}
			}
			.frame(width: 54, height: 54)
			.overlay(alignment: .bottomTrailing) {
				if let profile = item.profile {
					ZagMonogram(name: profile, key: item.profileKey, size: 20)
						.overlay(Circle().strokeBorder(Color(uiColor: .systemBackground), lineWidth: 2))
						.offset(x: 5, y: 5)
				}
			}
			.overlay(alignment: .bottom) {
				if item.state == .minimized { ZagDot(color: Color.secondary, size: 6).offset(y: 8) }
			}
		}
		.buttonStyle(.plain)
		.simultaneousGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in labelled = item.id })
		.popover(isPresented: Binding(get: { labelled == item.id }, set: { if !$0 { labelled = nil } })) {
			HStack(spacing: 6) {
				ZagDot(color: ZagSessionPreview.color(item.state))
				Text([item.name, item.profile].compactMap { $0 }.joined(separator: " · ")).font(.footnote.weight(.semibold))
			}
			.padding(.horizontal, 12).padding(.vertical, 8)
			.modifier(ZagCompactPopover())
		}
		.accessibilityLabel(Text([item.name, item.profile, ZagSessionPreview.stateText(
			ZagWorkspaceSession(id: "", appID: "", appName: "", profileName: nil, state: item.state, startMemory: nil, tint: .clear, icon: AnyView(EmptyView())))]
			.compactMap { $0 }.joined(separator: ", ")))
		.accessibilityHint(Text(ZagRuntimeTextBridge.text(item.state == .minimized ? "Restores the window" : "Brings the window to the front")))
	}
}

/// Rounded only on the side away from the screen edge (iOS 16 compatible).
@available(iOS 16.0, *)
struct UnevenRoundedRectangleCompat: Shape {
	let onRight: Bool
	let radius: CGFloat
	func path(in rect: CGRect) -> Path {
		let r = min(radius, rect.width, rect.height / 2)
		var path = Path()
		if onRight {
			path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
			path.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY))
			path.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(180), clockwise: true)
			path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - r))
			path.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
			path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
		} else {
			path.move(to: CGPoint(x: rect.minX, y: rect.minY))
			path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
			path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
			path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
			path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
			path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
		}
		path.closeSubpath()
		return path
	}
}

@available(iOS 16.0, *)
private struct ZagCompactPopover: ViewModifier {
	func body(content: Content) -> some View {
		if #available(iOS 16.4, *) { content.presentationCompactAdaptation(.popover) } else { content }
	}
}
