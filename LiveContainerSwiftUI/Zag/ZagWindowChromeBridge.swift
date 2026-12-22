// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagWindowChromeBridge.swift — hosts the Build 85 window parts in the UIKit
//  window controller (integrated Zag Store only). Every action calls the
//  controller's existing methods; no guest state is read beyond the
//  session registry.
//

import SwiftUI
import UIKit

@available(iOS 16.0, *)
@MainActor
@objc public final class ZagWindowChrome: NSObject {

	/// A SwiftUI view in a container that owns its hosting controller, so the
	/// controller lives exactly as long as the view is used.
	private static func hosting<V: View>(_ view: V) -> UIView {
		ZagHostedView(controller: UIHostingController(rootView: AnyView(ZagThemeReader { view })))
	}

	private static func model(_ vc: DecoratedAppSceneViewController) -> LCAppModel? {
		ZagHostLibrary.guests.first { $0.appInfo.relativeBundlePath == vc.appSceneVC.bundleId }
	}

	private static func icon(_ vc: DecoratedAppSceneViewController) -> AnyView {
		model(vc).map { AnyView(ZagGuestIcon(model: $0, side: 30)) } ?? AnyView(Image(systemName: "app.fill").resizable().scaledToFit())
	}

	private static func name(_ vc: DecoratedAppSceneViewController) -> String {
		model(vc).map { ZagGuestPreferences.displayName($0) } ?? (vc.title ?? "App")
	}

	private static func profile(_ vc: DecoratedAppSceneViewController) -> String? {
		guard let model = model(vc), let folder = vc.appSceneVC.dataUUID else { return nil }
		return model.uiContainers.first { $0.folderName == folder }?.name
	}

	/// Other sessions this window can switch to.
	static func targets(excluding vc: DecoratedAppSceneViewController) -> [ZagWindowTarget] {
		ZagWorkspaceRuntime.sessions().filter { $0.id != vc.appSceneVC.dataUUID }.map {
			ZagWindowTarget(id: $0.id, name: $0.appName, detail: ZagSessionPreview.stateText($0), icon: $0.icon)
		}
	}

	// MARK: Floating window bar

	/// Build 88: the guest's icon and the signature-Z sliders (right group).
	@objc public static func toolsView(for vc: DecoratedAppSceneViewController) -> UIView {
		let view = hosting(ZagWindowToolsHost(window: vc, pill: false))
		view.accessibilityIdentifier = "zag-window-tools"
		view.frame = CGRect(x: 0, y: 0, width: 92, height: 44)
		return view
	}

	// MARK: Collapsed full-screen pill

	@objc public static func pill(for vc: DecoratedAppSceneViewController) -> UIView {
		let view = hosting(ZagWindowToolsHost(window: vc, pill: true))
		view.accessibilityIdentifier = "zag-window-pill"
		return view
	}

	// MARK: Options panel

	private static weak var optionsOverlay: UIView?

