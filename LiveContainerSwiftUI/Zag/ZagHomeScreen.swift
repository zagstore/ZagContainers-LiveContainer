// SPDX-License-Identifier: AGPL-3.0-or-later
// Build 88: Add to Home Screen for container apps.
//
// Upstream LiveContainer offers a launch URL ("Copy Launch URL"), a web clip
// configuration profile with a generated icon, and a Launch App intent that
// lives in a separate LaunchAppExtension. Zag Store ships none of those
// extensions, so it keeps the same URL form (livecontainer-launch with
// bundle-name and container-folder-name) and provides:
//   - an Open Container action in Apple Shortcuts (App Intents, in the app
//     itself: no extension, no extra entitlement), which Shortcuts can add to
//     the Home Screen with the app's original icon (exported here),
//   - a strictly validated launch link on Zag Store's own install scheme.
// The upstream web clip is not offered: current iOS rejects its data: URL
// in a Safari view (it crashed in the iOS 26.5 simulator), and a local
// download through Safari could not be validated for this release.
// and every launch goes through the Containers page's existing open path
// (ZagGuestSwitch: lock and hiding rules, profile check, concurrency limit,
// memory refusal, launch claim, then runApp's signing and launch checks).
// A link names the app's folder, its bundle identifier and a profile UUID, so
// it survives Zag Store updates and guest re-signing; a removed app or
// profile is reported, never guessed.

import SwiftUI
import UIKit

extension Notification.Name {
	static let zagHomeScreenLaunch = Notification.Name("ZagStore.homeScreenLaunch")
}

enum ZagHomeScreenLink {
	static let host = "livecontainer-launch"

	enum Window: String, CaseIterable, Identifiable {
		case automatic, full, floating
		var id: String { rawValue }
		var title: String {
			switch self {
			case .automatic: return ZagRuntimeTextBridge.text("Profile Setting")
			case .full: return ZagRuntimeTextBridge.text("Full Screen")
			case .floating: return ZagRuntimeTextBridge.text("Floating Window")
			}
		}
	}

	struct Request: Equatable {
		let bundle: String
		let bundleID: String?
		let profile: String?
		let window: Window
		let link: String?
	}

	enum Resolution {
		case ready(LCAppModel, profile: String?)
		case appMissing
		case profileMissing(LCAppModel)
	}

	private static let allowed: Set<String> = ["bundle-name", "container-folder-name", "open-url", "zag-bundle-id", "zag-window"]

	/// Zag Store's own install-specific scheme (zagstore-<bundle id>), the
	/// one the host registers for itself.
	static var scheme: String { UserDefaults.lcAppUrlScheme() }

	static func url(for model: LCAppModel, profile: String?, window: Window) -> URL? {
		guard let bundle = model.appInfo.relativeBundlePath else { return nil }
		var components = URLComponents()
		components.scheme = scheme
		components.host = host
		var items = [URLQueryItem(name: "bundle-name", value: bundle)]
		if let profile { items.append(URLQueryItem(name: "container-folder-name", value: profile)) }
		if let id = model.appInfo.bundleIdentifier(), validBundleID(id) { items.append(URLQueryItem(name: "zag-bundle-id", value: id)) }
		if window != .automatic { items.append(URLQueryItem(name: "zag-window", value: window.rawValue)) }
		components.queryItems = items
		return components.url
	}

	static func claims(_ url: URL) -> Bool {
		url.scheme?.lowercased() == scheme.lowercased() && url.host?.lowercased() == host
	}

