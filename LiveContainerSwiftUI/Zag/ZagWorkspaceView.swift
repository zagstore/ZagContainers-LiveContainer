// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagWorkspaceView.swift — the Containers page (Build 85, approved design 01)
//
//  A workspace, not a list: the workspace hero, live session cards, updates,
//  the library as an icon grid with Favorites and Recent filters, and the
//  Ready to Install shelf. The view only draws a snapshot of real state and
//  calls actions; ZagContainersView builds the snapshot from the runtime's
//  inventory and keeps every check (admission, review, confirmation).
//  Nothing here is estimated: a value that is not known is not shown.
//

import SwiftUI

// MARK: Snapshot

@available(iOS 16.0, *)
struct ZagWorkspaceApp: Identifiable {
	let id: String
	let name: String
	let profileCount: Int
	let size: Int64?
	let favorite: Bool
	let lastLaunched: Date?
	let needsResigning: Bool
	let running: Bool
	let icon: AnyView
}

@available(iOS 16.0, *)
struct ZagWorkspaceSession: Identifiable {
	enum State { case running, minimized, starting }
	let id: String
	let appID: String
	let appName: String
	let profileName: String?
	let state: State
	/// Memory available to the session when it started, as LiveProcess
	/// measured it. Nil when no reading exists.
	let startMemory: Int64?
	/// A colour taken from the app's icon. Previews never use screenshots.
	let tint: Color
	let icon: AnyView
}

@available(iOS 16.0, *)
struct ZagWorkspaceUpdate: Identifiable {
	let id: String
	let appID: String
	let name: String
	let installed: String
	let available: String
	/// Profiles backed up first, or nil when automatic backup is off.
	let backsUpProfiles: Int?
	let icon: AnyView
}

@available(iOS 16.0, *)
struct ZagWorkspaceReady: Identifiable {
	let id: String
	let name: String
	let version: String
	let icon: AnyView
}

@available(iOS 16.0, *)
struct ZagWorkspaceSnapshot {
	var apps: [ZagWorkspaceApp] = []
	var sessions: [ZagWorkspaceSession] = []
	var updates: [ZagWorkspaceUpdate] = []
	var ready: [ZagWorkspaceReady] = []
	/// All installed apps (the library may be filtered by search).
	var installedCount = 0
	var profileCount = 0
	var sessionLimit = 1
	var experimental = false
	/// Apps whose signature was checked against this Store's signer; nil when
	/// the signer can't be read (then no signing line is shown).
	var signedCount: Int? = nil
	var needsResigningCount = 0
	var canRun = true
	var unavailableReason: String? = nil
	var lowMemory = false
	var enabled = true
	var searching = false
}

@available(iOS 16.0, *)
struct ZagWorkspaceActions {
	var open: (String) -> Void = { _ in }
	var manage: (String) -> Void = { _ in }
	var toggleFavorite: (String) -> Void = { _ in }
	/// Build 88: Add to Home Screen.
	var addToHomeScreen: (String) -> Void = { _ in }
	var openProfile: ((String) -> Void)? = nil
	var bringToFront: (String) -> Void = { _ in }
	var closeAll: () -> Void = {}
	var showOverview: () -> Void = {}
	var update: (String) -> Void = { _ in }
	/// Nil when there is nothing to batch.
	var updateAll: (() -> Void)? = nil
	var resignAll: (() -> Void)? = nil
	var install: (String) -> Void = { _ in }
	var importIPA: (() -> Void)? = nil
	var showAbout: () -> Void = {}
	/// Build 86: the hero opens the Your Workspace dashboard.
	var showWorkspace: () -> Void = {}
	var refreshSizes: () -> Void = {}
}

// MARK: Page

@available(iOS 16.0, *)
struct ZagWorkspaceView: View {
	let snapshot: ZagWorkspaceSnapshot
	let actions: ZagWorkspaceActions
	@AppStorage("ZagStore.containers.sort") private var sortMode = "name"
	@AppStorage("ZagStore.containers.filter") private var filter = "all"
	@Environment(\.horizontalSizeClass) private var sizeClass
	@Environment(\.dynamicTypeSize) private var typeSize
	@Environment(\.zagTheme) private var theme

	static let recentWindow: TimeInterval = 14 * 86_400

