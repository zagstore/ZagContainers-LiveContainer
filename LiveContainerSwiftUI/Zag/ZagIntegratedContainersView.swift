// SPDX-License-Identifier: AGPL-3.0-or-later
// Presents the existing LiveContainer management UI inside Zag Store.

import SwiftUI
import UniformTypeIdentifiers
import UIKit

@MainActor
private enum ZagIntegratedRuntimeBootstrap {
	private(set) static var loaded = false

	static func loadInventory() {
		guard !loaded else { return }
		loaded = true
		if !LCSharedUtils.prepareIntegratedHostRuntime() {
			NSLog("[ZagRuntime] integrated host runtime state could not be prepared; launches will be refused")
		}
		let fileManager = FileManager.default
		let model = DataManager.shared.model
		var apps: [LCAppModel] = []
		var hiddenApps: [LCAppModel] = []
		var emulatorApps: [LCAppModel] = []
		var urlSchemes = Set<String>()

		do {
			try fileManager.createDirectory(at: LCPath.bundlePath, withIntermediateDirectories: true)
			for name in try fileManager.contentsOfDirectory(atPath: LCPath.bundlePath.path) where name.hasSuffix(".app") {
				let path = LCPath.bundlePath.appendingPathComponent(name)
				guard let info = LCAppInfo(bundlePath: path.path) else { continue }
				info.relativeBundlePath = name
				info.isShared = false
				let guest = LCAppModel(appInfo: info)
				if info.isHidden { hiddenApps.append(guest) }
				else {
					apps.append(guest)
					urlSchemes.formUnion((info.urlSchemes() as? [String]) ?? [])
				}
				if info.is32bitEmulator { emulatorApps.append(guest) }
			}
		} catch {
			NSLog("[ZagRuntime] Guest inventory could not be read: %@", error.localizedDescription)
		}

		model.apps = apps
		model.hiddenApps = hiddenApps
		model.arm32EmuApps = emulatorApps
		UserDefaults.lcShared().set(Array(urlSchemes), forKey: "LCGuestURLSchemes")
		model.appDataFolderNames = directoryNames(at: LCPath.dataPath)
		model.tweakFolderNames = directoryNames(at: LCPath.tweakPath).map {
			$0.hasSuffix(".disabled") ? String($0.dropLast(".disabled".count)) : $0
		}
	}

	private static func directoryNames(at url: URL) -> [String] {
		do {
			try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
			return try FileManager.default.contentsOfDirectory(atPath: url.path).filter { name in
				var isDirectory: ObjCBool = false
				return FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path, isDirectory: &isDirectory)
					&& isDirectory.boolValue
			}
		} catch {
			NSLog("[ZagRuntime] Runtime data inventory could not be read: %@", error.localizedDescription)
			return []
		}
	}
}

// Store-owned presentation components. Runtime retains inventory and all actions.
public struct ZagContainerRowPresentation {
    public let name: String
    public let subtitle: String
    public let icon: AnyView
    public let active: Bool
    public let enabled: Bool
    public let last: Bool
    public let open: () -> Void
    public let manage: () -> Void
    /// Build 84: the pill's action ("Open", "Resume", "Update" or "Install").
    public var action: String = "Open"
}

public struct ZagContainerSectionPresentation {
    public let title: String
    public let count: Int
    public let collapsed: Bool
    public let toggle: () -> Void
}

public struct ZagContainerPillPresentation {
    public let title: String
    public let name: String
    public let enabled: Bool
    public let action: () -> Void
    public init(title: String, name: String, enabled: Bool, action: @escaping () -> Void) {
        self.title = title; self.name = name; self.enabled = enabled; self.action = action
    }
}

/// An app Zag Store has imported (Build 84). The page lists it under Updates
/// when an installed guest has the same bundle identifier and an older
/// version, or under Ready to Install when no guest has it. `install` starts
/// the Store's own install flow (signing choice, review and confirmation).
public struct ZagContainerCatalogItem: Identifiable {
    public let id: String
    public let bundleIdentifier: String
    public let name: String
    public let version: String
    public let icon: AnyView
    public let install: () -> Void
    public init(id: String, bundleIdentifier: String, name: String, version: String, icon: AnyView, install: @escaping () -> Void) {
        self.id = id; self.bundleIdentifier = bundleIdentifier; self.name = name
        self.version = version; self.icon = icon; self.install = install
    }