	@objc public static func showOptions(for vc: DecoratedAppSceneViewController) {
		optionsOverlay?.removeFromSuperview()
		guard let window = vc.view.window else { return }
		let overlay = UIControl(frame: window.bounds)
		overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		overlay.backgroundColor = UIColor.black.withAlphaComponent(0.25)
		overlay.accessibilityViewIsModal = true
		overlay.addAction(UIAction { [weak overlay] _ in overlay?.removeFromSuperview() }, for: .touchUpInside)
		let wide = vc.view.superview.map { $0.bounds.width >= 650 } ?? false
		let dismiss: () -> Void = { [weak overlay] in overlay?.removeFromSuperview() }
		let panel = hosting(ZagWindowOptions(
			layout: vc.isMaximized ? 0 : nil, wide: wide, scale: Double(vc.scaleRatio),
			applyLayout: { [weak vc] index in dismiss(); vc?.zagApplyWindowPreset(index) },
			setScale: { [weak vc] scale in vc?.zagSetScale(CGFloat(scale)); dismiss(); if let vc { showOptions(for: vc) } },
			pip: ZagPictureInPicture.isSupported
				? .init(active: ZagPictureInPicture.isActive(vc), otherWindow: ZagPictureInPicture.otherActiveTitle(than: vc),
						running: vc.appSceneVC.isAppRunning)
				: nil,
			togglePiP: { [weak vc] in dismiss(); if let vc { ZagPictureInPicture.toggle(vc) } }))
		let width = min(400, window.bounds.width - 24)
		let size = panel.sizeThatFits(CGSize(width: width, height: window.bounds.height))
		let top = window.safeAreaInsets.top + (vc.isMaximized ? 56 : 8)
		panel.frame = CGRect(x: (window.bounds.width - width) / 2, y: top, width: width, height: min(size.height, window.bounds.height - top - 12))
		panel.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin]
		overlay.addSubview(panel)
		window.addSubview(overlay)
		optionsOverlay = overlay
		UIAccessibility.post(notification: .screenChanged, argument: panel)
	}

	// MARK: Snap hint

	@objc public static func snapHint(text: String) -> UIView {
		hosting(ZagSnapHint(text: ZagRuntimeTextBridge.text(text)))
	}

	// MARK: Recovery

	@objc public static func recoveryView(for vc: DecoratedAppSceneViewController, name: String) -> UIView {
		let bundle = vc.appSceneVC.bundleId ?? ""
		let folder = vc.appSceneVC.dataUUID ?? ""
		let canReopen = ZagHostLibrary.guests.contains { $0.appInfo.relativeBundlePath == bundle } && UUID(uuidString: folder) != nil
		return hosting(ZagWindowRecovery(
			name: name,
			reopen: canReopen ? { [weak vc] in
				vc?.closeWindow()
				reopen(bundle: bundle, folder: folder)
			} : nil,
			close: { [weak vc] in vc?.closeWindow() }))
	}

	// MARK: Running overview from the dock

	@objc public static func presentOverview() {
		guard var top = MultitaskDockManager.activeKeyWindow()?.rootViewController else { return }
		while let next = top.presentedViewController { top = next }
		guard !(top is UIHostingController<AnyView> && top.view.accessibilityIdentifier == "zag-running-overview") else { return }
		let controller = UIHostingController(rootView: AnyView(ZagRunningOverviewHost()))
		controller.view.accessibilityIdentifier = "zag-running-overview"
		if let sheet = controller.sheetPresentationController {
			sheet.detents = [.medium(), .large()]
			sheet.prefersGrabberVisible = true
		}
		top.present(controller, animated: true)
	}

	/// Asks the Containers page to open the app again through the ordinary
	/// Open path (admission, verification and launch preparation all apply).
	static func reopen(bundle: String, folder: String) {
		var components = URLComponents()
		components.scheme = UserDefaults.lcAppUrlScheme()
		components.host = "livecontainer-launch"
		components.queryItems = [URLQueryItem(name: "bundle-name", value: bundle), URLQueryItem(name: "container-folder-name", value: folder)]
		guard let url = components.url else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
			DataManager.shared.model.selectedTab = .zag
			DataManager.shared.model.deepLink = url
		}
	}
}

/// The tools group reads the live session list when its menu opens.
@available(iOS 16.0, *)
private struct ZagWindowToolsHost: View {
	weak var window: DecoratedAppSceneViewController?
	let pill: Bool
	@ObservedObject private var dock = MultitaskDockManager.shared
	var body: some View {
		if let window {
			let name = ZagWindowChromeNames.name(window), profile = ZagWindowChromeNames.profile(window)
			let targets = dock.apps.count > 1 ? ZagWindowChrome.targets(excluding: window) : []
			let options: () -> Void = { [weak window] in if let window { ZagWindowChrome.showOptions(for: window) } }
			if pill {
				ZagWindowPill(name: name, icon: ZagWindowChromeNames.icon(window), profile: profile, targets: targets,
							  switchTo: { ZagWorkspaceRuntime.bringToFront($0) }, overview: { ZagWindowChrome.presentOverview() }, action: options,
							  close: { [weak window] in window?.zagCloseWindow() },
							  minimize: { [weak window] in window?.minimizeWindow() },
							  restore: { [weak window] in window?.maximizeWindow() })
			} else {
				ZagWindowTools(name: name, profile: profile, icon: ZagWindowChromeNames.icon(window), targets: targets,
							   switchTo: { ZagWorkspaceRuntime.bringToFront($0) }, overview: { ZagWindowChrome.presentOverview() }, options: options)
			}
		}
	}
}

@available(iOS 16.0, *)
@MainActor
private enum ZagWindowChromeNames {
	static func model(_ vc: DecoratedAppSceneViewController) -> LCAppModel? {
		ZagHostLibrary.guests.first { $0.appInfo.relativeBundlePath == vc.appSceneVC.bundleId }
	}
	static func name(_ vc: DecoratedAppSceneViewController) -> String {
		model(vc).map { ZagGuestPreferences.displayName($0) } ?? (vc.title ?? "App")
	}
	static func profile(_ vc: DecoratedAppSceneViewController) -> String? {
		guard let model = model(vc), model.uiContainers.count > 1, let folder = vc.appSceneVC.dataUUID else { return nil }
		return model.uiContainers.first { $0.folderName == folder }?.name
	}
	static func icon(_ vc: DecoratedAppSceneViewController) -> AnyView {
		model(vc).map { AnyView(ZagGuestIcon(model: $0, side: 30)) } ?? AnyView(Image(systemName: "app.fill").resizable().scaledToFit())
	}
}