	private var isRegular: Bool { sizeClass == .regular && !typeSize.isAccessibilitySize }

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			if !snapshot.canRun { unavailable }
			if !snapshot.searching { hero.padding(.horizontal, 16).padding(.top, 8) }
			if !snapshot.sessions.isEmpty && !snapshot.searching { runningSection }
			if !snapshot.updates.isEmpty { updatesSection }
			librarySection
			if !snapshot.ready.isEmpty && snapshot.canRun { readySection }
			Color.clear.frame(height: 24)
		}
		.frame(maxWidth: isRegular ? 980 : .infinity, alignment: .leading)
		.frame(maxWidth: .infinity)
		.animation(.easeInOut(duration: 0.25), value: filter)
	}

	// MARK: Unavailable

	private var unavailable: some View {
		HStack(alignment: .top, spacing: 12) {
			Image(systemName: "info.circle.fill").font(.title3).foregroundStyle(.secondary)
			VStack(alignment: .leading, spacing: 4) {
				Text(snapshot.unavailableReason ?? "").font(.subheadline.weight(.semibold))
				Text(ZagRuntimeTextBridge.text("Existing apps, profiles and backups are preserved."))
					.font(.footnote).foregroundStyle(.secondary)
			}
		}
		.padding(16)
		.frame(maxWidth: .infinity, alignment: .leading)
		.zagPane(radius: 20)
		.padding(.horizontal, 16).padding(.top, 8)
	}

	// MARK: Hero

	private var hero: some View {
		VStack(alignment: .leading, spacing: 14) {
			Button(action: actions.showWorkspace) {
				ZagAdaptiveStack(spacing: 12) {
					// The branded full-colour Containers artwork (Store asset).
					Image("ZagContainers")
						.resizable().scaledToFit()
						.frame(width: 44, height: 44)
						.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
						.accessibilityHidden(true)
					VStack(alignment: .leading, spacing: 2) {
						Text(ZagRuntimeTextBridge.text("Your Workspace")).font(.zagRounded(.title3)).foregroundStyle(.primary)
						Text(ZagRuntimeTextBridge.text("Apps in Zag Store’s Containers runtime")).font(.subheadline).foregroundStyle(.secondary)
					}
					if !typeSize.isAccessibilitySize {
						Spacer(minLength: 8)
						Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold)).foregroundStyle(.secondary)
							.frame(width: 30, height: 30).background(Color.primary.opacity(0.06), in: Circle())
							.accessibilityHidden(true)
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.accessibilityHint(Text(ZagRuntimeTextBridge.text("Sessions, storage, signing, backups and memory")))

			HStack(alignment: .bottom, spacing: 12) {
				VStack(alignment: .leading, spacing: 0) {
					ZagHeroNumber(text: snapshot.installedCount.formatted(), size: isRegular ? 60 : 52)
					Text(snapshot.installedCount == 1 ? ZagRuntimeTextBridge.text("app ready in Containers") : ZagRuntimeTextBridge.text("apps ready in Containers"))
						.font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
				}
				Spacer(minLength: 0)
				if !typeSize.isAccessibilitySize { constellation }
			}
			.accessibilityElement(children: .combine)

			if snapshot.canRun && snapshot.installedCount > 0 {
				ZagSegmentMeter(total: snapshot.sessionLimit, filled: snapshot.sessions.map {
					$0.state == .minimized ? ZagWorkspaceTheme.green.opacity(0.7) : $0.state == .starting ? theme : ZagWorkspaceTheme.green
				})
			}
			chips
			if let signed = snapshot.signedCount, snapshot.installedCount > 0 { signingLine(signed) }
		}
		.padding(isRegular ? 22 : 18)
		.frame(maxWidth: .infinity, alignment: .leading)
		.zagPane(glow: true)
	}

	private var constellation: some View {
		let icons = Array(snapshot.apps.prefix(4))
		let angles: [Double] = [-6, -2, 3, 8]
		return ZStack(alignment: .leading) {
			ForEach(Array(icons.enumerated().reversed()), id: \.element.id) { index, app in
				app.icon
					.frame(width: 40, height: 40)
					.clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
					.rotationEffect(.degrees(angles[index]))
					.shadow(color: .black.opacity(index == 0 ? 0.35 : 0.15), radius: 5, y: 3)
					.offset(x: CGFloat(index) * 21, y: index % 2 == 0 ? -2 : 2)
			}
		}
		.frame(width: 40 + CGFloat(max(icons.count - 1, 0)) * 21, height: 52, alignment: .leading)
		.accessibilityHidden(true)
	}

	private var chips: some View {
		ZagFlow(spacing: 6) {
			if snapshot.canRun {
				ZagChip(text: ZagRuntimeTextBridge.text("{0} of {1} sessions", String(snapshot.sessions.count), String(snapshot.sessionLimit)),
						dot: snapshot.sessions.isEmpty ? Color.secondary : ZagWorkspaceTheme.green)
			}
			if !snapshot.updates.isEmpty {
				ZagChip(text: snapshot.updates.count == 1 ? ZagRuntimeTextBridge.text("1 update") : ZagRuntimeTextBridge.text("{0} updates", String(snapshot.updates.count)),
						dot: ZagWorkspaceTheme.orange)
			}
			if snapshot.profileCount > 0 {
				ZagChip(text: snapshot.profileCount == 1 ? ZagRuntimeTextBridge.text("1 profile") : ZagRuntimeTextBridge.text("{0} profiles", String(snapshot.profileCount)),
						dot: theme)
			}
		}
	}

	private func signingLine(_ signed: Int) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 6) {
			Image(systemName: snapshot.needsResigningCount == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
				.foregroundStyle(snapshot.needsResigningCount == 0 ? ZagWorkspaceTheme.green : ZagWorkspaceTheme.orange)
			Text(snapshot.needsResigningCount == 0
				 ? ZagRuntimeTextBridge.text("{0} of {1} apps signed for this Zag Store", String(signed), String(snapshot.installedCount))
				 : ZagRuntimeTextBridge.text("{0} of {1} apps signed for this Zag Store · {2} needs re-signing", String(signed), String(snapshot.installedCount), String(snapshot.needsResigningCount)))
				.font(.footnote.weight(.medium)).foregroundStyle(.secondary)
			Spacer(minLength: 0)
			if let resignAll = actions.resignAll, snapshot.needsResigningCount > 0 {
				Button(ZagRuntimeTextBridge.text("Re-sign All"), action: resignAll)
					.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, compact: true))
					.disabled(!snapshot.enabled)
			}
		}
	}

	// MARK: Running now

	private var runningSection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Running now")) {
				HStack(spacing: 4) {
					Button(ZagRuntimeTextBridge.text("Overview"), action: actions.showOverview)
						.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
					Text("·").foregroundStyle(.tertiary).accessibilityHidden(true)
					Button(ZagRuntimeTextBridge.text("Close All"), action: actions.closeAll)
						.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
						.disabled(!snapshot.enabled)
				}
				.tint(theme)
			}
			ScrollView(.horizontal, showsIndicators: false) {
				HStack(spacing: 12) {
					ForEach(snapshot.sessions) { session in sessionCard(session) }
				}
				.padding(.horizontal, 16)
			}
		}
	}

	private func sessionCard(_ session: ZagWorkspaceSession) -> some View {
		VStack(alignment: .leading, spacing: 10) {
			ZagSessionPreview(session: session, height: 100)
			HStack(spacing: 10) {
				session.icon.frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
				VStack(alignment: .leading, spacing: 2) {
					Text(session.appName).font(.subheadline.weight(.semibold)).lineLimit(1)
					HStack(spacing: 6) {
						ZagDot(color: ZagSessionPreview.color(session.state), dashed: session.state == .starting)
						Text(ZagSessionPreview.stateText(session)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
					}
				}
				Spacer(minLength: 4)
				if session.state != .starting {
					Button(ZagRuntimeTextBridge.text(session.state == .minimized ? "Restore" : "Resume")) { actions.bringToFront(session.id) }
						.buttonStyle(ZagWorkspaceButtonStyle(kind: session.state == .minimized ? .tonal : .primary, compact: true))
				}
			}
		}
		.padding(12)
		.frame(width: isRegular ? 300 : 262)
		.zagPane(radius: 24)
		.accessibilityElement(children: .contain)
	}

	// MARK: Updates

	private var updatesSection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Updates")) {
				if let updateAll = actions.updateAll, snapshot.updates.count > 1 {
					Button(ZagRuntimeTextBridge.text("Update All"), action: updateAll)
						.font(.subheadline.weight(.semibold)).frame(minHeight: 44).tint(theme)
						.disabled(!snapshot.enabled)
				}
			}
			VStack(spacing: 10) {
				ForEach(snapshot.updates) { update in
					HStack(spacing: 12) {
						update.icon.frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
						VStack(alignment: .leading, spacing: 3) {
							Text(update.name).font(.body.weight(.semibold)).lineLimit(1)
							(Text(update.installed + " ") + Text("→ " + update.available).foregroundColor(ZagWorkspaceTheme.orange))
								.font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
							if let profiles = update.backsUpProfiles {
								Label(profiles == 1 ? ZagRuntimeTextBridge.text("Backs up 1 profile first") : ZagRuntimeTextBridge.text("Backs up {0} profiles first", String(profiles)),
									  systemImage: "checkmark.shield")
									.font(.caption.weight(.medium)).foregroundStyle(.secondary)
							}
						}
						Spacer(minLength: 6)
						Button(ZagRuntimeTextBridge.text("Update")) { actions.update(update.id) }
							.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, compact: true))
							.disabled(!snapshot.enabled)
					}
					.padding(14)
					.zagPane(radius: 22)
				}
			}
			.padding(.horizontal, 16)
		}
	}

	// MARK: Library

	private var filteredApps: [ZagWorkspaceApp] {
		let now = Date()
		var apps = snapshot.apps
		switch filter {
		case "favorites": apps = apps.filter(\.favorite)
		case "recent": apps = apps.filter { ($0.lastLaunched.map { now.timeIntervalSince($0) < Self.recentWindow }) ?? false }
		default: break
		}
		switch sortMode {
		case "recent": return apps.sorted { ($0.lastLaunched ?? .distantPast) > ($1.lastLaunched ?? .distantPast) }
		case "size": return apps.sorted { ($0.size ?? 0) > ($1.size ?? 0) }
		default: return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
		}
	}

	private var librarySection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Library")) {
				Menu {
					Picker(ZagRuntimeTextBridge.text("Sort"), selection: Binding(get: { sortMode }, set: { sortMode = $0; if $0 == "size" { actions.refreshSizes() } })) {
						Label(ZagRuntimeTextBridge.text("Name"), systemImage: "textformat").tag("name")
						Label(ZagRuntimeTextBridge.text("Recently Used"), systemImage: "clock").tag("recent")
						Label(ZagRuntimeTextBridge.text("Size"), systemImage: "internaldrive").tag("size")
					}
				} label: {
					Image(systemName: "arrow.up.arrow.down")
						.font(.system(size: 14, weight: .bold)).foregroundStyle(.primary)
						.frame(width: 32, height: 32).background(Color.primary.opacity(0.07), in: Circle())
						.frame(width: 44, height: 44)
				}
				.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Sort")))
			}
			if snapshot.apps.isEmpty && !snapshot.searching {
				emptyLibrary
			} else {
				filterBar
				let apps = filteredApps
				if apps.isEmpty {
					Text(snapshot.searching ? ZagRuntimeTextBridge.text("No matching apps")
						 : filter == "favorites" ? ZagRuntimeTextBridge.text("Add favorites from an app’s menu or its page.")
						 : ZagRuntimeTextBridge.text("Apps you open appear here for two weeks."))
						.font(.subheadline).foregroundStyle(.secondary)
						.frame(maxWidth: .infinity, alignment: .leading)
						.padding(.horizontal, 20).padding(.vertical, 12)
				} else {
					LazyVGrid(columns: gridColumns, spacing: 10) {
						ForEach(apps) { app in libraryTile(app) }
					}
					.padding(.horizontal, 16)
				}
			}
		}
	}

	private var gridColumns: [GridItem] {
		if typeSize.isAccessibilitySize { return [GridItem(.flexible(), spacing: 10)] }
		if typeSize >= .xxLarge { return Array(repeating: GridItem(.flexible(), spacing: 10), count: 2) }
		return [GridItem(.adaptive(minimum: 104, maximum: 170), spacing: 10)]
	}

	private var filterBar: some View {
		HStack(spacing: 6) {
			filterChip("all", ZagRuntimeTextBridge.text("All {0}", String(snapshot.apps.count)))
			filterChip("favorites", ZagRuntimeTextBridge.text("Favorites"))
			filterChip("recent", ZagRuntimeTextBridge.text("Recent"))
		}
		.padding(.horizontal, 16)
		.padding(.bottom, 14)
	}

	private func filterChip(_ value: String, _ title: String) -> some View {
		let selected = filter == value
		return Button { filter = value } label: {
			Text(title)
				.font(.footnote.weight(.semibold))
				.padding(.horizontal, 14)
				.frame(minHeight: 32)
				.foregroundStyle(selected ? Color(uiColor: .systemBackground) : .primary)
				.background(selected ? Color.primary : Color.primary.opacity(0.08), in: Capsule())
				.frame(minHeight: 44)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(selected ? .isSelected : [])
	}

	private func libraryTile(_ app: ZagWorkspaceApp) -> some View {
		Button { actions.manage(app.id) } label: {
			VStack(spacing: 8) {
				app.icon.frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
				Text(app.name).font(.footnote.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.center)
				Text(tileDetail(app))
					.font(.caption2).foregroundStyle(app.needsResigning ? ZagWorkspaceTheme.orange : .secondary)
					.lineLimit(2).multilineTextAlignment(.center)
			}
			.padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 12)
			.frame(maxWidth: .infinity, minHeight: 150, alignment: .top)
			.zagPane(radius: 22)
			.overlay(alignment: .topTrailing) {
				HStack(spacing: 4) {
					if app.running { ZagDot(color: ZagWorkspaceTheme.green) }
					if app.favorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow) }
				}
				.padding(10)
				.accessibilityHidden(true)
			}
			.contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
		}
		.buttonStyle(.plain)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(Text([app.name, tileDetail(app), app.running ? ZagRuntimeTextBridge.text("Running") : nil,
								  app.favorite ? ZagRuntimeTextBridge.text("Favorite") : nil].compactMap { $0 }.joined(separator: ", ")))
		.accessibilityHint(Text(ZagRuntimeTextBridge.text("Opens the app’s page")))
		.accessibilityAction(named: Text(ZagRuntimeTextBridge.text("Open"))) { actions.open(app.id) }
		.contextMenu {
			Button { actions.open(app.id) } label: { Label(ZagRuntimeTextBridge.text(app.running ? "Resume" : "Open"), systemImage: "play") }
				.disabled(!snapshot.enabled || !snapshot.canRun)
			Button { actions.toggleFavorite(app.id) } label: {
				Label(ZagRuntimeTextBridge.text(app.favorite ? "Remove from Favorites" : "Add to Favorites"), systemImage: app.favorite ? "star.slash" : "star")
			}
			Button { actions.addToHomeScreen(app.id) } label: { Label(ZagRuntimeTextBridge.text("Add to Home Screen"), systemImage: "plus.app") }
				.disabled(!snapshot.enabled || !snapshot.canRun)
			Button { actions.manage(app.id) } label: { Label(ZagRuntimeTextBridge.text("Manage"), systemImage: "gearshape") }
		}
	}

	private func tileDetail(_ app: ZagWorkspaceApp) -> String {
		if app.needsResigning { return ZagRuntimeTextBridge.text("Needs re-signing") }
		let profiles = app.profileCount == 1 ? ZagRuntimeTextBridge.text("1 profile") : ZagRuntimeTextBridge.text("{0} profiles", String(app.profileCount))
		guard let size = app.size else { return profiles }
		return profiles + " · " + ZagWorkspaceFormat.bytes(size)
	}

	private var emptyLibrary: some View {
		VStack(spacing: 12) {
			ZagSymbol.image("zag.containers", textStyle: .largeTitle).foregroundStyle(LinearGradient.zagManage)
			Text(ZagRuntimeTextBridge.text("No Apps")).font(.zagRounded(.title3))
			Text(ZagRuntimeTextBridge.text("Import an IPA or choose an imported app."))
				.font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
			if let importIPA = actions.importIPA, snapshot.canRun {
				Button(ZagRuntimeTextBridge.text("Import IPA"), action: importIPA)
					.buttonStyle(ZagWorkspaceButtonStyle(kind: .primary, compact: true))
					.disabled(!snapshot.enabled)
			}
		}
		.padding(24)
		.frame(maxWidth: .infinity)
		.zagPane(radius: 22)
		.padding(.horizontal, 16)
	}

	// MARK: Ready to Install

	private var readySection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Ready to Install"),
							subtitle: ZagRuntimeTextBridge.text("Imported in Zag Store · reviewed before installing"))
			ScrollView(.horizontal, showsIndicators: false) {
				HStack(spacing: 10) {
					ForEach(snapshot.ready) { item in
						HStack(spacing: 10) {
							item.icon.frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
							VStack(alignment: .leading, spacing: 2) {
								Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
								Text(item.version).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
							}
							Spacer(minLength: 4)
							Button(ZagRuntimeTextBridge.text("Install")) { actions.install(item.id) }
								.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, compact: true))
								.disabled(!snapshot.enabled)
						}
						.padding(12)
						.frame(width: 236)
						.zagPane(radius: 20)
					}
				}
				.padding(.horizontal, 16)
			}
		}
	}
}