	/// Strict parse: only this Store's scheme and the launch host, no
	/// credentials, port, path or fragment, only known fields, each once, and
	/// every value checked. Nil for anything else.
	static func parse(_ url: URL) -> Request? {
		guard claims(url), url.absoluteString.utf8.count <= 8 * 1024,
			  let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
			  c.user == nil, c.password == nil, c.port == nil, c.fragment == nil,
			  c.path.isEmpty || c.path == "/" else { return nil }
		var fields: [String: String] = [:]
		for item in c.queryItems ?? [] {
			guard allowed.contains(item.name), fields[item.name] == nil, let value = item.value else { return nil }
			fields[item.name] = value
		}
		guard let bundle = fields["bundle-name"], validFolder(bundle) else { return nil }
		let profile = fields["container-folder-name"]
		if let profile, UUID(uuidString: profile) == nil { return nil }
		let bundleID = fields["zag-bundle-id"]
		if let bundleID, !validBundleID(bundleID) { return nil }
		var window = Window.automatic
		if let raw = fields["zag-window"] {
			guard let w = Window(rawValue: raw), w != .automatic else { return nil }
			window = w
		}
		var link: String?
		if let encoded = fields["open-url"] {
			guard encoded.utf8.count <= 4096, let data = Data(base64Encoded: encoded),
				  let text = String(data: data, encoding: .utf8), URL(string: text)?.scheme != nil else { return nil }
			link = text
		}
		return Request(bundle: bundle, bundleID: bundleID, profile: profile, window: window, link: link)
	}

	static func validFolder(_ name: String) -> Bool {
		!name.isEmpty && name.utf8.count <= 255 && name.hasSuffix(".app") && name != ".app"
			&& !name.contains("/") && !name.contains("\0") && !name.hasPrefix(".")
	}

	static func validBundleID(_ id: String) -> Bool {
		!id.isEmpty && id.utf8.count <= 255 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
	}

	/// The app by its folder, or (after a reinstall into another folder) by
	/// its bundle identifier; the profile must still belong to it.
	@MainActor
	static func resolve(_ request: Request) -> Resolution { resolve(request, guests: ZagHostLibrary.guests) }

	static func resolve(_ request: Request, guests: [LCAppModel]) -> Resolution {
		let model = guests.first { $0.appInfo.relativeBundlePath == request.bundle }
			?? request.bundleID.flatMap { id in guests.first { $0.appInfo.bundleIdentifier() == id } }
		guard let model else { return .appMissing }
		if let profile = request.profile, !model.uiContainers.contains(where: { $0.folderName == profile }) {
			return .profileMissing(model)
		}
		return .ready(model, profile: request.profile)
	}

	// MARK: Window preference for this one launch

	static let windowOverrideKey = "ZagStore.launchWindowOverride"

	/// Read once by the window controller (DecoratedAppSceneViewController)
	/// for the same profile within 60 seconds; otherwise ignored.
	static func prepareWindow(_ window: Window, profile: String?) {
		guard window != .automatic, let profile else {
			UserDefaults.standard.removeObject(forKey: windowOverrideKey)
			return
		}
		UserDefaults.standard.set(["folder": profile, "mode": window.rawValue, "date": Date()], forKey: windowOverrideKey)
	}

	// MARK: Delivery to the Containers page

	private(set) static var pending: URL?

	/// From onOpenURL or Shortcuts: open Apps → Containers, which hands the
	/// link to its normal open path.
	static func deliver(_ url: URL) {
		pending = url
		NotificationCenter.default.post(name: .zagHomeScreenLaunch, object: nil)
	}

	static func takePending() -> URL? {
		defer { pending = nil }
		return pending
	}

	// MARK: Exports

	static func iconPNG(for model: LCAppModel) -> Data? {
		model.appInfo.iconIsDarkIcon(false)?.pngData()
	}

}

// MARK: - Public bridge (Zag Store app target: onOpenURL, Apps page, Shortcuts)

/// What Zag Store's app target may use. The Open Container Shortcuts action
/// lives in the app target (iOS discovers App Intents there) and reaches the
/// runtime only through these calls.
public enum ZagHomeScreenBridge {
	public static let launchNotification = Notification.Name.zagHomeScreenLaunch

	public static func claims(_ url: URL) -> Bool { ZagHomeScreenLink.claims(url) }