@available(iOS 16.0, *)
final class ZagHostedView: UIView {
	private let controller: UIHostingController<AnyView>
	init(controller: UIHostingController<AnyView>) {
		self.controller = controller
		super.init(frame: .zero)
		controller.view.backgroundColor = .clear
		if #available(iOS 16.4, *) { controller.safeAreaRegions = [] }
		controller.view.translatesAutoresizingMaskIntoConstraints = true
		controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		addSubview(controller.view)
		backgroundColor = .clear
	}
	required init?(coder: NSCoder) { nil }
	override func layoutSubviews() { super.layoutSubviews(); controller.view.frame = bounds }
	override func sizeThatFits(_ size: CGSize) -> CGSize { controller.sizeThatFits(in: size) }
	override var intrinsicContentSize: CGSize { controller.view.intrinsicContentSize }
	/// Touches outside the drawn content pass through to what is below.
	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		let hit = super.hitTest(point, with: event)
		return hit === self ? nil : hit
	}
}

/// The overview presented from the dock: live, refreshed every second.
@available(iOS 16.0, *)
private struct ZagRunningOverviewHost: View {
	@Environment(\.dismiss) private var dismiss
	@ObservedObject private var pressure = ZagRuntimeMemoryPressure.shared
	@State private var tick = 0
	@State private var confirmCloseAll = false
	private var concurrent: Bool { ZagGuestSwitch.concurrentMode }
	var body: some View {
		let _ = tick
		ZagThemeReader {
			ZagRunningOverview(
				sessions: ZagWorkspaceRuntime.sessions(), sessionLimit: concurrent ? 2 : 1, experimental: concurrent,
				lowMemorySince: pressure.refusesAdditionalSession ? pressure.lastEvent.map { Date().timeIntervalSince($0) } : nil,
				actions: ZagRunningActions(
					bringToFront: { id in dismiss(); ZagWorkspaceRuntime.bringToFront(id) },
					minimize: { ZagWorkspaceRuntime.minimize($0); tick &+= 1 },
					close: { ZagWorkspaceRuntime.close($0); tick &+= 1 },
					closeAll: { confirmCloseAll = true },
					done: { dismiss() }))
		}
		.onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
			tick &+= 1
			if ZagGuestSwitch.running().isEmpty { dismiss() }
		}
		.alert(ZagRuntimeTextBridge.text("Close All Apps?"), isPresented: $confirmCloseAll) {
			Button(ZagRuntimeTextBridge.text("Close All"), role: .destructive) {
				Task { try? await ZagGuestSwitch.closeRunningGuests(opening: nil); dismiss() }
			}
			Button(ZagRuntimeTextBridge.text("Cancel"), role: .cancel) {}
		} message: {
			Text(ZagRuntimeTextBridge.text("Every running app closes. Their profile data is kept; anything not yet saved inside an app may be lost."))
		}
	}
}

/// The Build 85 dock rail with live session states.
@available(iOS 16.0, *)
struct ZagDockRailHost: View {
	@ObservedObject var dock: MultitaskDockManager
	@State private var tick = 0
	var body: some View {
		let _ = tick
		let sessions = Dictionary(ZagWorkspaceRuntime.sessions().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
		let items = dock.apps.map { app -> ZagDockItem in
			let session = sessions[app.appUUID]
			let model = ZagHostLibrary.guests.first { $0.appInfo.relativeBundlePath == session?.appID }
			return ZagDockItem(id: app.appUUID, name: session?.appName ?? app.appName, profile: session?.profileName,
							   profileKey: app.appUUID, state: session?.state ?? ((app.view.map { $0.isHidden || $0.alpha < 0.1 } ?? false) ? .minimized : .running),
							   icon: model.map { AnyView(ZagGuestIcon(model: $0, side: 46)) } ?? AnyView(DockAppIconFallback(app: app)))
		}
		let onRight = (dock.hostingController?.view.frame.midX ?? 1) > (dock.keyWindow?.bounds.width ?? 0) / 2
		ZagThemeReader {
			ZagDockRail(items: items, collapsed: dock.isCollapsed, onRight: onRight,
						select: { id in _ = dock.bringMultitaskViewToFront(uuid: id); tick &+= 1 },
						toggle: { dock.toggleDockCollapse() },
						overview: { ZagWindowChrome.presentOverview() })
		}
		.onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in tick &+= 1 }
	}
}

@available(iOS 16.0, *)
private struct DockAppIconFallback: View {
	let app: DockAppModel
	var body: some View {
		RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.quaternary)
			.overlay(Image(systemName: "app.fill").foregroundStyle(.secondary))
	}
}
