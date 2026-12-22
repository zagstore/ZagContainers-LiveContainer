// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagContainersInfo.swift — About Containers (Build 86)
//
//  The information sheet in the workspace's visual language: what
//  Containers are, profiles, signing, multitasking and the security limits,
//  then this Zag Store's identity, maintenance and open-source notices.
//  Every statement describes behaviour the runtime enforces; nothing here
//  promises memory, background time or isolation the runtime doesn't give.
//

import SwiftUI

@available(iOS 16.0, *)
struct ZagContainersInfo: View {
	let clean: () -> Void
	let licences: String
	@Environment(\.horizontalSizeClass) private var sizeClass
	@Environment(\.dynamicTypeSize) private var typeSize

	private var isRegular: Bool { sizeClass == .regular && !typeSize.isAccessibilitySize }

	var body: some View {
		ScrollView {
			ZagThemeReader {
				VStack(alignment: .leading, spacing: 0) {
					hero.padding(.horizontal, 16).padding(.top, 8)
					topics
					storeSection
					maintenanceSection
					sourceSection
					Color.clear.frame(height: 24)
				}
				.frame(maxWidth: isRegular ? 720 : .infinity, alignment: .leading)
				.frame(maxWidth: .infinity)
			}
		}
		.background(ZagThemeReader { ZagWorkspaceGround() })
		.navigationTitle(ZagRuntimeTextBridge.text("About Containers"))
		.navigationBarTitleDisplayMode(.inline)
	}

	// MARK: Hero