	/// Opens Apps → Containers with this link (validated there again).
	public static func deliver(_ url: URL) { ZagHomeScreenLink.deliver(url) }

	public static func takePending() -> URL? { ZagHomeScreenLink.takePending() }

	/// Gives the link to the Containers page (its open path validates it).
	@MainActor public static func handToContainers(_ url: URL) {
		DataManager.shared.model.selectedTab = .zag
		DataManager.shared.model.deepLink = url
	}

	/// A launch link for an app folder, optional profile UUID and window
	/// ("automatic", "full" or "floating"); nil unless it passes validation.
	public static func launchURL(app: String, profile: String?, window: String) -> URL? {
		var components = URLComponents()
		components.scheme = ZagHomeScreenLink.scheme
		components.host = ZagHomeScreenLink.host
		var items = [URLQueryItem(name: "bundle-name", value: app)]
		if let profile { items.append(URLQueryItem(name: "container-folder-name", value: profile)) }
		if window != "automatic" { items.append(URLQueryItem(name: "zag-window", value: window)) }
		components.queryItems = items
		guard let url = components.url, ZagHomeScreenLink.parse(url) != nil else { return nil }
		return url
	}

	/// Visible (not hidden) guests: (app folder, name).
	@MainActor public static func apps() -> [(id: String, name: String)] {
		guests().compactMap { model in
			model.appInfo.relativeBundlePath.map { (id: $0, name: model.appInfo.displayName() ?? $0) }
		}
	}

	/// Their profiles: ("<app folder>/<profile UUID>", "App · Profile").
	@MainActor public static func profiles() -> [(id: String, name: String)] {
		guests().flatMap { model -> [(id: String, name: String)] in
			guard let folder = model.appInfo.relativeBundlePath else { return [] }
			let app = model.appInfo.displayName() ?? folder
			return model.uiContainers.map { (id: folder + "/" + $0.folderName, name: "\(app) · \($0.name)") }
		}
	}

	@MainActor private static func guests() -> [LCAppModel] {
		ZagIntegratedRuntimeBootstrap.loadInventory()
		return ZagHostLibrary.guests.filter { !$0.appInfo.isHidden }
	}
}

// MARK: - Setup sheet

struct ZagHomeScreenTarget: Identifiable {
	let id = UUID()
	let model: LCAppModel
	let profile: String?
}

@available(iOS 16.0, *)
struct ZagHomeScreenSetupView: View {
	let model: LCAppModel
	@State private var profile: String
	@State private var name: String
	@State private var window: ZagHomeScreenLink.Window = .automatic
	@State private var iconShare: URL?
	@State private var copied = false
	@Environment(\.dismiss) private var dismiss
	@Environment(\.openURL) private var openURL

	init(model: LCAppModel, profile: String?) {
		self.model = model
		let chosen = profile ?? model.uiDefaultDataFolder ?? model.uiContainers.first?.folderName ?? ""
		_profile = State(initialValue: chosen)
		let app = model.appInfo.displayName() ?? "App"
		let profileName = model.uiContainers.count > 1 ? model.uiContainers.first { $0.folderName == chosen }?.name : nil
		_name = State(initialValue: profileName.map { "\(app) (\($0))" } ?? app)
	}

	private var appName: String { model.appInfo.displayName() ?? "App" }
	private var profileValue: String? { profile.isEmpty ? nil : profile }