    /// True when `version` is newer than `installed` (numeric comparison;
    /// unknown or equal versions are never reported as updates).
    public static func isNewer(_ version: String, than installed: String?) -> Bool {
        guard let installed, !installed.isEmpty, !version.isEmpty else { return false }
        return version.compare(installed, options: .numeric) == .orderedDescending
    }
}

public struct ZagContainerPagePresentation {
    public let search: Binding<String>
    public let about: Binding<Bool>
    public let row: (ZagContainerRowPresentation) -> AnyView
    public let header: (ZagContainerSectionPresentation) -> AnyView
    public let pill: (ZagContainerPillPresentation) -> AnyView
    public let list: (AnyView, Bool) -> AnyView
    /// Build 84: Store-imported apps, and a request (from the plus menu) to
    /// restore a profile backup.
    public let catalog: [ZagContainerCatalogItem]
    public let restore: Binding<Bool>
    /// Build 84: the Store's code-signature reader (signer certificate DER).
    public let signer: ((URL) -> Data?)?
    /// Build 85: install several catalog items one after another (Update All,
    /// Re-sign All). Each still goes through the Store's review and the
    /// runtime's confirmation; nothing is installed unattended.
    public var installQueue: (([String]) -> Void)? = nil
    /// Build 86: the Store's Memory Management page, pushed from Your Workspace.
    public var memory: (() -> AnyView)? = nil
    /// Build 86: the Store's shared dismissal control (circular X), applied to
    /// a sheet's content with the action that dismisses it.
    public var dismissal: ((AnyView, @escaping () -> Void) -> AnyView)? = nil
    public init(search: Binding<String>, about: Binding<Bool>,
                row: @escaping (ZagContainerRowPresentation) -> AnyView,
                header: @escaping (ZagContainerSectionPresentation) -> AnyView,
                pill: @escaping (ZagContainerPillPresentation) -> AnyView,
                list: @escaping (AnyView, Bool) -> AnyView,
                catalog: [ZagContainerCatalogItem] = [],
                restore: Binding<Bool> = .constant(false),
                signer: ((URL) -> Data?)? = nil,
                installQueue: (([String]) -> Void)? = nil,
                memory: (() -> AnyView)? = nil,
                dismissal: ((AnyView, @escaping () -> Void) -> AnyView)? = nil) {
        self.search = search; self.about = about; self.row = row
        self.header = header; self.pill = pill; self.list = list
        self.catalog = catalog; self.restore = restore; self.signer = signer
        self.installQueue = installQueue
        self.memory = memory; self.dismissal = dismissal
    }
}

/// Public management entry point for the Store's existing Apps interface.
public struct ZagIntegratedContainersView: View {
	@StateObject private var sharedModel: SharedModel

    private let pushed: Bool
    private let onImportIPA: (() -> Void)?
    private let onChooseImported: (() -> Void)?
    private let presentation: ZagContainerPagePresentation?

    public init(pushed: Bool = false, onImportIPA: (() -> Void)? = nil, onChooseImported: (() -> Void)? = nil, presentation: ZagContainerPagePresentation? = nil) {
        self.pushed = pushed
        self.onImportIPA = onImportIPA
        self.onChooseImported = onChooseImported
        self.presentation = presentation
        ZagIntegratedRuntimeBootstrap.loadInventory()
		_sharedModel = StateObject(wrappedValue: DataManager.shared.model)
	}