	private var hero: some View {
		ZagAdaptiveStack(spacing: 14) {
			artwork
			VStack(alignment: .leading, spacing: 4) {
				Text(ZagRuntimeTextBridge.text("Containers")).font(.zagRounded(.title2))
				Text(ZagRuntimeTextBridge.text("Run apps you install from Zag Store in a separate runtime, each with its own data profiles."))
					.font(.subheadline).foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
		.padding(18)
		.frame(maxWidth: .infinity, alignment: .leading)
		.zagPane(glow: true)
	}

	@ViewBuilder
	private var artwork: some View {
		if UIImage(named: "ZagContainers") != nil {
			Image("ZagContainers").resizable().scaledToFit()
				.frame(width: 64, height: 64)
				.clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
				.accessibilityHidden(true)
		}
	}

	// MARK: Topics

	private var topics: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("How Containers Work"))
			VStack(spacing: 0) {
				topic(UIImage(named: "zag.containers") != nil ? Image("zag.containers") : Image(systemName: "square.stack.3d.up"),
					  ZagRuntimeTextBridge.text("A separate runtime"),
					  ZagRuntimeTextBridge.text("Apps run in Zag Store’s Containers runtime, a separate process. They never run inside Zag Store itself, and Zag Store remains a single installed app."))
				Divider().padding(.leading, 60)
				topic(Image(systemName: "person.2"), ZagRuntimeTextBridge.text("Profiles"),
					  ZagRuntimeTextBridge.text("Each app can have several profiles: separate data folders for documents, settings and sign-ins. One profile is the default. Profiles can be backed up, restored, duplicated and erased."))
				Divider().padding(.leading, 60)
				topic(Image(systemName: "signature"), ZagRuntimeTextBridge.text("Signing"),
					  ZagRuntimeTextBridge.text("Apps must be signed for this Zag Store. Install them from Zag Store’s Apps page. After Zag Store’s certificate changes, re-sign them from Your Workspace. Containers need a signing configuration that supports them; without one, ordinary app signing still works."))
				Divider().padding(.leading, 60)
				topic(Image(systemName: "rectangle.on.rectangle"), ZagRuntimeTextBridge.text("Multitasking"),
					  ZagRuntimeTextBridge.text("One app runs at a time. With Experimental Multitasking, two different apps with different profiles can run together. iOS can close apps in the background or when memory is low; background running and extra memory are not guaranteed."))
				Divider().padding(.leading, 60)
				topic(Image(systemName: "lock.shield"), ZagRuntimeTextBridge.text("Security limits"),
					  ZagRuntimeTextBridge.text("Apps never receive Zag Store’s signing credentials, Apple ID, pairing data, private keys or certificates. Profiles separate app data, but guests share runtime storage. They are not separate iOS security sandboxes. Install only apps you trust with each other’s files."),
					  tint: ZagWorkspaceTheme.orange)
			}
			.zagPane(radius: 22)
			.padding(.horizontal, 16)
		}
	}

	private func topic(_ icon: Image, _ title: String, _ text: String, tint: Color? = nil) -> some View {
		HStack(alignment: .top, spacing: 14) {
			icon
				.font(.system(size: 18, weight: .semibold))
				.foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
				.frame(width: 30, height: 30)
				.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 4) {
				Text(title).font(.headline)
				Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
			}
			Spacer(minLength: 0)
		}
		.padding(16)
		.accessibilityElement(children: .combine)
	}

	// MARK: This Zag Store

	private var storeSection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("This Zag Store"))
			VStack(spacing: 0) {
				value(ZagRuntimeTextBridge.text("Version"), Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
				Divider().padding(.leading, 16)
				value(ZagRuntimeTextBridge.text("Team"), ZagHostIdentity.teamIdentifier)
				if let expiry = ZagHostIdentity.expirationDate {
					Divider().padding(.leading, 16)
					value(ZagRuntimeTextBridge.text("Embedded profile"), expiry.formatted(date: .abbreviated, time: .omitted))
				}
			}
			.zagPane(radius: 22)
			.padding(.horizontal, 16)
			Text(ZagRuntimeTextBridge.text("Check Signed Apps in Zag Store for the current expiry and renewal options. A refresh can extend the installed profile without changing the embedded date."))
				.font(.footnote).foregroundStyle(.secondary)
				.padding(.horizontal, 32).padding(.top, 8)
		}
	}

	private func value(_ title: String, _ value: String?) -> some View {
		HStack {
			Text(title)
			Spacer(minLength: 8)
			Text(value ?? ZagRuntimeTextBridge.text("Unknown")).foregroundStyle(.secondary).monospacedDigit()
		}
		.font(.subheadline)
		.padding(.horizontal, 16).frame(minHeight: 48)
		.accessibilityElement(children: .combine)
	}

	// MARK: Maintenance and source

	private var maintenanceSection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Maintenance"))
			Button(action: clean) {
				HStack(spacing: 12) {
					Image(systemName: "sparkles").font(.system(size: 18, weight: .semibold)).frame(width: 30)
					VStack(alignment: .leading, spacing: 2) {
						Text(ZagRuntimeTextBridge.text("Clean Up Temporary Files")).font(.subheadline.weight(.semibold))
						Text(ZagRuntimeTextBridge.text("Removes temporary transfers and exports. Installed apps and their profiles stay in place."))
							.font(.footnote).foregroundStyle(.secondary)
							.fixedSize(horizontal: false, vertical: true)
					}
					Spacer(minLength: 0)
				}
				.padding(16)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.zagPane(radius: 22)
			.padding(.horizontal, 16)
		}
	}

	private var sourceSection: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZagSectionTitle(title: ZagRuntimeTextBridge.text("Open Source"))
			VStack(spacing: 0) {
				link("LiveContainer · AGPL v3", "https://github.com/LiveContainer/LiveContainer")
				Divider().padding(.leading, 16)
				link(ZagRuntimeTextBridge.text("Zag Containers Source"), "https://github.com/zagstore/ZagStore/tree/feature/zag-containers/ZagContainers")
				Divider().padding(.leading, 16)
				NavigationLink {
					ScrollView { Text(verbatim: licences).font(.footnote).textSelection(.enabled).padding() }
						.navigationTitle(ZagRuntimeTextBridge.text("Licences and Notices"))
				} label: {
					HStack {
						Text(ZagRuntimeTextBridge.text("Licences and Notices"))
						Spacer()
						Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
					}
					.font(.subheadline)
					.padding(.horizontal, 16).frame(minHeight: 48)
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
			}
			.zagPane(radius: 22)
			.padding(.horizontal, 16)
		}
	}

	private func link(_ title: String, _ url: String) -> some View {
		Link(destination: URL(string: url)!) {
			HStack {
				Text(verbatim: title)
				Spacer()
				Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
			}
			.font(.subheadline)
			.padding(.horizontal, 16).frame(minHeight: 48)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
	}
}