	var body: some View {
		NavigationStack {
			Form {
				Section {
					VStack(spacing: 10) {
						ZagGuestIcon(model: model, side: 84)
						Text(name.isEmpty ? appName : name).font(.zagRounded(.headline)).lineLimit(1)
						Text(ZagRuntimeTextBridge.text("Opens in Zag Store Containers, with the same checks as the Open button."))
							.font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
					}
					.frame(maxWidth: .infinity).padding(.vertical, 6)
					.listRowBackground(Color.clear)
				}
				Section {
					TextField(ZagRuntimeTextBridge.text("Name"), text: $name)
						.textInputAutocapitalization(.words)
					if model.uiContainers.count > 1 {
						Picker(ZagRuntimeTextBridge.text("Profile"), selection: $profile) {
							ForEach(model.uiContainers, id: \.folderName) { Text($0.name).tag($0.folderName) }
						}
					}
					Picker(ZagRuntimeTextBridge.text("Opens In"), selection: $window) {
						ForEach(ZagHomeScreenLink.Window.allCases) { Text($0.title).tag($0) }
					}
				} footer: {
					Text(ZagRuntimeTextBridge.text("If the app is already running in this profile, the shortcut brings it back."))
				}
				Section {
					Button { openURL(URL(string: "shortcuts://create-shortcut")!) } label: {
						Label(ZagRuntimeTextBridge.text("Open Shortcuts"), systemImage: "square.2.layers.3d")
					}
					Button { shareIcon() } label: {
						Label(ZagRuntimeTextBridge.text("Save App Icon"), systemImage: "square.and.arrow.down")
					}
					step(1, ZagRuntimeTextBridge.text("In a new shortcut, add the Open Container action from Zag Store."))
					step(2, ZagRuntimeTextBridge.text("Choose {0}, the profile and how it opens.", appName))
					step(3, ZagRuntimeTextBridge.text("Tap Share, then Add to Home Screen. Name it {0} and choose the saved icon.", name.isEmpty ? appName : name))
				} header: {
					Text(ZagRuntimeTextBridge.text("Add with Apple Shortcuts"))
				} footer: {
					Text(ZagRuntimeTextBridge.text("iOS lets apps add Home Screen icons only through Shortcuts. The icon opens Zag Store, which then opens the app."))
				}
				Section {
					Button { copyLink() } label: {
						Label(ZagRuntimeTextBridge.text(copied ? "Copied" : "Copy Launch Link"), systemImage: copied ? "checkmark" : "link")
					}
				} footer: {
					Text(ZagRuntimeTextBridge.text("For other launchers: opens this app and profile in Zag Store. Zag Store checks every link before opening anything."))
				}
			}
			.navigationTitle(ZagRuntimeTextBridge.text("Add to Home Screen"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .confirmationAction) { Button(ZagRuntimeTextBridge.text("Done")) { dismiss() } }
			}
			.sheet(item: Binding(get: { iconShare.map(ZagIdentifiedURL.init) }, set: { iconShare = $0?.url })) {
				ZagShareSheet(items: [$0.url])
			}
		}
	}

	private func step(_ number: Int, _ text: String) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 10) {
			Text("\(number)").font(.caption.weight(.bold)).foregroundStyle(.white)
				.frame(width: 20, height: 20).background(Circle().fill(Color.accentColor))
			Text(text).font(.subheadline).foregroundStyle(.secondary)
		}
		.accessibilityElement(children: .combine)
	}

	private func shareIcon() {
		guard let png = ZagHomeScreenLink.iconPNG(for: model) else { return }
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ZagHomeScreenIcon", isDirectory: true)
		try? FileManager.default.removeItem(at: folder)
		try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let file = folder.appendingPathComponent((name.isEmpty ? appName : name).replacingOccurrences(of: "/", with: "_") + ".png")
		guard (try? png.write(to: file, options: .atomic)) != nil else { return }
		iconShare = file
	}

	private func copyLink() {
		guard let url = ZagHomeScreenLink.url(for: model, profile: profileValue, window: window) else { return }
		UIPasteboard.general.string = url.absoluteString
		copied = true
	}
}

struct ZagIdentifiedURL: Identifiable {
	let url: URL
	var id: String { url.absoluteString }
}

struct ZagShareSheet: UIViewControllerRepresentable {
	let items: [Any]
	func makeUIViewController(context: Context) -> UIActivityViewController {
		UIActivityViewController(activityItems: items, applicationActivities: nil)
	}
	func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
