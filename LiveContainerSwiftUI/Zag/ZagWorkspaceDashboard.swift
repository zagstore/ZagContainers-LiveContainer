// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagWorkspaceDashboard.swift — "Your Workspace" (Build 86)
//
//  The dashboard behind the workspace hero: sessions, multitasking
//  preferences, storage, counts, signing health, updates, batch refresh,
//  backups and Memory Management. Like the other workspace views it only
//  draws a snapshot of real state and calls actions; ZagContainersView
//  builds both from the runtime and keeps every check (admission, review,
//  confirmation, maintenance locks). A value that is not known is not shown.
//

import SwiftUI

// MARK: Snapshot

@available(iOS 16.0, *)
struct ZagWorkspaceStorageItem: Identifiable {
	let id: String
	let name: String
	/// The installed app and its profiles' data, measured on disk.
	let appBytes: Int64
	let dataBytes: Int64
	let profileCount: Int
	let icon: AnyView
}

@available(iOS 16.0, *)
struct ZagWorkspaceDashboardSnapshot {
	var sessions: [ZagWorkspaceSession] = []
	var sessionLimit = 1
	var fullScreen = false
	var concurrent = false
	var savedWindows = 0
	/// Nil until measured.
	var storage: [ZagWorkspaceStorageItem]? = nil
	var unusedBytes: Int64 = 0
	var unusedCount = 0
	var backupBytes: Int64 = 0
	var backupCount = 0
	var backupFolderAvailable = true
	var autoBackupApps = 0
	var installedCount = 0
	var profileCount = 0
	var favoriteCount = 0
	var signedCount: Int? = nil
	var needsResigningCount = 0
	/// Installed apps that have a Store source to re-sign from.
	var refreshableCount = 0
	var updates: [ZagWorkspaceUpdate] = []
	var teamIdentifier: String? = nil
	var profileExpiry: Date? = nil
	var canRun = true
	var enabled = true
	var dataLocked = false
	var lowMemory = false
	var memoryAvailable = false
}

@available(iOS 16.0, *)
struct ZagWorkspaceDashboardActions {
	var bringToFront: (String) -> Void = { _ in }
	var minimize: (String) -> Void = { _ in }
	var close: (String) -> Void = { _ in }
	var closeAll: () -> Void = {}
	var setFullScreen: (Bool) -> Void = { _ in }
	var setConcurrent: (Bool) -> Void = { _ in }
	var resetWindows: () -> Void = {}
	var manage: (String) -> Void = { _ in }
	var deleteUnused: () -> Void = {}
	var backUpAll: () -> Void = {}
	var shareBackups: () -> Void = {}
	var update: (String) -> Void = { _ in }
	/// Nil when there is nothing to batch.
	var updateAll: (() -> Void)? = nil
	var resignAll: (() -> Void)? = nil
	var refreshAll: (() -> Void)? = nil
	var measure: () async -> Void = {}
	var memory: (() -> Void)? = nil
}

// MARK: Page

@available(iOS 16.0, *)
struct ZagWorkspaceDashboard: View {
	let snapshot: ZagWorkspaceDashboardSnapshot
	let actions: ZagWorkspaceDashboardActions
	@Environment(\.zagTheme) private var theme
	@Environment(\.horizontalSizeClass) private var sizeClass
	@Environment(\.dynamicTypeSize) private var typeSize
	@State private var confirmTrusted = false
	@State private var confirmReset = false
	@State private var confirmUnused = false