// MARK: Session preview

/// A session's preview card. Deliberately not a screenshot: guest content may
/// be private, so the card shows the app's colour, its icon and its state.
@available(iOS 16.0, *)
struct ZagSessionPreview: View {
	let session: ZagWorkspaceSession
	var height: CGFloat = 100
	@Environment(\.zagTheme) private var theme
	@Environment(\.colorScheme) private var scheme

	static func color(_ state: ZagWorkspaceSession.State) -> Color {
		switch state {
		case .running: return ZagWorkspaceTheme.green
		case .minimized: return Color.secondary
		case .starting: return ZagThemeKey.defaultValue
		}
	}

	static func stateText(_ session: ZagWorkspaceSession) -> String {
		let state: String
		switch session.state {
		case .running: state = ZagRuntimeTextBridge.text("Running")
		case .minimized: state = ZagRuntimeTextBridge.text("Minimized")
		case .starting: state = ZagRuntimeTextBridge.text("Starting")
		}
		guard let profile = session.profileName else { return state }
		return state + " · " + profile
	}

	var body: some View {
		RoundedRectangle(cornerRadius: 14, style: .continuous)
			.fill(LinearGradient(colors: [session.tint.opacity(scheme == .dark ? 0.34 : 0.28), session.tint.opacity(0.08)],
								 startPoint: .top, endPoint: .bottom))
			.background(Color(uiColor: scheme == .dark ? .black : .systemBackground).opacity(0.35),
						in: RoundedRectangle(cornerRadius: 14, style: .continuous))
			.overlay {
				session.icon.frame(width: 44, height: 44)
					.clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
					.opacity(session.state == .minimized ? 0.55 : 1)
					.overlay {
						if session.state == .starting {
							RoundedRectangle(cornerRadius: 13, style: .continuous)
								.strokeBorder(theme, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
								.frame(width: 52, height: 52)
						}
					}
			}
			.overlay(alignment: .topTrailing) {
				HStack(spacing: 5) {
					ZagDot(color: session.state == .starting ? theme : Self.color(session.state), dashed: session.state == .starting)
					Text(Self.stateText(ZagWorkspaceSession(id: "", appID: "", appName: "", profileName: nil, state: session.state,
															startMemory: nil, tint: .clear, icon: AnyView(EmptyView()))))
				}
				.font(.caption2.weight(.semibold))
				.foregroundStyle(.white)
				.padding(.horizontal, 8).frame(height: 22)
				.background(.black.opacity(0.45), in: Capsule())
				.padding(8)
			}
			.frame(height: height)
			.opacity(session.state == .minimized ? 0.75 : 1)
			.accessibilityHidden(true)
	}
}

// MARK: Flow layout

/// Wraps chips onto as many lines as they need (iOS 16 Layout).
@available(iOS 16.0, *)
struct ZagFlow: Layout {
	var spacing: CGFloat = 6
	/// Natural size, or the row's width when the item is wider (it wraps).
	private static func size(_ view: LayoutSubview, _ width: CGFloat) -> CGSize {
		let natural = view.sizeThatFits(.unspecified)
		guard width.isFinite, natural.width > width else { return natural }
		return view.sizeThatFits(ProposedViewSize(width: width, height: nil))
	}
	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		let width = proposal.width ?? .infinity
		var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
		for view in subviews {
			let size = Self.size(view, width)
			if x > 0 && x + size.width > width { y += line + spacing; x = 0; line = 0 }
			x += size.width + spacing
			line = max(line, size.height)
			widest = max(widest, x - spacing)
		}
		return CGSize(width: min(widest, width), height: y + line)
	}
	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
		for view in subviews {
			let size = Self.size(view, bounds.width)
			if x > bounds.minX && x + size.width > bounds.maxX { y += line + spacing; x = bounds.minX; line = 0 }
			view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
			x += size.width + spacing
			line = max(line, size.height)
		}
	}
}