	public var body: some View {
#if ZAG_RUNTIME_SECURITY_LAB || ZAG_RUNTIME_LAB_LEGACY_IMPORT
		// Laboratory builds only; the two lab flags can be combined. Production
		// shows no lab row: its reports are in Settings › Diagnostics.
		VStack(spacing: 6) {
#if ZAG_RUNTIME_SECURITY_LAB
			Text(UserDefaults.standard.bool(forKey: "ZagLab.syntheticCredentialSeeded")
				 ? "Synthetic Store credential seeded for runtime-boundary test"
				 : "Synthetic Store credential seed failed")
				.font(.footnote).accessibilityIdentifier("zaglab-synthetic-credential-status")
#endif
			HStack {
#if ZAG_RUNTIME_LAB_LEGACY_IMPORT
				if ZagRuntimeLabLegacyImport.isEnabled {
					Button("Import Signed Lab Package…") { importingPackage = true }
						.buttonStyle(.bordered)
						.accessibilityIdentifier("zaglab-import-package")
				}
#endif
#if ZAG_RUNTIME_SECURITY_LAB
				ZagSecurityLabButton()
#endif
				ZagLaunchReportsButton()
			}
			ZagContainersView(pushed: pushed, onImportIPA: onImportIPA, onChooseImported: onChooseImported, presentation: presentation)
				.environmentObject(sharedModel)
		}
#if ZAG_RUNTIME_LAB_LEGACY_IMPORT
		.fileImporter(isPresented: $importingPackage, allowedContentTypes: [.data]) { result in
			// Hand the file to the standard flow: copy, full verification, then
			// an explicit confirmation before anything is installed.
			guard case .success(let url) = result else { return }
			sharedModel.selectedTab = .zag
			sharedModel.deepLink = url
		}
#endif
#else
		ZagContainersView(pushed: pushed, onImportIPA: onImportIPA, onChooseImported: onChooseImported, presentation: presentation)
			.environmentObject(sharedModel)
#endif
	}
#if ZAG_RUNTIME_LAB_LEGACY_IMPORT
	@State private var importingPackage = false
#endif
}

#if ZAG_RUNTIME_SECURITY_LAB || ZAG_RUNTIME_LAB_LEGACY_IMPORT
/// Laboratory only. Saved launch reports (Documents/ZagRuntimeDiagnostics, also
/// visible in the Files app). Read-only; reports contain stage names and
/// reasons, never credentials. Production: Settings › Diagnostics › Container
/// Diagnostics (`ZagContainerDiagnostics`).
struct ZagLaunchReportsButton: View {
	@State private var showing = false
	var body: some View {
		Button("Launch Reports") { showing = true }
			.buttonStyle(.bordered)
			.accessibilityIdentifier("zag-launch-reports")
			.sheet(isPresented: $showing) { ZagLaunchReportsView() }
	}
}

struct ZagLaunchReportsView: View {
	@Environment(\.dismiss) private var dismiss
	@State private var reports: [URL] = []
	@State private var confirmed: String? = nil

	var body: some View {
		NavigationView {
			List {
				Section {
					NavigationLink("Current Session") { ZagLaunchReportText(text: LCLaunchDiagnostics.currentReport(), title: "Current Session") }
				}
				Section {
					// Stage 3 of the report: only a person can confirm the guest is actually
					// visible and responds; lifecycle callbacks cannot.
					Button("The app is visible and responds") { LCLaunchDiagnostics.recordVisualConfirmation(true); confirmed = "Recorded: visible and responding." }
						.accessibilityIdentifier("zag-launch-confirm-visible")
					Button("The app is not visible or does not respond", role: .destructive) { LCLaunchDiagnostics.recordVisualConfirmation(false); confirmed = "Recorded: not visible or not responding." }
						.accessibilityIdentifier("zag-launch-confirm-not-visible")
					if let confirmed { Text(confirmed).font(.footnote).foregroundStyle(.secondary) }
				} header: {
					Text("Latest launch")
				} footer: {
					Text("Records what you see in the latest launch report.")
				}
				Section("Saved") {
					if reports.isEmpty { Text("No launch reports yet.").foregroundStyle(.secondary) }
					ForEach(reports, id: \.self) { url in
						NavigationLink(url.deletingPathExtension().lastPathComponent) {
							ZagLaunchReportText(text: Self.read(url), title: url.lastPathComponent)
						}
					}
				}
			}
			.navigationTitle("Launch Reports")
			.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
			.onAppear(perform: load)
		}
		.navigationViewStyle(.stack)
	}

	private func load() {
		guard let dir = LCLaunchDiagnostics.reportsDirectory() else { return }
		let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
		reports = files.filter { $0.lastPathComponent.hasPrefix("launch-") }
			.sorted { $0.lastPathComponent > $1.lastPathComponent }
	}

	static func read(_ url: URL) -> String {
		guard let data = try? Data(contentsOf: url), data.count <= 262_144 else { return "The report could not be read." }
		return String(decoding: data, as: UTF8.self)
	}
}

struct ZagLaunchReportText: View {
	let text: String
	let title: String
	var body: some View {
		ScrollView {
			Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
				.frame(maxWidth: .infinity, alignment: .leading).padding()
		}
		.navigationTitle(title)
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .primaryAction) { Button("Copy") { UIPasteboard.general.string = text } }
		}
	}
}
#endif