	private var isRegular: Bool { sizeClass == .regular && !typeSize.isAccessibilitySize }

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			overview.padding(.horizontal, 16).padding(.top, 8)
			if snapshot.canRun { sessionsSection; multitaskingSection }
			storageSection
			signingSection
			backupsSection
			if snapshot.memoryAvailable { memorySection }
			Color.clear.frame(height: 24)
		}
		.frame(maxWidth: isRegular ? 820 : .infinity, alignment: .leading)
		.frame(maxWidth: .infinity)
		.alert(ZagRuntimeTextBridge.text("Trusted Apps Only"), isPresented: $confirmTrusted) {
			Button(ZagRuntimeTextBridge.text("Enable")) { actions.setConcurrent(true) }
			Button(ZagRuntimeTextBridge.text("Cancel"), role: .cancel) {}
		} message: {
			Text(ZagRuntimeTextBridge.text("Allow two different guest apps at once. Guests share runtime storage and may interfere with each other’s files or execution. They are not isolated security sandboxes. Use only apps you trust. Store signing credentials remain protected. Turning this off prevents additional concurrent launches; close running apps to return to single-app mode."))
		}
		.alert(ZagRuntimeTextBridge.text("Reset Window Positions?"), isPresented: $confirmReset) {
			Button(ZagRuntimeTextBridge.text("Reset"), role: .destructive) { actions.resetWindows() }
			Button(ZagRuntimeTextBridge.text("Cancel"), role: .cancel) {}
		} message: {
			Text(ZagRuntimeTextBridge.text("Apps open in the default window size and place next time. Running windows are not moved."))
		}
		.alert(ZagRuntimeTextBridge.text("Delete Unused Data?"), isPresented: $confirmUnused) {
			Button(ZagRuntimeTextBridge.text("Delete"), role: .destructive) { actions.deleteUnused() }
			Button(ZagRuntimeTextBridge.text("Cancel"), role: .cancel) {}
		} message: {
			Text(ZagRuntimeTextBridge.text("Data folders that no installed app uses are deleted. This cannot be undone."))
		}
	}

	// MARK: Overview

	private var overview: some View {
		VStack(alignment: .leading, spacing: 14) {
			HStack(alignment: .bottom, spacing: 12) {
				stat(snapshot.installedCount, snapshot.installedCount == 1 ? "app" : "apps")
				stat(snapshot.profileCount, snapshot.profileCount == 1 ? "profile" : "profiles")
				if snapshot.canRun { stat(snapshot.sessions.count, snapshot.sessions.count == 1 ? "session" : "sessions") }
				Spacer(minLength: 0)
			}
			ZagFlow(spacing: 6) {
				if snapshot.favoriteCount > 0 {
					ZagChip(text: ZagRuntimeTextBridge.text("{0} favorites", String(snapshot.favoriteCount)), symbol: "star.fill")
				}
				if !snapshot.updates.isEmpty {
					ZagChip(text: snapshot.updates.count == 1 ? ZagRuntimeTextBridge.text("1 update") : ZagRuntimeTextBridge.text("{0} updates", String(snapshot.updates.count)),
							dot: ZagWorkspaceTheme.orange)
				}
				if snapshot.needsResigningCount > 0 {
					ZagChip(text: resigningChip, tint: ZagWorkspaceTheme.orange)
				}
				if let total = storageTotal {
					ZagChip(text: ZagRuntimeTextBridge.text("{0} used", ZagWorkspaceFormat.bytes(total)), symbol: "internaldrive")
				}
			}
		}
		.padding(isRegular ? 22 : 18)
		.frame(maxWidth: .infinity, alignment: .leading)
		.zagPane(glow: true)
	}

	private func stat(_ value: Int, _ unit: String) -> some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagHeroNumber(text: value.formatted(), size: isRegular ? 48 : 40)
			Text(ZagRuntimeTextBridge.text(unit)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
		}
		.frame(minWidth: 64, alignment: .leading)
		.accessibilityElement(children: .combine)
	}

	private var resigningChip: String {
		let n = snapshot.needsResigningCount
		return n == 1 ? ZagRuntimeTextBridge.text("1 needs re-signing") : ZagRuntimeTextBridge.text("{0} need re-signing", String(n))
	}

	private var resigningDetail: String {
		let n = snapshot.needsResigningCount
		return n == 1 ? ZagRuntimeTextBridge.text("1 needs re-signing before it can open.")
			: ZagRuntimeTextBridge.text("{0} need re-signing before they can open.", String(n))
	}

	private var storageTotal: Int64? {
		snapshot.storage.map { $0.reduce(Int64(0)) { $0 + $1.appBytes + $1.dataBytes } + snapshot.unusedBytes + snapshot.backupBytes }
	}

	// MARK: Sessions

	private var sessionsSection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Sessions"),
							subtitle: ZagRuntimeTextBridge.text("{0} of {1} sessions", String(snapshot.sessions.count), String(snapshot.sessionLimit))) {
				if !snapshot.sessions.isEmpty {
					Button(ZagRuntimeTextBridge.text("Close All"), action: actions.closeAll)
						.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
						.tint(theme)
						.disabled(!snapshot.enabled)
				}
			}
			VStack(spacing: 0) {
				ZagSegmentMeter(total: snapshot.sessionLimit, filled: snapshot.sessions.map {
					$0.state == .minimized ? ZagWorkspaceTheme.green.opacity(0.7) : $0.state == .starting ? theme : ZagWorkspaceTheme.green
				})
				.padding(16)
				if snapshot.sessions.isEmpty {
					Text(ZagRuntimeTextBridge.text("No apps are running."))
						.font(.subheadline).foregroundStyle(.secondary)
						.frame(maxWidth: .infinity, alignment: .leading)
						.padding(.horizontal, 16).padding(.bottom, 16)
				}
				ForEach(snapshot.sessions) { session in
					Divider().padding(.leading, 64)
					sessionRow(session)
				}
				if snapshot.lowMemory {
					Divider()
					Label(ZagRuntimeTextBridge.text("iOS reported memory pressure. Another app won’t open until it eases."), systemImage: "memorychip")
						.font(.footnote).foregroundStyle(ZagWorkspaceTheme.orange)
						.frame(maxWidth: .infinity, alignment: .leading).padding(16)
				}
			}
			.zagPane(radius: 22)
			.padding(.horizontal, 16)
		}
	}

	private func sessionRow(_ session: ZagWorkspaceSession) -> some View {
		ZagAdaptiveStack(spacing: 12) {
			sessionIdentity(session).layoutPriority(-1)
			Spacer(minLength: 0)
			if session.state != .starting {
				// Controls keep their full labels; the name gives way instead.
				sessionControls(session).fixedSize()
			}
		}
		.padding(.horizontal, 16).padding(.vertical, 10)
	}

	private func sessionIdentity(_ session: ZagWorkspaceSession) -> some View {
		HStack(spacing: 12) {
			session.icon.frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
			VStack(alignment: .leading, spacing: 2) {
				Text(session.appName).font(.subheadline.weight(.semibold)).lineLimit(1)
				HStack(spacing: 6) {
					ZagDot(color: ZagSessionPreview.color(session.state), dashed: session.state == .starting)
					Text(ZagSessionPreview.stateText(session)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
				}
			}
		}
	}

	private func sessionControls(_ session: ZagWorkspaceSession) -> some View {
		let title = ZagRuntimeTextBridge.text(session.state == .minimized ? "Restore" : "Resume")
		return HStack(spacing: 8) {
			Button(title) { actions.bringToFront(session.id) }
				.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, compact: true))
			if session.state == .running {
				Button { actions.minimize(session.id) } label: { Image(systemName: "minus") }
					.buttonStyle(ZagWorkspaceButtonStyle(kind: .plain, compact: true))
					.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Minimize")))
			}
			Button { actions.close(session.id) } label: { Image(systemName: "xmark") }
				.buttonStyle(ZagWorkspaceButtonStyle(kind: .plain, compact: true))
				.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Close")))
		}
	}

	// MARK: Multitasking

	private var multitaskingSection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Multitasking"))
			VStack(spacing: 0) {
				Toggle(isOn: Binding(get: { snapshot.fullScreen }, set: { actions.setFullScreen($0) })) {
					Label(ZagRuntimeTextBridge.text("Full Screen Containers"), systemImage: "arrow.up.left.and.arrow.down.right")
				}
				.padding(.horizontal, 16).frame(minHeight: 52)
				Divider().padding(.leading, 52)
				Toggle(isOn: Binding(get: { snapshot.concurrent }, set: { if $0 { confirmTrusted = true } else { actions.setConcurrent(false) } })) {
					Label {
						VStack(alignment: .leading, spacing: 2) {
							Text(ZagRuntimeTextBridge.text("Allow Multitasking"))
							Text(ZagRuntimeTextBridge.text("Experimental: two different apps with different profiles at once."))
								.font(.footnote).foregroundStyle(.secondary)
						}
					} icon: { Image(systemName: "rectangle.on.rectangle") }
				}
				.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52)
				if ZagPictureInPicture.isSupported {
					Divider().padding(.leading, 52)
					ZagAutomaticPiPToggle()
						.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52)
				}
				Divider().padding(.leading, 52)
				Button { confirmReset = true } label: {
					HStack {
						Label(ZagRuntimeTextBridge.text("Reset Window Positions"), systemImage: "macwindow")
						Spacer()
						Text(snapshot.savedWindows.formatted()).foregroundStyle(.secondary)
					}
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.disabled(snapshot.savedWindows == 0)
				.padding(.horizontal, 16).frame(minHeight: 52)
			}
			.tint(theme)
			.zagPane(radius: 22)
			.padding(.horizontal, 16)
			Text(ZagRuntimeTextBridge.text("iOS can close apps in the background or under memory pressure. Background running is not guaranteed."))
				.font(.footnote).foregroundStyle(.secondary)
				.padding(.horizontal, 32).padding(.top, 8)
		}
	}

	// MARK: Storage

	private var storageSection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Storage")) {
				Button(ZagRuntimeTextBridge.text("Measure Again")) { Task { await actions.measure() } }
					.font(.subheadline.weight(.semibold)).frame(minHeight: 44).tint(theme)
			}
			VStack(spacing: 0) {
				if let items = snapshot.storage {
					let largest = max(items.map { $0.appBytes + $0.dataBytes }.max() ?? 1, 1)
					ForEach(items) { item in
						Button { actions.manage(item.id) } label: { storageRow(item, largest: largest) }
							.buttonStyle(.plain)
						Divider().padding(.leading, 64)
					}
					totalsRow(ZagRuntimeTextBridge.text("Unused Data"), snapshot.unusedBytes,
							  detail: snapshot.unusedCount == 0 ? nil : ZagRuntimeTextBridge.text("{0} folders", String(snapshot.unusedCount))) {
						if snapshot.unusedCount > 0 {
							Button(ZagRuntimeTextBridge.text("Delete")) { confirmUnused = true }
								.buttonStyle(ZagWorkspaceButtonStyle(kind: .danger, compact: true))
								.disabled(snapshot.dataLocked)
						}
					}
					Divider().padding(.leading, 16)
					totalsRow(ZagRuntimeTextBridge.text("Automatic Backups"), snapshot.backupBytes,
							  detail: ZagRuntimeTextBridge.text("{0} files", String(snapshot.backupCount))) { EmptyView() }
				} else {
					HStack(spacing: 10) {
						ProgressView()
						Text(ZagRuntimeTextBridge.text("Measuring…")).foregroundStyle(.secondary)
					}
					.frame(maxWidth: .infinity, minHeight: 64)
				}
			}
			.zagPane(radius: 22)
			.padding(.horizontal, 16)
			Text(ZagRuntimeTextBridge.text("Sizes are measured on this device. Backups are kept in Zag Store’s own storage, not the shared runtime storage."))
				.font(.footnote).foregroundStyle(.secondary)
				.padding(.horizontal, 32).padding(.top, 8)
		}
	}

	private func storageRow(_ item: ZagWorkspaceStorageItem, largest: Int64) -> some View {
		HStack(spacing: 12) {
			item.icon.frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
			VStack(alignment: .leading, spacing: 5) {
				HStack {
					Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
					Spacer(minLength: 6)
					Text(ZagWorkspaceFormat.bytes(item.appBytes + item.dataBytes)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
				}
				GeometryReader { proxy in
					let width = proxy.size.width * CGFloat(Double(item.appBytes + item.dataBytes) / Double(largest))
					let total = max(item.appBytes + item.dataBytes, 1)
					HStack(spacing: 2) {
						Capsule().fill(theme).frame(width: max(3, width * CGFloat(Double(item.appBytes) / Double(total))))
						Capsule().fill(ZagWorkspaceTheme.green).frame(width: max(3, width * CGFloat(Double(item.dataBytes) / Double(total))))
					}
				}
				.frame(height: 6)
				.accessibilityHidden(true)
				Text(ZagRuntimeTextBridge.text("App {0} · Data {1} · {2} profiles",
											   ZagWorkspaceFormat.bytes(item.appBytes), ZagWorkspaceFormat.bytes(item.dataBytes), String(item.profileCount)))
					.font(.caption).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
			}
			Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
		}
		.padding(.horizontal, 16).padding(.vertical, 10)
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
		.accessibilityHint(Text(ZagRuntimeTextBridge.text("Manage")))
	}

	private func totalsRow<Trailing: View>(_ title: String, _ bytes: Int64, detail: String?, @ViewBuilder trailing: () -> Trailing) -> some View {
		HStack(spacing: 12) {
			VStack(alignment: .leading, spacing: 2) {
				Text(title).font(.subheadline.weight(.semibold))
				Text([ZagWorkspaceFormat.bytes(bytes), detail].compactMap { $0 }.joined(separator: " · "))
					.font(.footnote).foregroundStyle(.secondary)
			}
			Spacer(minLength: 8)
			trailing()
		}
		.padding(.horizontal, 16).frame(minHeight: 56)
	}

	// MARK: Signing and updates

	private var signingSection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Signing and Updates"))
			VStack(alignment: .leading, spacing: 0) {
				if let signed = snapshot.signedCount {
					HStack(alignment: .firstTextBaseline, spacing: 10) {
						Image(systemName: snapshot.needsResigningCount == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
							.foregroundStyle(snapshot.needsResigningCount == 0 ? ZagWorkspaceTheme.green : ZagWorkspaceTheme.orange)
						VStack(alignment: .leading, spacing: 2) {
							Text(ZagRuntimeTextBridge.text("{0} of {1} apps signed for this Zag Store", String(signed), String(snapshot.installedCount)))
								.font(.subheadline.weight(.semibold))
							if snapshot.needsResigningCount > 0 {
								Text(resigningDetail)
									.font(.footnote).foregroundStyle(.secondary)
							}
						}
						Spacer(minLength: 0)
					}
					.padding(16)
				} else {
					Text(ZagRuntimeTextBridge.text("This Zag Store’s signature can’t be read, so app signatures aren’t compared."))
						.font(.footnote).foregroundStyle(.secondary).padding(16)
				}
				if snapshot.teamIdentifier != nil || snapshot.profileExpiry != nil {
					Divider().padding(.leading, 16)
					VStack(alignment: .leading, spacing: 4) {
						if let team = snapshot.teamIdentifier {
							row(ZagRuntimeTextBridge.text("Team"), team)
						}
						if let expiry = snapshot.profileExpiry {
							row(ZagRuntimeTextBridge.text("Embedded profile"), expiry.formatted(date: .abbreviated, time: .omitted))
						}
					}
					.padding(16)
				}
				ForEach(snapshot.updates) { update in
					Divider().padding(.leading, 64)
					HStack(spacing: 12) {
						update.icon.frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
						VStack(alignment: .leading, spacing: 2) {
							Text(update.name).font(.subheadline.weight(.semibold)).lineLimit(1)
							Text("\(update.installed) → \(update.available)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
						}
						Spacer(minLength: 6)
						Button(ZagRuntimeTextBridge.text("Update")) { actions.update(update.id) }
							.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, compact: true))
							.disabled(!snapshot.enabled)
					}
					.padding(.horizontal, 16).padding(.vertical, 10)
				}
				if actions.updateAll != nil || actions.resignAll != nil || actions.refreshAll != nil {
					Divider()
					ZagFlow(spacing: 8) {
						if let updateAll = actions.updateAll {
							Button(ZagRuntimeTextBridge.text("Update All"), action: updateAll)
								.buttonStyle(ZagWorkspaceButtonStyle(kind: .primary, compact: true))
						}
						if let resignAll = actions.resignAll {
							Button(ZagRuntimeTextBridge.text("Re-sign All"), action: resignAll)
								.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, compact: true))
						}
						if let refreshAll = actions.refreshAll {
							Button(ZagRuntimeTextBridge.text("Refresh All"), action: refreshAll)
								.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, compact: true))
						}
					}
					.disabled(!snapshot.enabled)
					.padding(16)
				}
			}
			.zagPane(radius: 22)
			.padding(.horizontal, 16)
			if snapshot.refreshableCount > 0 {
				Text(ZagRuntimeTextBridge.text("Refresh All installs each app again from Zag Store, signed with the current certificate. Profiles are kept. Each app is reviewed before it installs."))
					.font(.footnote).foregroundStyle(.secondary)
					.padding(.horizontal, 32).padding(.top, 8)
			}
		}
	}

	private func row(_ title: String, _ value: String) -> some View {
		HStack {
			Text(title).font(.footnote).foregroundStyle(.secondary)
			Spacer()
			Text(value).font(.footnote.monospacedDigit())
		}
	}

	// MARK: Backups

	private var backupsSection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Backups"))
			VStack(alignment: .leading, spacing: 0) {
				HStack(spacing: 12) {
					Image(systemName: "clock.arrow.circlepath").font(.title3).foregroundStyle(theme).frame(width: 36)
					VStack(alignment: .leading, spacing: 2) {
						Text(snapshot.autoBackupApps == 1
							 ? ZagRuntimeTextBridge.text("1 app backs up before updating")
							 : ZagRuntimeTextBridge.text("{0} apps back up before updating", String(snapshot.autoBackupApps)))
							.font(.subheadline.weight(.semibold))
						Text(ZagRuntimeTextBridge.text("{0} automatic backups · {1}", String(snapshot.backupCount), ZagWorkspaceFormat.bytes(snapshot.backupBytes)))
							.font(.footnote).foregroundStyle(.secondary)
					}
					Spacer(minLength: 0)
				}
				.padding(16)
				Divider()
				ZagFlow(spacing: 8) {
					Button(ZagRuntimeTextBridge.text("Back Up All Profiles"), action: actions.backUpAll)
						.buttonStyle(ZagWorkspaceButtonStyle(kind: .primary, compact: true))
						.disabled(snapshot.dataLocked || snapshot.profileCount == 0 || !snapshot.enabled)
					if snapshot.backupCount > 0 {
						Button(ZagRuntimeTextBridge.text("Share Automatic Backups"), action: actions.shareBackups)
							.buttonStyle(ZagWorkspaceButtonStyle(kind: .tonal, compact: true))
					}
				}
				.padding(16)
				if snapshot.dataLocked {
					Text(ZagRuntimeTextBridge.text("Close running apps to back up their data."))
						.font(.footnote).foregroundStyle(.secondary)
						.padding(.horizontal, 16).padding(.bottom, 16)
				}
			}
			.zagPane(radius: 22)
			.padding(.horizontal, 16)
		}
	}

	// MARK: Memory

	private var memorySection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Memory"))
			Button { actions.memory?() } label: {
				HStack(spacing: 12) {
					Image(systemName: "memorychip").font(.title3).foregroundStyle(theme).frame(width: 36)
					VStack(alignment: .leading, spacing: 2) {
						Text(ZagRuntimeTextBridge.text("Memory Management")).font(.subheadline.weight(.semibold))
						Text(ZagRuntimeTextBridge.text("Available memory, memory capabilities and how guests started."))
							.font(.footnote).foregroundStyle(.secondary)
					}
					Spacer(minLength: 0)
					Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
				}
				.padding(16)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.zagPane(radius: 22)
			.padding(.horizontal, 16)
		}
	}
}


/// Containers setting: Picture in Picture when leaving Zag Store.
@available(iOS 16.0, *)
struct ZagAutomaticPiPToggle: View {
	@State private var on = ZagPictureInPicture.automatic
	var body: some View {
		Toggle(isOn: Binding(get: { on }, set: { on = $0; ZagPictureInPicture.automatic = $0 })) {
			Label {
				VStack(alignment: .leading, spacing: 2) {
					Text(ZagRuntimeTextBridge.text("Picture in Picture When Leaving"))
					Text(ZagRuntimeTextBridge.text("The front window continues in Picture in Picture when you leave Zag Store. It only shows the app; return to Zag Store to use it."))
						.font(.footnote).foregroundStyle(.secondary)
				}
			} icon: { Image(systemName: "pip") }
		}
	}
}
