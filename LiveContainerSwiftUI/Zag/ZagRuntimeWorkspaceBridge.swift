// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagWorkspaceRuntime.swift — real state for the Build 85 workspace views
//
//  Reads sessions from the runtime's own registry (scene controllers and the
//  dock), and performs session actions through the existing controller paths
//  (zagClose, minimizeWindow, bringMultitaskViewToFront). Nothing is
//  estimated; values without a measurement are nil.
//

import SwiftUI
import UIKit

@MainActor
@available(iOS 16.0, *)
enum ZagWorkspaceRuntime {
	/// Live sessions, in the dock's order where known.
	static func sessions() -> [ZagWorkspaceSession] {
		guard #available(iOS 16.0, *) else { return [] }
		let dock = MultitaskDockManager.existingShared?.apps ?? []
		var result: [ZagWorkspaceSession] = []
		for vc in AppSceneViewController.zagActiveControllers() {
			guard let folder = vc.dataUUID, !folder.isEmpty else { continue }
			let model = ZagHostLibrary.guests.first { $0.appInfo.relativeBundlePath == vc.bundleId }
			let profile = model?.uiContainers.first { $0.folderName == folder }?.name
			let hidden = dock.first { $0.appUUID == folder }?.view.map { $0.isHidden || $0.alpha < 0.1 } ?? false   // the dock's own rule
			let state: ZagWorkspaceSession.State = !vc.isAppRunning ? .starting : hidden ? .minimized : .running
			let memory = vc.pid > 0 ? LCLaunchDiagnostics.initialAvailableMemory(forPID: vc.pid) : 0
			let name = model.map { ZagGuestPreferences.displayName($0) } ?? (vc.bundleId ?? "App")
			result.append(ZagWorkspaceSession(
				id: folder, appID: vc.bundleId ?? "", appName: name,
				profileName: (model?.uiContainers.count ?? 0) > 1 || profile != "Default" ? profile : nil,
				state: state, startMemory: memory > 0 ? memory : nil,
				tint: model.map(tint) ?? .gray,
				icon: model.map { AnyView(ZagGuestIcon(model: $0, side: 64)) } ?? AnyView(Image(systemName: "app.fill").resizable().scaledToFit())))
		}
		let order = dock.map(\.appUUID)
		return result.sorted { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
	}

	static func bringToFront(_ folder: String) {
		guard #available(iOS 16.0, *) else { return }
		_ = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: folder)
	}

	static func minimize(_ folder: String) {
		guard #available(iOS 16.0, *), let view = MultitaskDockManager.existingShared?.apps.first(where: { $0.appUUID == folder })?.view,
			  let window = view._viewDelegate() as? DecoratedAppSceneViewController else { return }
		window.minimizeWindow()
		MultitaskDockManager.shared.zagSessionChanged()
	}

	static func close(_ folder: String) {
		guard #available(iOS 16.0, *) else { return }
		for vc in AppSceneViewController.zagActiveControllers() where vc.dataUUID == folder { vc.zagClose() }
	}

	// MARK: Icon colour

	private static var tints: [String: Color] = [:]

	/// The average colour of the app's icon (for session previews), cached.
	static func tint(_ model: LCAppModel) -> Color {
		let key = model.appInfo.relativeBundlePath ?? ""
		if let cached = tints[key] { return cached }
		var color = Color.gray
		if let icon = model.appInfo.iconIsDarkIcon(false), let average = averageColor(icon) { color = Color(uiColor: average) }
		tints[key] = color
		return color
	}

	nonisolated static func averageColor(_ image: UIImage) -> UIColor? {
		guard let cg = image.cgImage else { return nil }
		// The context owns its pixel buffer (a pointer to a Swift array is
		// only valid during the initialiser call, not for the later draw).
		guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
									  space: CGColorSpaceCreateDeviceRGB(),
									  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
		context.interpolationQuality = .medium
		context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
		guard let data = context.data else { return nil }
		let raw = data.assumingMemoryBound(to: UInt8.self)
		let pixel = [raw[0], raw[1], raw[2], raw[3]]
		let alpha = CGFloat(pixel[3]) / 255
		guard alpha > 0.05 else { return nil }
		return UIColor(red: CGFloat(pixel[0]) / 255 / alpha, green: CGFloat(pixel[1]) / 255 / alpha,
					   blue: CGFloat(pixel[2]) / 255 / alpha, alpha: 1)
	}
}
