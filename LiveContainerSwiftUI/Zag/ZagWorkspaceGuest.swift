// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagWorkspaceGuest.swift — an app's home and its profiles
//  (Build 85, approved designs 02 and 03)
//
//  Pure views over a snapshot of real values. Unknown values are left out,
//  never estimated. Data actions are disabled while any guest runs or
//  starts, as the runtime requires (profile maintenance).
//

import SwiftUI

@available(iOS 16.0, *)
struct ZagGuestProfile: Identifiable {
	let id: String
	let name: String
	let isDefault: Bool
	let size: Int64?
	let lastOpened: Date?
	let running: Bool
	/// Per-profile window mode: "default", "floating", "compact" or "full".
	let windowMode: String
	let hasSavedWindow: Bool
}

@available(iOS 16.0, *)
struct ZagGuestBackup: Identifiable {
	let id: String
	let date: Date
	let profileName: String?
}

@available(iOS 16.0, *)
enum ZagGuestSigningState { case current, needsResigning, unknown }

@available(iOS 16.0, *)
struct ZagGuestSnapshot {
	var name = ""
	var originalName = ""
	var version = ""
	var bundleIdentifier = ""
	var tint: Color = .blue
	var icon: AnyView = AnyView(EmptyView())
	var favorite = false
	var signing: ZagGuestSigningState = .unknown
	var canResign = false
	var update: String? = nil
	var profiles: [ZagGuestProfile] = []
	var launchMedian: Double? = nil
	var launchSamples = 0
	var backups: [ZagGuestBackup] = []
	var autoBackup = false
	var canRun = true
	/// True while any guest runs or starts: data actions wait.
	var dataLocked = false
	var busy = false
	var totalSize: Int64? { profiles.contains { $0.size == nil } ? nil : profiles.reduce(0) { $0 + ($1.size ?? 0) } }
	var defaultProfile: ZagGuestProfile? { profiles.first(where: \.isDefault) ?? profiles.first }
}

@available(iOS 16.0, *)
struct ZagGuestActions {
	var open: (String) -> Void = { _ in }
	var toggleFavorite: () -> Void = {}
	var update: () -> Void = {}
	var resign: () -> Void = {}
	var setAutoBackup: (Bool) -> Void = { _ in }
	var shareBackup: (String) -> Void = { _ in }
	var backUpAll: () -> Void = {}
	var setWindowMode: (String?, String) -> Void = { _, _ in }
	var resetWindow: (String?) -> Void = { _ in }
	var editName: () -> Void = {}
	var clearCache: (String?) -> Void = { _ in }
	var manageProfiles: () -> Void = {}
	var remove: (Bool) -> Void = { _ in }
	// Profiles
	var backUp: (String) -> Void = { _ in }
	var makeDefault: (String) -> Void = { _ in }
	var rename: (String) -> Void = { _ in }
	var duplicate: (String) -> Void = { _ in }
	var erase: (String) -> Void = { _ in }
	var delete: (String) -> Void = { _ in }
	var newProfile: () -> Void = {}
	var restore: () -> Void = {}
	/// Build 88: Add to Home Screen (nil: the default profile).
	var addToHomeScreen: (String?) -> Void = { _ in }
}

// MARK: App home (design 02)

