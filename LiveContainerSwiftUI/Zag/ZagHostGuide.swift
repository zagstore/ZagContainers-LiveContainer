// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct ZagPrimaryAction: View {
	let title: String
	let symbol: String
	let action: () -> Void

	var body: some View {
		Button(action: action) {
			Label(title, systemImage: symbol)
				.font(.headline.bold())
				.foregroundStyle(.white)
				.padding(.horizontal, 14)
				.padding(.vertical, 10)
				.frame(maxWidth: .infinity, minHeight: 44)
				.background(LinearGradient.zagManage, in: Capsule())
		}
		.buttonStyle(.borderless)
	}
}

struct ZagStoreGuide: View {
	@Environment(\.dismiss) private var dismiss
	@State private var unavailable = false

	var body: some View {
		NavigationView {
			List {
				Section {
					Label("In Zag Store, open Apps and import an IPA.", systemImage: "square.and.arrow.down")
					Label("Touch and hold the imported app. Choose Install in Container with Apple ID or use your matching certificate.", systemImage: "hand.tap")
					Label("Check the app and version here, then confirm. To update, repeat with a newer version.", systemImage: "checkmark.circle")
				} footer: {
					Text("Updates keep your profiles. Back up important data before changing versions. Only install apps you trust with each other’s files.")
				}
				Section {
					ZagPrimaryAction(title: "Open Zag Store", symbol: "arrow.up.right") {
						// Target only the paired development build. Never fall back to a shared scheme.
						guard Bundle.main.bundleIdentifier == "app.zagstore.containers.dev",
							  let target = URL(string: "zagstore-app.zagstore.containers.storedev://apps")
						else { unavailable = true; return }
						UIApplication.shared.open(target) { opened in
							if opened { dismiss() } else { unavailable = true }
						}
					}
				}
				.listRowInsets(EdgeInsets())
				.listRowBackground(Color.clear)
			}
			.navigationTitle("Add or Update Apps")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .navigationBarTrailing) {
					if #available(iOS 16.0, *) { ZagSheetCloseButton { dismiss() } }
					else { Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel(Text("Close")) }
				}
			}
			.alert("Zag Store Unavailable", isPresented: $unavailable) {
				Button("OK", role: .cancel) {}
			} message: {
				Text("Open the matching Zag Store app manually. You can also open a signed .zagguest package from Files.")
			}
		}
		.navigationViewStyle(.stack)
	}
}

struct ZagHostAbout: View {
	/// The Store's shared dismissal control (circular X); nil outside the Store.
	var dismissal: ((AnyView, @escaping () -> Void) -> AnyView)? = nil
	let clean: () -> Void
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		Group {
			if #available(iOS 16.0, *) {
				NavigationStack { closable(AnyView(ZagContainersInfo(clean: { dismiss(); clean() }, licences: Self.licences))) }
			} else {
				NavigationView { closable(AnyView(legacyList)) }.navigationViewStyle(.stack)
			}
		}
	}

	/// Build 86: Zag Store's own circular X, never a Done button. Outside the
	/// Store (standalone runtime) the same glyph and size are drawn locally.
	private func closable(_ content: AnyView) -> AnyView {
		if let dismissal { return dismissal(content, { dismiss() }) }
		return AnyView(content.toolbar {
			ToolbarItem(placement: .navigationBarTrailing) {
				if #available(iOS 16.0, *) { ZagSheetCloseButton { dismiss() } }
				else { Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel(Text("Close")) }
			}
		})
	}

	private var legacyList: some View {
		List {
			Section {
				Text(ZagRuntimeTextBridge.text("Profiles separate app data, but guests share runtime storage. They are not separate iOS security sandboxes."))
					.foregroundStyle(.secondary)
			}
			Section {
				ZagValueRow(title: "Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown")
				ZagValueRow(title: "Team", value: ZagHostIdentity.teamIdentifier ?? "Unknown")
				if let expiry = ZagHostIdentity.expirationDate {
					ZagValueRow(title: "Embedded profile", value: expiry.formatted(date: .abbreviated, time: .omitted))
				}
			}
			Section {
				Button { dismiss(); clean() } label: { Label("Clean Up Temporary Files", systemImage: "sparkles") }
			}
		}
		.navigationTitle(LCSharedUtils.isIntegratedZagStore() ? ZagRuntimeTextBridge.text("About Containers") : "About Zag Containers")
		.navigationBarTitleDisplayMode(.inline)
	}

	private static let licences: String = {
		guard let url = Bundle.main.url(forResource: "ZagLicences", withExtension: "txt"),
			  let text = try? String(contentsOf: url, encoding: .utf8) else { return "See the source links for licences." }
		return text
	}()
}