@available(iOS 16.0, *)
struct ZagGuestHome: View {
	let snapshot: ZagGuestSnapshot
	let actions: ZagGuestActions
	@Environment(\.zagTheme) private var theme
	@Environment(\.horizontalSizeClass) private var sizeClass
	@Environment(\.dynamicTypeSize) private var typeSize

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			hero
			openRow
			if let update = snapshot.update { updateBanner(update) }
			facts
			profilesCard
			backupsCard
			windowCard
			maintenanceCard
			removeRow
		}
		.padding(.horizontal, 16)
		.padding(.bottom, 32)
		.frame(maxWidth: 720)
		.frame(maxWidth: .infinity)
	}

	private var hero: some View {
		ZagAdaptiveStack(spacing: 16) {
			snapshot.icon
				.frame(width: 96, height: 96)
				.clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
				.shadow(color: snapshot.tint.opacity(0.45), radius: 15, y: 14)
				.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 4) {
				Text(snapshot.name).font(.zagRounded(.largeTitle, weight: .heavy)).lineLimit(typeSize.isAccessibilitySize ? nil : 2).minimumScaleFactor(0.7)
					.accessibilityAddTraits(.isHeader)
				Text(ZagRuntimeTextBridge.text("Version {0}", snapshot.version) + " · " + snapshot.bundleIdentifier)
					.font(.footnote).monospacedDigit().foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
				signingChip.padding(.top, 4)
			}
		}
		.padding(.top, 8)
	}

	@ViewBuilder private var signingChip: some View {
		switch snapshot.signing {
		case .current: ZagChip(text: ZagRuntimeTextBridge.text("Signed for this Zag Store"), symbol: "checkmark.seal.fill", tint: ZagWorkspaceTheme.green)
		case .needsResigning: ZagChip(text: ZagRuntimeTextBridge.text("Needs re-signing"), symbol: "exclamationmark.triangle.fill", tint: ZagWorkspaceTheme.orange)
		case .unknown: EmptyView()
		}
	}

	private var openRow: some View {
		ZagAdaptiveStack(spacing: 10) {
			Button { if let p = snapshot.defaultProfile { actions.open(p.id) } } label: {
				Label(ZagRuntimeTextBridge.text(snapshot.defaultProfile?.running == true ? "Resume" : "Open"), systemImage: "play.fill")
			}
			.buttonStyle(ZagWorkspaceButtonStyle(kind: .primary, fill: true))
			.disabled(!snapshot.canRun || snapshot.busy)
			if snapshot.profiles.count > 1 {
				Menu {
					ForEach(snapshot.profiles) { profile in
						Button { actions.open(profile.id) } label: {
							Label(profile.name, systemImage: profile.isDefault ? "checkmark.circle" : "person.crop.circle")
						}
					}
				} label: {
					HStack(spacing: 8) {
						if let p = snapshot.defaultProfile { ZagMonogram(name: p.name, key: p.id, size: 24) }
						Text(snapshot.defaultProfile?.name ?? "").font(.body.weight(.semibold)).lineLimit(1)
						Image(systemName: "chevron.down").font(.caption.weight(.bold))
					}
					.foregroundStyle(.primary)
					.padding(.horizontal, 16)
					.frame(minHeight: 50)
					.zagGlass(Capsule())
				}
				.tint(Color.primary)
				.disabled(!snapshot.canRun || snapshot.busy)
				.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Open Profile")))
			}
			Button { actions.addToHomeScreen(nil) } label: {
				Image(systemName: "plus.app").font(.body.weight(.semibold)).frame(width: 50, height: 50).zagGlass(Circle())
			}
			.buttonStyle(.plain)
			.disabled(!snapshot.canRun)
			.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Add to Home Screen")))
		}
	}

	private func updateBanner(_ version: String) -> some View {
		ZagAdaptiveStack(spacing: 12) {
			VStack(alignment: .leading, spacing: 2) {
				Text(ZagRuntimeTextBridge.text("Version {0} is ready", version)).font(.subheadline.weight(.semibold))
				Text(snapshot.autoBackup
					 ? (snapshot.profiles.count == 1 ? ZagRuntimeTextBridge.text("Its profile is backed up first")
						: ZagRuntimeTextBridge.text("All {0} profiles are backed up first", String(snapshot.profiles.count)))
					 : ZagRuntimeTextBridge.text("Profile data is kept"))
					.font(.footnote).foregroundStyle(.secondary)
			}
			if !typeSize.isAccessibilitySize { Spacer() }
			Button(ZagRuntimeTextBridge.text("Update"), action: actions.update)
				.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, compact: true))
				.disabled(snapshot.busy || snapshot.dataLocked)
		}
		.padding(.horizontal, 16).padding(.vertical, 14)
		.zagPane(radius: 22, tint: ZagWorkspaceTheme.orange)
	}

	// Facts: only measured values.
	private var facts: some View {
		let columns = typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
		return LazyVGrid(columns: columns, spacing: 10) {
			if let total = snapshot.totalSize {
				fact("Storage", ZagWorkspaceFormat.bytes(total), snapshot.profiles.count == 1 ? ZagRuntimeTextBridge.text("in 1 profile")
					 : ZagRuntimeTextBridge.text("across {0} profiles", String(snapshot.profiles.count)))
			}
			if let median = snapshot.launchMedian {
				fact("Launch", ZagWorkspaceFormat.seconds(median), ZagRuntimeTextBridge.text("median, last {0} opens", String(snapshot.launchSamples)))
			}
			fact("Backups", snapshot.backups.count.formatted(),
				 snapshot.backups.first.map { ZagRuntimeTextBridge.text("newest {0}", $0.date.formatted(.dateTime.day().month(.abbreviated))) }
				 ?? ZagRuntimeTextBridge.text("none yet"))
			fact("Window", windowTitle(snapshot.defaultProfile?.windowMode ?? "default"), windowDetail(snapshot.defaultProfile?.windowMode ?? "default"))
		}
	}

	private func fact(_ title: String, _ value: String, _ detail: String) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			ZagEyebrow(text: ZagRuntimeTextBridge.text(title))
			Text(value).font(.system(.title2, design: .rounded, weight: .heavy)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
			Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
		}
		.padding(14)
		.frame(maxWidth: .infinity, alignment: .leading)
		.zagPane(radius: 20)
		.accessibilityElement(children: .combine)
	}

	private var profilesCard: some View {
		VStack(spacing: 0) {
			HStack {
				Text(ZagRuntimeTextBridge.text("Profiles")).font(.zagRounded(.headline)).accessibilityAddTraits(.isHeader)
				Spacer()
				Button(ZagRuntimeTextBridge.text("Manage"), action: actions.manageProfiles)
					.font(.subheadline.weight(.semibold)).tint(theme).frame(minHeight: 44)
			}
			ForEach(snapshot.profiles.prefix(4)) { profile in
				Divider()
				HStack(spacing: 12) {
					ZagMonogram(name: profile.name, key: profile.id)
					VStack(alignment: .leading, spacing: 2) {
						Text(profile.name).font(.subheadline.weight(.semibold)).lineLimit(1)
						Text(ZagProfileText.detail(profile)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
					}
					Spacer()
					if profile.running { ZagChip(text: ZagRuntimeTextBridge.text("Running"), dot: ZagWorkspaceTheme.green, tint: ZagWorkspaceTheme.green) }
				}
				.frame(minHeight: 52)
				.accessibilityElement(children: .combine)
			}
		}
		.padding(.horizontal, 16).padding(.vertical, 6)
		.zagPane(radius: 22)
	}

	private var backupsCard: some View {
		VStack(spacing: 0) {
			Toggle(isOn: Binding(get: { snapshot.autoBackup }, set: actions.setAutoBackup)) {
				VStack(alignment: .leading, spacing: 2) {
					Text(ZagRuntimeTextBridge.text("Back Up Before Updates")).font(.subheadline.weight(.semibold))
					Text(ZagRuntimeTextBridge.text("Newest three kept in Zag Store. If the backup fails, the update is not installed."))
						.font(.caption).foregroundStyle(.secondary)
				}
			}
			.tint(theme)
			.frame(minHeight: 60)
			ForEach(snapshot.backups.prefix(3)) { backup in
				Divider()
				HStack(spacing: 12) {
					Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
					VStack(alignment: .leading, spacing: 1) {
						Text(backup.date.formatted(date: .abbreviated, time: .shortened)).font(.subheadline)
						if let name = backup.profileName { Text(name).font(.caption).foregroundStyle(.secondary) }
					}
					Spacer()
					Button { actions.shareBackup(backup.id) } label: { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }
						.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Share backup")))
				}
				.frame(minHeight: 48)
			}
			Divider()
			Button(action: actions.backUpAll) {
				Label(snapshot.profiles.count == 1 ? ZagRuntimeTextBridge.text("Back Up Now") : ZagRuntimeTextBridge.text("Back Up All Profiles"),
					  systemImage: "externaldrive.badge.plus")
					.font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
			}
			.tint(theme)
			.disabled(snapshot.dataLocked || snapshot.busy)
		}
		.padding(.horizontal, 16).padding(.vertical, 6)
		.zagPane(radius: 22)
	}

	static let windowModes = ["default", "compact", "full"]

	private var windowCard: some View {
		let current = snapshot.defaultProfile?.windowMode ?? "default"
		return VStack(alignment: .leading, spacing: 12) {
			Text(ZagRuntimeTextBridge.text("Opens As")).font(.subheadline.weight(.semibold))
			HStack(spacing: 10) {
				ForEach(Self.windowModes, id: \.self) { mode in
					Button { actions.setWindowMode(nil, mode) } label: {
						VStack(spacing: 6) {
							ZagWindowGlyph(mode: mode, selected: current == mode)
							Text(windowTitle(mode)).font(.caption.weight(.semibold))
								.foregroundStyle(current == mode ? theme : .secondary)
						}
						.frame(maxWidth: .infinity)
					}
					.buttonStyle(.plain)
					.accessibilityLabel(Text(windowTitle(mode)))
					.accessibilityAddTraits(current == mode ? .isSelected : [])
				}
			}
			Button(ZagRuntimeTextBridge.text("Reset Window Size and Position")) { actions.resetWindow(nil) }
				.font(.subheadline.weight(.semibold)).tint(theme).frame(minHeight: 44)
				.disabled(!snapshot.profiles.contains(where: \.hasSavedWindow))
		}
		.padding(.horizontal, 16).padding(.vertical, 14)
		.zagPane(radius: 22)
	}

	private func windowTitle(_ mode: String) -> String {
		switch mode {
		case "compact": return ZagRuntimeTextBridge.text("Compact")
		case "full": return ZagRuntimeTextBridge.text("Full Screen")
		case "floating": return ZagRuntimeTextBridge.text("Floating")
		default: return ZagRuntimeTextBridge.text("Automatic")
		}
	}

	private func windowDetail(_ mode: String) -> String {
		mode == "full" ? ZagRuntimeTextBridge.text("fills the screen")
			: mode == "default" ? ZagRuntimeTextBridge.text("as set in Settings") : ZagRuntimeTextBridge.text("opens floating")
	}

	private var maintenanceCard: some View {
		VStack(spacing: 0) {
			Button(action: actions.editName) {
				HStack {
					Text(ZagRuntimeTextBridge.text("Display Name")).foregroundStyle(.primary)
					Spacer()
					Text(snapshot.name).foregroundStyle(.secondary).lineLimit(1)
					Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
				}
				.font(.subheadline)
				.frame(minHeight: 52)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			if snapshot.canResign {
				Divider()
				HStack(spacing: 12) {
					VStack(alignment: .leading, spacing: 2) {
						Text(ZagRuntimeTextBridge.text("Re-sign")).font(.subheadline)
						Text(ZagRuntimeTextBridge.text("Signs this app again for this Zag Store from its imported copy. Profile data is kept."))
							.font(.caption).foregroundStyle(.secondary)
					}
					Spacer()
					Button(ZagRuntimeTextBridge.text("Re-sign Now"), action: actions.resign)
						.buttonStyle(ZagWorkspaceButtonStyle(kind: snapshot.signing == .needsResigning ? .tonal : .plain, compact: true))
						.disabled(snapshot.busy || snapshot.dataLocked)
				}
				.frame(minHeight: 60)
			}
			Divider()
			HStack(spacing: 12) {
				VStack(alignment: .leading, spacing: 2) {
					Text(ZagRuntimeTextBridge.text("Clear Cache")).font(.subheadline)
					Text(ZagRuntimeTextBridge.text("Caches and temporary files only. Documents and settings stay."))
						.font(.caption).foregroundStyle(.secondary)
				}
				Spacer()
				Button(ZagRuntimeTextBridge.text("Clear")) { actions.clearCache(nil) }
					.buttonStyle(ZagWorkspaceButtonStyle(kind: .plain, compact: true))
					.disabled(snapshot.busy || snapshot.dataLocked)
			}
			.frame(minHeight: 60)
			if snapshot.dataLocked {
				Divider()
				Label(ZagRuntimeTextBridge.text("Close running apps to back up, clear or change data."), systemImage: "lock.fill")
					.font(.caption).foregroundStyle(.secondary)
					.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
			}
		}
		.padding(.horizontal, 16).padding(.vertical, 6)
		.zagPane(radius: 22)
	}

	private var removeRow: some View {
		VStack(alignment: .leading, spacing: 8) {
			ViewThatFits {
				HStack(spacing: 10) { removeButtons }
				VStack(spacing: 8) { removeButtons }
			}
			Text(ZagRuntimeTextBridge.text("Kept data is attached again when you reinstall this app from Zag Store."))
				.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
		}
	}

	@ViewBuilder private var removeButtons: some View {
		Button(ZagRuntimeTextBridge.text("Remove, Keep Data")) { actions.remove(true) }
			.buttonStyle(ZagWorkspaceButtonStyle(kind: .danger, compact: true, fill: true))
			.disabled(snapshot.busy || snapshot.dataLocked)
		Button(ZagRuntimeTextBridge.text("Remove All Data")) { actions.remove(false) }
			.buttonStyle(ZagWorkspaceButtonStyle(kind: .danger, compact: true, fill: true))
			.disabled(snapshot.busy || snapshot.dataLocked)
	}
}

@available(iOS 16.0, *)
enum ZagProfileText {
	static func detail(_ profile: ZagGuestProfile) -> String {
		var parts: [String] = []
		if profile.isDefault { parts.append(ZagRuntimeTextBridge.text("Default")) }
		if let size = profile.size { parts.append(ZagWorkspaceFormat.bytes(size)) }
		if profile.running { } else if let opened = profile.lastOpened {
			parts.append(ZagRuntimeTextBridge.text("opened {0}", ZagWorkspaceFormat.relativeDay(opened)))
		}
		return parts.joined(separator: " · ")
	}
}

/// A small phone outline showing how a window opens.
@available(iOS 16.0, *)
struct ZagWindowGlyph: View {
	let mode: String
	let selected: Bool
	var width: CGFloat = 64
	@Environment(\.zagTheme) private var theme
	var body: some View {
		let height = width * 1.44
		let outline = RoundedRectangle(cornerRadius: 12, style: .continuous)
		ZStack {
			outline.fill(selected ? theme.opacity(0.12) : .clear)
			outline.strokeBorder(selected ? theme : Color.primary.opacity(0.22), lineWidth: selected ? 2 : 1.5)
			inner(height: height)
		}
		.frame(width: width, height: height)
		.accessibilityHidden(true)
	}

	@ViewBuilder private func inner(height: CGFloat) -> some View {
		let fill = selected ? theme.opacity(0.7) : Color.primary.opacity(0.22)
		switch mode {
		case "full": RoundedRectangle(cornerRadius: 9, style: .continuous).fill(fill).padding(4)
		case "top": VStack { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill).frame(height: height * 0.42); Spacer() }.padding(5)
		case "bottom": VStack { Spacer(); RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill).frame(height: height * 0.42) }.padding(5)
		case "compact": RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill).padding(.horizontal, 6).padding(.top, 14).padding(.bottom, 22)
		default: RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill).padding(.horizontal, 8).padding(.top, 22).padding(.bottom, 30)
		}
	}
}

// MARK: Profiles (design 03)

@available(iOS 16.0, *)
struct ZagGuestProfilesView: View {
	let snapshot: ZagGuestSnapshot
	let actions: ZagGuestActions
	@Environment(\.zagTheme) private var theme

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			ZagAdaptiveStack(spacing: 12) {
				snapshot.icon.frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
					.accessibilityHidden(true)
				VStack(alignment: .leading, spacing: 2) {
					Text(ZagRuntimeTextBridge.text("Profiles")).font(.zagRounded(.title, weight: .heavy)).accessibilityAddTraits(.isHeader)
					Text([snapshot.name,
						  snapshot.profiles.count == 1 ? ZagRuntimeTextBridge.text("1 profile") : ZagRuntimeTextBridge.text("{0} profiles", String(snapshot.profiles.count)),
						  snapshot.totalSize.map(ZagWorkspaceFormat.bytes)].compactMap { $0 }.joined(separator: " · "))
						.font(.subheadline).foregroundStyle(.secondary)
				}
			}
			.padding(.top, 8)
			HStack(alignment: .top, spacing: 10) {
				Image(systemName: "info.circle").foregroundStyle(.secondary)
				Text(ZagRuntimeTextBridge.text("Each profile keeps its own data folder inside the shared Containers runtime. Profiles are not separate iOS security sandboxes."))
					.font(.caption).foregroundStyle(.secondary)
			}
			.padding(.horizontal, 14).padding(.vertical, 12)
			.zagPane(radius: 18)
			if snapshot.dataLocked {
				Label(ZagRuntimeTextBridge.text("Close running apps to back up, clear or change data."), systemImage: "lock.fill")
					.font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
			}
			LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
				ForEach(snapshot.profiles) { card($0) }
			}
			ViewThatFits {
				HStack(spacing: 10) { footerButtons }
				VStack(spacing: 8) { footerButtons }
			}
			.padding(.top, 4)
		}
		.padding(.horizontal, 16)
		.padding(.bottom, 32)
		.frame(maxWidth: 720)
		.frame(maxWidth: .infinity)
	}

	@ViewBuilder private var footerButtons: some View {
		Button(ZagRuntimeTextBridge.text("New Profile"), action: actions.newProfile)
			.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, fill: true)).disabled(snapshot.busy || snapshot.dataLocked)
		Button(ZagRuntimeTextBridge.text("Restore Backup…"), action: actions.restore)
			.buttonStyle(ZagWorkspaceButtonStyle(kind: .plain, fill: true)).disabled(snapshot.busy || snapshot.dataLocked)
	}

	private func card(_ profile: ZagGuestProfile) -> some View {
		let largest = max(snapshot.profiles.compactMap(\.size).max() ?? 0, 1)
		let color = ZagWorkspaceTheme.profileColor(profile.id)
		let locked = snapshot.busy || snapshot.dataLocked
		return VStack(alignment: .leading, spacing: 12) {
			HStack(spacing: 12) {
				ZagMonogram(name: profile.name, key: profile.id, size: 44)
				VStack(alignment: .leading, spacing: 2) {
					HStack(spacing: 6) {
						Text(profile.name).font(.zagRounded(.title3, weight: .heavy)).lineLimit(1)
						if profile.isDefault { ZagChip(text: ZagRuntimeTextBridge.text("Default")) }
					}
					HStack(spacing: 4) {
						if let size = profile.size { Text(ZagWorkspaceFormat.bytes(size)) }
						if profile.running {
							if profile.size != nil { Text("·") }
							Text(ZagRuntimeTextBridge.text("Running")).foregroundStyle(ZagWorkspaceTheme.green)
						} else if let opened = profile.lastOpened {
							if profile.size != nil { Text("·") }
							Text(ZagRuntimeTextBridge.text("opened {0}", ZagWorkspaceFormat.relativeDay(opened)))
						}
					}
					.font(.footnote).monospacedDigit().foregroundStyle(.secondary)
				}
			}
			.accessibilityElement(children: .combine)
			if let size = profile.size { ZagBar(fraction: Double(size) / Double(largest), color: color) }
			HStack(spacing: 8) {
				Button(ZagRuntimeTextBridge.text(profile.running ? "Resume" : "Open")) { actions.open(profile.id) }
					.buttonStyle(ZagWorkspaceButtonStyle(kind: profile.running ? .primary : .tonal, compact: true, fill: true))
					.disabled(!snapshot.canRun || snapshot.busy)
				Button(ZagRuntimeTextBridge.text("Back Up")) { actions.backUp(profile.id) }
					.buttonStyle(ZagWorkspaceButtonStyle(kind: .plain, compact: true, fill: true))
					.disabled(locked)
				Menu { menu(profile, locked: locked) } label: {
					Image(systemName: "ellipsis").font(.body.weight(.bold)).foregroundStyle(.primary)
						.frame(width: 44, height: 34).background(Color.primary.opacity(0.08), in: Capsule())
						.frame(minHeight: 44)
				}
				.accessibilityLabel(Text(ZagRuntimeTextBridge.text("More for {0}", profile.name)))
			}
		}
		.padding(16)
		.zagPane(radius: 24, glow: profile.isDefault)
	}

	@ViewBuilder private func menu(_ profile: ZagGuestProfile, locked: Bool) -> some View {
		Section {
			if !profile.isDefault {
				Button { actions.makeDefault(profile.id) } label: { Label(ZagRuntimeTextBridge.text("Make Default"), systemImage: "checkmark.circle") }
			}
			Button { actions.rename(profile.id) } label: { Label(ZagRuntimeTextBridge.text("Rename"), systemImage: "pencil") }
			Button { actions.duplicate(profile.id) } label: { Label(ZagRuntimeTextBridge.text("Duplicate"), systemImage: "plus.square.on.square") }
				.disabled(locked)
			Button { actions.addToHomeScreen(profile.id) } label: { Label(ZagRuntimeTextBridge.text("Add to Home Screen"), systemImage: "plus.app") }
		}
		Section {
			Picker(selection: Binding(get: { profile.windowMode }, set: { actions.setWindowMode(profile.id, $0) })) {
				Text(ZagRuntimeTextBridge.text("Automatic")).tag("default")
				Text(ZagRuntimeTextBridge.text("Floating")).tag("floating")
				Text(ZagRuntimeTextBridge.text("Compact")).tag("compact")
				Text(ZagRuntimeTextBridge.text("Full Screen")).tag("full")
			} label: { Label(ZagRuntimeTextBridge.text("Opens As"), systemImage: "macwindow") }
			.pickerStyle(.menu)
			Button { actions.resetWindow(profile.id) } label: { Label(ZagRuntimeTextBridge.text("Reset Window"), systemImage: "arrow.counterclockwise") }
				.disabled(!profile.hasSavedWindow)
		}
		Section {
			Button { actions.clearCache(profile.id) } label: { Label(ZagRuntimeTextBridge.text("Clear Cache"), systemImage: "sparkles") }
				.disabled(locked)
			Button { actions.erase(profile.id) } label: { Label(ZagRuntimeTextBridge.text("Erase Data"), systemImage: "eraser") }
				.disabled(locked)
			if snapshot.profiles.count > 1 {
				Button(role: .destructive) { actions.delete(profile.id) } label: { Label(ZagRuntimeTextBridge.text("Delete Profile"), systemImage: "trash") }
					.disabled(locked)
			}
		}
	}
}
