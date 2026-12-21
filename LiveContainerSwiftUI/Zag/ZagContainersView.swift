// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagContainersView.swift — Zag Containers host
//
//  The host's own management screen: installed apps, their data profiles,
//  backup and restore, removal, and cleanup. It also receives guests from
//  Zag Store (direct handoff or a shared .zagguest file).
//

import SwiftUI
import UniformTypeIdentifiers

struct ZagContainersView: View {
    var pushed = false
    var onImportIPA: (() -> Void)? = nil
    var onChooseImported: (() -> Void)? = nil
    var presentation: ZagContainerPagePresentation? = nil
    @AppStorage("ZagStore.containersEnabled") private var containersEnabled = true
    private var canRunGuests: Bool {
        // Read the observable preference for immediate UI updates.
        !LCSharedUtils.isIntegratedZagStore() || (containersEnabled && ZagRuntimeSharedStorage.containersHostAllowed())
    }

	@EnvironmentObject var sharedModel: SharedModel
	@State private var busy: String?
	@State private var message: (title: String, text: String)?
	@State private var resultURL: URL?
	@State private var pending: Pending?
	@State private var orphans: [ZagHostLibrary.Orphan] = []
	@State private var sizes: [String: Int64] = [:]
	@State private var recovered = false
	@State private var showGuide = false
	@State private var showAbout = false
	@State private var focusedGuest: String?
	@State private var searchText = ""
    @AppStorage("ZagStore.containers.runningCollapsed") private var runningCollapsed = false
    @AppStorage("ZagStore.containers.installedCollapsed") private var installedCollapsed = false
    @AppStorage("ZagStore.containers.unusedCollapsed") private var unusedCollapsed = false
    @AppStorage("ZagStore.containers.favoritesCollapsed") private var favoritesCollapsed = false
    @AppStorage("ZagStore.containers.favorites") private var favoriteKeys = ""
    @AppStorage("ZagStore.containers.sort") private var sortMode = "name"
    @AppStorage("ZagStore.experimentalConcurrentGuests") private var concurrentMode = false
    private var favorites: Set<String> { Set(favoriteKeys.split(separator: "\n").map(String.init)) }
    private func toggleFavorite(_ model: LCAppModel) {
        guard let name = model.appInfo.relativeBundlePath else { return }
        var selected = favorites
        if selected.contains(name) { selected.remove(name) } else { selected.insert(name) }
        favoriteKeys = selected.sorted().joined(separator: "\n")
    }
    private var effectiveSearch: String { presentation?.search.wrappedValue ?? searchText }
	@State private var activeDockProfiles: Set<String> = []

	private var shownGuests: [LCAppModel] {
		let query = effectiveSearch.trimmingCharacters(in: .whitespacesAndNewlines)
		let matched = ZagHostLibrary.guests.filter { model in
			query.isEmpty || (model.appInfo.displayName() ?? "").localizedCaseInsensitiveContains(query)
                || (model.appInfo.bundleIdentifier() ?? "").localizedCaseInsensitiveContains(query)
                || model.uiContainers.contains { $0.name.localizedCaseInsensitiveContains(query) }
		}
        if sortMode == "recent" {
            return matched.sorted { a, b in
                (a.appInfo.lastLaunched ?? Date.distantPast) > (b.appInfo.lastLaunched ?? Date.distantPast)
            }
        }
        if sortMode == "size" {
            return matched.sorted { a, b in
                (sizes[a.appInfo.relativeBundlePath ?? ""] ?? 0) > (sizes[b.appInfo.relativeBundlePath ?? ""] ?? 0)
            }
        }
        return matched
	}

	@ViewBuilder
    private var dockObserver: some View {
        if #available(iOS 16.0, *) {
            ZagDockActivityObserver { profiles in
                activeDockProfiles = profiles
            }
        } else {
            EmptyView()
        }
    }

    private func activeProfile(_ model: LCAppModel) -> String? {
        // Reading dock state invalidates SwiftUI, but process registry is authoritative.
        let tracked = activeDockProfiles
        if #available(iOS 16.0, *), LCSharedUtils.isIntegratedZagStore() {
            return AppSceneViewController.zagActiveControllers().first(where: {
                $0.bundleId == model.appInfo.relativeBundlePath && $0.isAppRunning && tracked.contains($0.dataUUID ?? "")
            })?.dataUUID
        }
		return model.uiContainers.first(where: { tracked.contains($0.folderName) })?.folderName
	}

	@State private var switchRequest: ZagGuestSwitch.Request?

    var body: some View {
        Group {
            if pushed { pageContent }
            else { NavigationView { pageContent }.navigationViewStyle(.stack) }
        }
        .background(dockObserver)
        .tint(presentation == nil ? Color.blue : Color.primary)
        .sheet(isPresented: $showGuide) { ZagStoreGuide() }
        .sheet(isPresented: presentation?.about ?? $showAbout) { ZagHostAbout { recoverNow(report: true) } }
        .overlay {
            if let busy {
                ProgressView(busy).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .alert(message?.title ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil; resultURL = nil } })) {
            if let target = resultURL {
                Button("Return to Zag Store") { UIApplication.shared.open(target) }
            }
            Button("OK") { message = nil; resultURL = nil }
        } message: { Text(message?.text ?? "") }
        .zagGuestSwitchAlert($switchRequest)
        .alert(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { discardPending() } })) {
            Button(pending?.action ?? "Install", role: pending?.warn == true ? .destructive : nil) {
                if let p = pending {
                    pending = nil
                    Task { await install(p); try? FileManager.default.removeItem(at: p.file) }
                }
            }
            Button("Cancel", role: .cancel) { discardPending() }
        } message: { Text(pending?.detail ?? "") }
        .onAppear {
            if !recovered { recovered = true; recoverNow(report: false) }
            if sharedModel.selectedTab == .zag, let link = sharedModel.deepLink {
                sharedModel.deepLink = nil
                handle(link)
            }
            if sizes.isEmpty { Task { await refresh() } }
        }
        .onChange(of: sharedModel.deepLink) { link in
            guard sharedModel.selectedTab == .zag, let link else { return }
            sharedModel.deepLink = nil
            handle(link)
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        if let presentation {
            presentation.list(AnyView(pageList), canRunGuests && busy == nil && switchRequest == nil)
        } else {
            pageList
                .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(ZagRuntimeTextBridge.text("Search Apps")))
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        if !pushed { Button { showAbout = true } label: { Label("About Zag Containers", systemImage: "info.circle") } }
                    }
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        if pushed { Button { showAbout = true } label: { Label("About Zag Containers", systemImage: "info.circle") } }
                        if pushed, let onImportIPA, let onChooseImported {
                            Menu {
                                Button { onImportIPA() } label: { Label(ZagRuntimeTextBridge.text("Import IPA"), systemImage: "folder") }
                                Button { onChooseImported() } label: { Label(ZagRuntimeTextBridge.text("Choose Imported App"), systemImage: "square.stack") }
                            } label: { Label("Add App", systemImage: "plus") }
                            .disabled(!canRunGuests || busy != nil || switchRequest != nil)
                        } else {
                            Button { showGuide = true } label: { Label("Add or Update Apps", systemImage: "plus") }
                                .disabled(!canRunGuests)
                        }
                    }
                }
        }
    }

    private var pageList: some View {
        List {
                if !canRunGuests {
                    Section {
                        Label(ZagRuntimeTextBridge.text(ZagRuntimeSharedStorage.supportsDevelopmentContainers() ? (presentation == nil ? "Zag Containers is turned off in Settings." : "Containers are turned off in Settings.") : (presentation == nil ? "Zag Containers is unavailable with this signing configuration. Ordinary app signing remains available." : "Containers are unavailable with this signing configuration. Ordinary app signing remains available.")), systemImage: "info.circle")
                        Text(ZagRuntimeTextBridge.text("Existing apps, profiles and backups are preserved."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let presentation {
                    integratedRows(presentation)
                } else {
				if canRunGuests && searchText.isEmpty && shownGuests.contains(where: { activeProfile($0) != nil }) {
					Section {
						ForEach(shownGuests.filter { activeProfile($0) != nil }, id: \.self) { model in
							HStack(spacing: 12) {
								ZagGuestIcon(model: model, side: 44)
								VStack(alignment: .leading, spacing: 3) {
									Text(model.appInfo.displayName() ?? "App").font(.headline)
									if let folder = activeProfile(model), let profile = model.uiContainers.first(where: { $0.folderName == folder }) {
										Text(profile.name).font(.subheadline).foregroundStyle(.secondary)
									}
								}
								Spacer(minLength: 8)
								ZagGuestOpenPill(title: "Resume") {
									guard let folder = activeProfile(model) else { return }
									Task { await openGuest(model, profile: folder, link: nil) }
								}
								.disabled(busy != nil || switchRequest != nil)
							}
						}
					} header: {
						Text(ZagRuntimeTextBridge.text("Active Windows"))
					}
				}
				Section {
					if ZagHostLibrary.guests.isEmpty && canRunGuests {
						VStack(spacing: 12) {
							Image(systemName: "square.stack.3d.up.fill").font(.largeTitle)
								.foregroundStyle(LinearGradient.zagManage)
							Text("Add your first app").font(.title3.bold())
                            if pushed, let onImportIPA {
                                Text(ZagRuntimeTextBridge.text("Import an IPA or choose an imported app."))
                                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                                ZagPrimaryAction(title: ZagRuntimeTextBridge.text("Import IPA"), symbol: "plus", action: onImportIPA)
                            } else {
                                Text("Prepare an app in Zag Store, then choose a profile when you open it here.")
                                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                                ZagPrimaryAction(title: "Get Started", symbol: "plus") { showGuide = true }
                            }
						}
						.padding(.vertical)
					}
					ForEach(shownGuests, id: \.self) { model in
						HStack(spacing: 10) {
                            Button {
                                focusedGuest = model.appInfo.relativeBundlePath
                            } label: {
                                HStack(spacing: 8) {
                                    ZagGuestRow(model: model, size: sizes[model.appInfo.relativeBundlePath ?? ""])
                                    if activeProfile(model) != nil {
                                        Circle().fill(Color.green).frame(width: 8, height: 8)
                                            .accessibilityLabel(Text(ZagRuntimeTextBridge.text("Active Windows")))
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .background {
                                NavigationLink(tag: model.appInfo.relativeBundlePath ?? "", selection: $focusedGuest) {
                                    ZagGuestDetailView(model: model)
                                } label: { EmptyView() }
                                .opacity(0).accessibilityHidden(true)
                            }
                            .contextMenu {
                                Button(ZagRuntimeTextBridge.text("Manage")) {
                                    focusedGuest = model.appInfo.relativeBundlePath
                                }
                                Button(ZagRuntimeTextBridge.text("Open")) {
                                    Task { await openGuest(model, profile: activeProfile(model) ?? model.uiDefaultDataFolder, link: nil) }
                                }.disabled(!canRunGuests || busy != nil || switchRequest != nil)
                            }
							ZagGuestOpenPill(title: activeProfile(model) != nil ? "Resume" : "Open") {
								Task { await openGuest(model, profile: activeProfile(model) ?? model.uiDefaultDataFolder, link: nil) }
							}
							.disabled(!canRunGuests || busy != nil || switchRequest != nil)
						}
					}
					if !searchText.isEmpty && shownGuests.isEmpty && !ZagHostLibrary.guests.isEmpty {
						Text(ZagRuntimeTextBridge.text("No matching apps")).foregroundStyle(.secondary)
					}
                } footer: {
                    if !pushed {
                        Text(ZagRuntimeTextBridge.text("Profiles separate app data, but guests share runtime storage. They are not separate iOS security sandboxes."))
                    }
                }
                }
                orphanSection

			}
            .listStyle(.plain)
            .listRowSeparator(.hidden)
            .modifier(ZagContainerPageBackground(pushed: pushed))
            .listRowBackground(Color.clear)
            .navigationTitle(presentation == nil ? "Zag Containers" : ZagRuntimeTextBridge.text("Containers"))
            .refreshable { await refresh() }
    }

    @ViewBuilder
    private func integratedRows(_ presentation: ZagContainerPagePresentation) -> some View {
        let running = canRunGuests ? shownGuests.filter { activeProfile($0) != nil } : []
        let installed = shownGuests.filter { !running.contains($0) }
        let pinned = installed.filter { favorites.contains($0.appInfo.relativeBundlePath ?? "") }
        let others = installed.filter { !pinned.contains($0) }
        if !shownGuests.isEmpty {
            Section {
                HStack {
                    if concurrentMode && canRunGuests {
                        Text(ZagRuntimeTextBridge.text("Running") + " \(ZagHostLibrary.guests.filter { activeProfile($0) != nil }.count)/2").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        Button { sortMode = "name" } label: { Label(ZagRuntimeTextBridge.text("Name"), systemImage: sortMode == "name" ? "checkmark" : "textformat") }
                        Button { sortMode = "recent" } label: { Label(ZagRuntimeTextBridge.text("Recently Used"), systemImage: sortMode == "recent" ? "checkmark" : "clock") }
                        Button { sortMode = "size"; Task { await refresh() } } label: { Label(ZagRuntimeTextBridge.text("Size"), systemImage: sortMode == "size" ? "checkmark" : "internaldrive") }
                    } label: { Label(ZagRuntimeTextBridge.text("Sort"), systemImage: "arrow.up.arrow.down").font(.subheadline) }
                }.listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
        }
        if !running.isEmpty {
            integratedSection(running, title: "Running", collapsed: $runningCollapsed, presentation: presentation)
        }
        if !pinned.isEmpty {
            integratedSection(pinned, title: "Favorites", collapsed: $favoritesCollapsed, presentation: presentation)
        }
        if !others.isEmpty {
            integratedSection(others, title: "Installed", collapsed: $installedCollapsed, presentation: presentation)
        }
        if ZagHostLibrary.guests.isEmpty && canRunGuests {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "square.stack.3d.up.fill").font(.largeTitle).foregroundStyle(.secondary)
                    Text(ZagRuntimeTextBridge.text("No Apps")).font(.title3.bold())
                    Text(ZagRuntimeTextBridge.text("Import an IPA or choose an imported app."))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if let onImportIPA {
                        Button(ZagRuntimeTextBridge.text("Import IPA"), action: onImportIPA)
                            .buttonStyle(.bordered).disabled(busy != nil || switchRequest != nil)
                    }
                }.frame(maxWidth: .infinity).padding(.vertical)
            }
        } else if !effectiveSearch.isEmpty && shownGuests.isEmpty && !ZagHostLibrary.guests.isEmpty {
            Text(ZagRuntimeTextBridge.text("No matching apps")).foregroundStyle(.secondary)
        }
    }

    private func integratedSection(_ guests: [LCAppModel], title: String, collapsed: Binding<Bool>,
                                   presentation: ZagContainerPagePresentation) -> some View {
        Section {
            presentation.header(.init(title: title, count: guests.count, collapsed: collapsed.wrappedValue,
                                      toggle: { withAnimation(.easeInOut(duration: 0.28)) { collapsed.wrappedValue.toggle() } }))
            if !collapsed.wrappedValue {
                ForEach(Array(guests.enumerated()), id: \.element) { index, model in
                    integratedRow(model, last: index == guests.count - 1, presentation: presentation)
                }
            }
        }
    }

    private func integratedRow(_ model: LCAppModel, last: Bool, presentation: ZagContainerPagePresentation) -> some View {
        let name = model.appInfo.displayName() ?? "App"
        let active = activeProfile(model) != nil
        let enabled = canRunGuests && busy == nil && switchRequest == nil
        let subtitle = [model.appInfo.version(), sizes[model.appInfo.relativeBundlePath ?? ""].map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        }, model.uiContainers.count > 1 ? "\(model.uiContainers.count) profiles" : nil].compactMap { $0 }.joined(separator: ", ")
        let open: () -> Void = {
            Task { await self.openGuest(model, profile: self.activeProfile(model) ?? model.uiDefaultDataFolder, link: nil) }
        }
        return presentation.row(.init(name: name, subtitle: subtitle,
                                      icon: AnyView(ZagGuestIcon(model: model, side: 62)),
                                      active: active, enabled: enabled, last: last,
                                      open: open, manage: { focusedGuest = model.appInfo.relativeBundlePath }))
            .contextMenu {
                Button(action: open) {
                    Label(ZagRuntimeTextBridge.text(active ? "Resume" : "Open"), systemImage: "play")
                }.disabled(!enabled)
                if model.uiContainers.count > 1 {
                    Menu {
                        ForEach(model.uiContainers, id: \.folderName) { profile in
                            Button {
                                Task { await openGuest(model, profile: profile.folderName, link: nil) }
                            } label: { Label(profile.name, systemImage: profile.folderName == model.uiDefaultDataFolder ? "checkmark.circle" : "person.crop.circle") }
                        }
                    } label: { Label(ZagRuntimeTextBridge.text("Open Profile"), systemImage: "person.2") }
                    .disabled(!enabled)
                }
                Button { toggleFavorite(model) } label: {
                    Label(ZagRuntimeTextBridge.text(favorites.contains(model.appInfo.relativeBundlePath ?? "") ? "Remove from Favorites" : "Add to Favorites"), systemImage: favorites.contains(model.appInfo.relativeBundlePath ?? "") ? "star.slash" : "star")
                }
                if let profile = activeProfile(model) {
                    Button {
                        if #available(iOS 16.0, *) {
                            for guest in ZagGuestSwitch.running() where guest.dataFolder == profile {
                                (guest.controller as? AppSceneViewController)?.zagClose()
                            }
                        }
                    } label: { Label(ZagRuntimeTextBridge.text("Close App"), systemImage: "xmark.circle") }
                }
                Button { focusedGuest = model.appInfo.relativeBundlePath } label: {
                    Label(ZagRuntimeTextBridge.text("Manage"), systemImage: "gearshape")
                }
            }
            .background {
                NavigationLink(tag: model.appInfo.relativeBundlePath ?? "", selection: $focusedGuest) {
                    ZagGuestDetailView(presentation: presentation, model: model)
                } label: { EmptyView() }
                .opacity(0).accessibilityHidden(true)
            }
    }

	@ViewBuilder
	private var orphanSection: some View {
				if !orphans.isEmpty {
				Section {
                    if let presentation {
                        presentation.header(.init(title: "Unused Data", count: orphans.count, collapsed: unusedCollapsed,
                                                  toggle: { withAnimation(.easeInOut(duration: 0.28)) { unusedCollapsed.toggle() } }))
                    }
                    if presentation == nil || !unusedCollapsed {
					ForEach(orphans) { orphan in
						HStack {
							Text(String(orphan.id.prefix(8)) + "…").font(.body.monospaced())
							Spacer()
							Text(ByteCountFormatter.string(fromByteCount: orphan.size, countStyle: .file)).foregroundStyle(.secondary)
						}
						.swipeActions {
							Button("Delete", role: .destructive) { deleteOrphan(orphan) }
						}
					}
                    }
				} header: {
                    if presentation == nil { Text("Unused Data") }
				} footer: {
					Text("Data folders that no installed app uses, for example after an app was removed outside Zag Containers. Swipe to delete.")
				}
			}

	}

	static func claims(_ url: URL) -> Bool {
		(url.scheme == UserDefaults.lcAppUrlScheme() && url.host == "livecontainer-launch") ||
			ZagHandoff.isHandoff(url) || (url.isFileURL && url.pathExtension.lowercased() == ZagGuestInstaller.fileExtension)
	}

	private func handle(_ url: URL) {
		guard busy == nil, pending == nil, message == nil, switchRequest == nil, !ZagGuestSwitch.inProgress else { return }
		showGuide = false
		showAbout = false
        presentation?.about.wrappedValue = false
		focusedGuest = nil
		if url.host == "livecontainer-launch", !url.isFileURL {
			Task { await launchShortcut(url) }
			return
		}
		if url.isFileURL {
			Task { await installFile(url) }
		} else if url.host?.lowercased() == "hello" {
			ZagHandoff.answerHello(url)
		} else if let offer = ZagHandoff.offer(from: url) {
			Task { await receive(offer) }
		} else if ZagHandoff.isHandoff(url) {
			message = ("Couldn’t Install", "The request from Zag Store was not valid. Start the installation again from Zag Store.")
		}
	}

	/// Preserve upstream launch shortcuts for installed guests and their own profiles.
	private func launchShortcut(_ url: URL) async {
		let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
		func field(_ name: String) -> String? { items.first { $0.name == name }?.value }
		guard let name = field("bundle-name"),
			  let model = ZagHostLibrary.guests.first(where: { $0.appInfo.relativeBundlePath == name }) else { return }
		let profile = field("container-folder-name")
		let link = field("open-url").flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) }
		await openGuest(model, profile: profile, link: link)
	}

	private func openGuest(_ model: LCAppModel, profile: String?, link: String?) async {
        guard canRunGuests else {
            message = ("Couldn’t Open", ZagRuntimeTextBridge.text("Zag Containers is unavailable or turned off."))
            return
        }
		guard busy == nil, switchRequest == nil, message == nil, pending == nil, !ZagGuestSwitch.inProgress else { return }
		if let profile, !model.uiContainers.contains(where: { $0.folderName == profile }) { return }
		do {
			if model.appInfo.isHidden && LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") { return }
			if (model.appInfo.isLocked || model.appInfo.isHidden) && !sharedModel.isHiddenAppUnlocked {
				guard try await LCUtils.authenticateUser() else { return }
			}
			ZagGuestSwitch.open(model, dataFolder: profile,
				ask: { switchRequest = $0 }, status: { busy = $0 },
				failure: { message = ("Couldn’t Open", $0) },
				launch: { try await model.runApp(containerFolderName: profile, urlStr: link) })
		} catch { message = ("Couldn’t Open", error.localizedDescription) }
	}

	/// A received package waiting for the user to confirm what it contains.
	struct Pending {
		let file: URL
		let review: ZagGuestInstaller.Review
		let reply: ZagReply?
		let title: String
		let detail: String
		let action: String
		var warn: Bool { review.change == .downgrade || review.change == .unknown }
	}

	private static var transferFolder: URL {
		FileManager.default.temporaryDirectory.appendingPathComponent("ZagTransfer", isDirectory: true)
	}

	private func installFile(_ url: URL) async {
        guard canRunGuests else {
            message = ("Couldn’t Install", ZagRuntimeTextBridge.text("Zag Containers is unavailable or turned off."))
            return
        }
		let scoped = url.startAccessingSecurityScopedResource()
		defer {
			if scoped { url.stopAccessingSecurityScopedResource() }
			ZagHostLibrary.recover()       // a package is single use, wherever iOS put it
		}
		let copy = Self.transferFolder.appendingPathComponent(UUID().uuidString + ".zagguest")
		do {
			try FileManager.default.createDirectory(at: Self.transferFolder, withIntermediateDirectories: true)
			try FileManager.default.copyItem(at: url, to: copy)
		} catch {
			message = ("Couldn’t Install", error.localizedDescription)
			return
		}
		confirm(copy)
	}

	private func receive(_ offer: ZagHandoff.Offer) async {
        guard canRunGuests else {
            resultURL = offer.reply.answer(["result": "failed"])
            message = ("Couldn’t Install", ZagRuntimeTextBridge.text("Zag Containers is unavailable or turned off."))
            return
        }
		let free = (try? Self.transferFolder.deletingLastPathComponent()
			.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
		guard Int64(offer.size) * 2 < free else {
			resultURL = offer.reply.answer(["result": "failed"])
			message = ("Not Enough Space", "Installing needs about \(ByteCountFormatter.string(fromByteCount: Int64(offer.size) * 2, countStyle: .file)) of free space.")
			return
		}
		busy = "Receiving from Zag Store…"
		do {
			let file = try await ZagHandoff.fetch(offer, into: Self.transferFolder)
			busy = nil
			confirm(file, reply: offer.reply)
		} catch {
			resultURL = offer.reply.answer(["result": "failed"])
			busy = nil
			message = ("Couldn’t Install", error.localizedDescription)
		}
	}

	/// Shows what the package really contains (read from its manifest, not
	/// from the link that announced it) and installs only if confirmed.
	private func confirm(_ file: URL, reply: ZagReply? = nil) {
		do {
			let review = try ZagHostLibrary.installer.inspect(package: file)
			let manifest = review.manifest
			let name = (manifest.displayName?.isEmpty == false ? manifest.displayName! : manifest.bundleIdentifier)
				.filter { !$0.isNewline }.prefix(80)
			func label(_ version: String?, _ build: String?) -> String {
				"\(version ?? "?") (build \(build ?? "?"))".filter { !$0.isNewline }
			}
			let version = label(manifest.version, manifest.build)
			let previous = label(review.installedVersion, review.installedBuild)
			let action: String
			let detail: String
			switch review.change {
			case .downgrade, .unknown:
				action = review.change == .downgrade ? "Downgrade" : "Replace Anyway"
				let reason = review.change == .downgrade ? "This version is older." : "Version order is uncertain."
				detail = "\(reason) Older code may damage saved data. Back up each profile first.\n\(previous) → \(version)"
			case .replacement:
				action = "Install"
				detail = "Replaces \(previous) with \(version). Its data is kept."
			case .new:
				action = "Install"
				detail = "Version \(version), a new app with its own data."
			}
			var notice = ""
#if ZAG_RUNTIME_LAB_LEGACY_IMPORT
			if manifest.hostIdentifier != ZagHostLibrary.installer.hostIdentifier {
				notice = "\n\nLABORATORY IMPORT: prepared by dev Zag Store for \(manifest.hostIdentifier) and sealed by this install’s own signing certificate (team \(manifest.teamIdentifier)). Install only a test app you prepared yourself."
			}
#endif
			pending = Pending(file: file, review: review, reply: reply, title: "\(action) \(name)?",
							  detail: "\(manifest.bundleIdentifier)\n\(detail)\(notice)", action: action)
		} catch {
			try? FileManager.default.removeItem(at: file)
			resultURL = reply?.answer(["result": "failed"])
			message = ("Couldn’t Install", error.localizedDescription)
		}
	}

	private func discardPending() {
		guard let p = pending else { return }
		pending = nil
		try? FileManager.default.removeItem(at: p.file)
		if let target = p.reply?.answer(["result": "cancelled"]) { UIApplication.shared.open(target) }
	}

	private func install(_ p: Pending) async {
		busy = "Installing…"
		defer { busy = nil }
		do {
			let model = try await ZagHostLibrary.install(package: p.file, approved: p.review)
			await refresh()
			resultURL = p.reply?.answer(["result": "installed"])
			message = ("Installed", "\(model.appInfo.displayName() ?? "The app") \(model.appInfo.version() ?? "") is ready.")
		} catch {
			resultURL = p.reply?.answer(["result": "failed"])
			message = ("Couldn’t Install", error.localizedDescription)
		}
	}

	private func recoverNow(report: Bool) {
		ZagHostLibrary.recover()
		orphans = ZagHostLibrary.orphans()
		if report { message = ("Cleaned Up", "Temporary and interrupted transfers were removed. Installed apps and their data were not changed.") }
	}

	private func deleteOrphan(_ orphan: ZagHostLibrary.Orphan) {
		do { try ZagHostLibrary.deleteOrphan(orphan) } catch { message = ("Couldn’t Delete", error.localizedDescription) }
		orphans = ZagHostLibrary.orphans()
	}

	private func refresh() async {
		orphans = ZagHostLibrary.orphans()
		let targets = ZagHostLibrary.guests.map { model in
			(model.appInfo.relativeBundlePath ?? "", [LCPath.bundlePath.appendingPathComponent(model.appInfo.relativeBundlePath ?? "-")]
				+ model.uiContainers.map { LCPath.dataPath.appendingPathComponent($0.folderName) })
		}
		let computed = await Task.detached(priority: .utility) {
			Dictionary(targets.map { ($0.0, $0.1.reduce(Int64(0)) { $0 + ZagHostLibrary.size(of: $1) }) }, uniquingKeysWith: { a, _ in a })
		}.value
		sizes = computed
	}
}

@available(iOS 16.0, *)
private struct ZagDockActivityObserver: View {
    @ObservedObject private var dock = MultitaskDockManager.shared
    let update: (Set<String>) -> Void

    var body: some View {
        Color.clear
            .onReceive(dock.$apps) { apps in
                update(Set(apps.map { $0.appUUID }))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct ZagContainerPageBackground: ViewModifier {
    let pushed: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.0, *), pushed { content.scrollContentBackground(.hidden) }
        else { content }
    }
}

struct ZagGuestOpenPill: View {
	let title: String
	let action: () -> Void
	@Environment(\.isEnabled) private var enabled

	var body: some View {
		Button(action: action) {
			Text(ZagRuntimeTextBridge.text(title))
				.font(.subheadline.weight(.semibold))
				.foregroundStyle(.white)
				.padding(.horizontal, 14)
				.frame(minHeight: 36)
				.background(LinearGradient.zagManage, in: Capsule())
				.frame(minHeight: 44)
				.opacity(enabled ? 1 : 0.4)
		}
		.buttonStyle(.borderless)
	}
}

struct ZagGuestRow: View {
	@ObservedObject var model: LCAppModel
	let size: Int64?

	var body: some View {
		HStack(spacing: 12) {
			ZagGuestIcon(model: model, side: 56)
			VStack(alignment: .leading, spacing: 2) {
				Text(model.appInfo.displayName() ?? "App").font(.headline)
				Text([model.appInfo.version(), size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
					  model.uiContainers.count > 1 ? "\(model.uiContainers.count) profiles" : nil]
					.compactMap { $0 }.joined(separator: ", "))
					.font(.subheadline).foregroundStyle(.secondary)
			}
		}
	}
}

struct ZagGuestIcon: View {
	let model: LCAppModel
	let side: CGFloat
	@Environment(\.colorScheme) private var appearance
	var body: some View {
		Group {
			if let icon = model.appInfo.iconIsDarkIcon(appearance == .dark) ?? model.appInfo.iconIsDarkIcon(false), icon.size.width > 0, icon.size.height > 0 {
				Image(uiImage: icon).resizable().scaledToFit()
			} else {
				ZStack {
					RoundedRectangle(cornerRadius: side * 0.225).fill(.quaternary)
					Image(systemName: "app.fill").font(.system(size: side * 0.42)).foregroundStyle(.secondary)
				}
			}
		}
		.frame(width: side, height: side)
		.clipShape(RoundedRectangle(cornerRadius: side * 0.225, style: .continuous))
	}
}

struct ZagGuestDetailView: View {
    var presentation: ZagContainerPagePresentation? = nil
    @AppStorage("ZagStore.containersEnabled") private var containersEnabled = true
    private var canRunGuests: Bool {
        // Read the observable preference for immediate UI updates.
        !LCSharedUtils.isIntegratedZagStore() || (containersEnabled && ZagRuntimeSharedStorage.containersHostAllowed())
    }

	@ObservedObject var model: LCAppModel
	@Environment(\.dismiss) private var dismiss
	@State private var message: (title: String, text: String)?
	@State private var renaming: LCContainer?
    @State private var namingProfile = false
    @State private var profileName = ""
	@State private var newName = ""
	@State private var confirmErase: LCContainer?
	@State private var confirmDelete: LCContainer?
	@State private var confirmRemove = false
	@State private var importing = false
	@State private var busy: String?
	@State private var profileSizes: [String: Int64] = [:]
	@State private var switchRequest: ZagGuestSwitch.Request?

	var body: some View {
		List {
			Section {
				HStack(spacing: 14) {
					ZagGuestIcon(model: model, side: 72)
					VStack(alignment: .leading, spacing: 3) {
						Text(model.appInfo.displayName() ?? "App").font(.title3.bold())
						Text("Version \(model.appInfo.version() ?? "?")").foregroundStyle(.secondary)

					}
				}
                defaultOpenControl
				.listRowSeparator(.hidden)
			}

			Section {
				ForEach(model.uiContainers, id: \.folderName) { container in
					HStack {
						VStack(alignment: .leading) {
							Text(container.name)
							if let size = profileSizes[container.folderName] {
								Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
							}
						}
						Spacer()
						if container.folderName == model.uiDefaultDataFolder {
							Text(ZagRuntimeTextBridge.text("Default")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
						}
                        profileOpenControl(container)
						Menu {
							profileActions(container)
                            profileWindowMenu(container)
						} label: {
							Image(systemName: "ellipsis.circle").font(.title3).frame(minWidth: 44, minHeight: 44)
						}
						.buttonStyle(.borderless)
						.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Profile Actions")))
					}
					.contentShape(Rectangle())
					 .contextMenu {
                        profileActions(container)
                        profileWindowMenu(container)
                    }
					.swipeActions { profileActions(container) }
				}
				ZagButton("New Profile", "plus") {
                    profileName = "Profile \(model.uiContainers.count + 1)"
                    namingProfile = true
                }
				ZagButton("Restore Backup…", "arrow.down.doc") { importing = true }
			} header: {
				Text("Data Profiles")
			} footer: {
				Text(ZagRuntimeTextBridge.text("The default profile opens from the app’s Open button. Use the profile menu to manage its data."))
			}

			Section {
				Button("Remove App, Keep Data", role: .destructive) { remove(keepData: true) }
				Button("Remove App and All Data", role: .destructive) { confirmRemove = true }
			} footer: {
				Text("Kept data is attached again when you reinstall this app from Zag Store. To update the app, install the new version from Zag Store: its data is kept.")
			}
		}
		.tint(presentation == nil ? Color.blue : Color.primary)
		.navigationTitle(model.appInfo.displayName() ?? "App")
		.navigationBarTitleDisplayMode(.inline)
		.overlay {
			if let busy { ProgressView(busy).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) }
		}
		.task { await loadSizes() }
		.fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: ZagDataArchive.fileExtension) ?? .data, .data]) { result in
			if case .success(let url) = result { Task { await restore(url) } }
		}
        .alert(ZagRuntimeTextBridge.text("New Profile"), isPresented: $namingProfile) {
            TextField(ZagRuntimeTextBridge.text("Name"), text: $profileName)
            Button(ZagRuntimeTextBridge.text("Create")) { addProfile() }
            Button(ZagRuntimeTextBridge.text("Cancel"), role: .cancel) {}
        }
		.alert("Rename Profile", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
			TextField("Name", text: $newName)
			Button("Rename") { if let c = renaming { ZagHostLibrary.rename(c, of: model, to: newName) }; renaming = nil }
			Button("Cancel", role: .cancel) { renaming = nil }
		}
		.alert("Erase this profile’s data?", isPresented: Binding(get: { confirmErase != nil }, set: { if !$0 { confirmErase = nil } })) {
			Button("Erase", role: .destructive) {
				if let c = confirmErase { run { try ZagHostLibrary.eraseProfile(c, of: model) } }
				confirmErase = nil
			}
			Button("Cancel", role: .cancel) { confirmErase = nil }
		} message: { Text("The app starts with empty data in this profile. This cannot be undone.") }
		.alert("Delete this profile?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
			Button("Delete", role: .destructive) {
				if let c = confirmDelete { run { try ZagHostLibrary.deleteProfile(c, of: model) } }
				confirmDelete = nil
			}
			Button("Cancel", role: .cancel) { confirmDelete = nil }
		} message: { Text("The profile and its data are deleted. This cannot be undone.") }
		.zagGuestSwitchAlert($switchRequest)
		.alert("Remove the app and all its data?", isPresented: $confirmRemove) {
			Button("Remove", role: .destructive) { remove(keepData: false) }
			Button("Cancel", role: .cancel) {}
		} message: { Text("Every profile of this app is deleted. Back up first if you want to keep anything.") }
		.alert(message?.title ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
			Button("OK") { message = nil }
		} message: { Text(message?.text ?? "") }
	}


    private func integratedOpenPill(
        _ presentation: ZagContainerPagePresentation,
        name: String,
        folder: String?
    ) -> AnyView {
        let enabled: Bool = canRunGuests && busy == nil && switchRequest == nil
        let action: () -> Void = { self.launch(folder) }
        let configuration = ZagContainerPillPresentation(
            title: "Open",
            name: name,
            enabled: enabled,
            action: action
        )
        return presentation.pill(configuration)
    }

    @ViewBuilder
    private var defaultOpenControl: some View {
        if let presentation = presentation {
            HStack {
                Spacer()
                integratedOpenPill(
                    presentation,
                    name: model.appInfo.displayName() ?? "App",
                    folder: model.uiDefaultDataFolder
                )
            }
        } else {
            ZagPrimaryAction(title: "Open", symbol: "play.fill") {
                launch(model.uiDefaultDataFolder)
            }
            .disabled(!canRunGuests)
        }
    }

    @ViewBuilder
    private func profileOpenControl(_ container: LCContainer) -> some View {
        if let presentation = presentation {
            integratedOpenPill(
                presentation,
                name: container.name,
                folder: container.folderName
            )
        } else {
            ZagGuestOpenPill(title: "Open") {
                launch(container.folderName)
            }
            .disabled(!canRunGuests || busy != nil || switchRequest != nil)
        }
    }

	@ViewBuilder
	private func profileActions(_ container: LCContainer) -> some View {
		ZagButton("Open", "play") { launch(container.folderName) }
            .disabled(!canRunGuests)
		if container.folderName != model.uiDefaultDataFolder {
			ZagButton("Make Default", "checkmark.circle") { ZagHostLibrary.makeDefault(container, of: model) }
		}
		ZagButton("Rename", "pencil") { newName = container.name; renaming = container }
		ZagButton("Back Up", "square.and.arrow.up") { Task { await backup(container) } }
        ZagButton("Duplicate Profile", "plus.square.on.square") { Task { await duplicate(container) } }
            .disabled(!canRunGuests || busy != nil)
        if #available(iOS 16.0, *), ZagGuestSwitch.running().contains(where: { $0.dataFolder == container.folderName }) {
            ZagButton("Close App", "xmark.circle") { closeProfile(container) }
        }
		ZagButton("Erase Data", "eraser") { confirmErase = container }
		if model.uiContainers.count > 1 {
			ZagButton("Delete Profile", "trash", role: .destructive) { confirmDelete = container }
		}
	}

    @ViewBuilder
    private func profileWindowMenu(_ container: LCContainer) -> some View {
        if LCSharedUtils.isIntegratedZagStore() {
            let key = "ZagStore.containerWindowMode." + container.folderName
            Menu {
                ForEach(["default", "floating", "compact", "full"], id: \.self) { mode in
                    let title = mode == "default" ? "Use Store Setting" : mode == "floating" ? "Floating Window" : mode == "compact" ? "Compact Window" : "Full Screen"
                    Button {
                        if mode == "default" { UserDefaults.standard.removeObject(forKey: key) }
                        else { UserDefaults.standard.set(mode, forKey: key) }
                    } label: {
                        Label(ZagRuntimeTextBridge.text(title), systemImage: (UserDefaults.standard.string(forKey: key) ?? "default") == mode ? "checkmark" : "rectangle")
                    }
                }
            } label: { Label(ZagRuntimeTextBridge.text("Launch Window"), systemImage: "macwindow") }
        }
    }

    private func closeProfile(_ container: LCContainer) {
        if #available(iOS 16.0, *) {
            for guest in ZagGuestSwitch.running() where guest.dataFolder == container.folderName {
                (guest.controller as? AppSceneViewController)?.zagClose()
            }
        }
    }

    private func duplicate(_ container: LCContainer) async {
        guard busy == nil, canRunGuests else { return }
        busy = ZagRuntimeTextBridge.text("Duplicating Profile…")
        defer { busy = nil }
        do {
            let copied = try await ZagHostLibrary.duplicate(container, of: model)
            message = ("Profile Duplicated", ZagRuntimeTextBridge.text("The profile’s files were copied. Keychain items are not copied; you may need to sign in again."))
            _ = copied
            await loadSizes()
        } catch {
            message = ("Couldn’t Complete", error.localizedDescription)
        }
    }

	private func run(_ body: () throws -> Void) {
		do { try body() } catch { message = ("Couldn’t Complete", error.localizedDescription) }
		Task { await loadSizes() }
	}

	private func launch(_ folder: String?) {
        guard canRunGuests else {
            message = ("Couldn’t Open", ZagRuntimeTextBridge.text("Zag Containers is unavailable or turned off."))
            return
        }
		guard busy == nil, switchRequest == nil else { return }
		ZagGuestSwitch.open(model, dataFolder: folder,
			ask: { switchRequest = $0 }, status: { busy = $0 },
			failure: { message = ("Couldn’t Open", $0) },
			launch: { try await model.runApp(containerFolderName: folder) })
	}

	private func addProfile() {
        let name = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
		run { _ = try ZagHostLibrary.addProfile(model, name: String(name.prefix(80))) }
	}

	private func backup(_ container: LCContainer) async {
		busy = "Backing up…"
		do {
			let file = try await ZagHostLibrary.backup(container, of: model)
			busy = nil
			ZagShare.present(file)
		} catch {
			busy = nil
			message = ("Couldn’t Back Up", error.localizedDescription)
		}
	}

	private func restore(_ url: URL) async {
		busy = "Restoring…"
		do {
			let container = try await ZagHostLibrary.restore(url, to: model)
			busy = nil
			message = ("Restored", "The backup was added as the profile “\(container.name)”. Use its profile menu to make it the default.")
		} catch {
			busy = nil
			message = ("Couldn’t Restore", error.localizedDescription)
		}
		await loadSizes()
	}

	private func remove(keepData: Bool) {
		do {
			try ZagHostLibrary.remove(model, keepData: keepData)
			dismiss()
		} catch {
			message = ("Couldn’t Remove", error.localizedDescription)
		}
	}

	private func loadSizes() async {
		let folders = model.uiContainers.map(\.folderName)
		profileSizes = await Task.detached(priority: .utility) {
			Dictionary(folders.map { ($0, ZagHostLibrary.size(of: LCPath.dataPath.appendingPathComponent($0))) }, uniquingKeysWith: { a, _ in a })
		}.value
	}
}

@MainActor
enum ZagShare {
	static func present(_ file: URL) {
		guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
		var top = root
		while let next = top.presentedViewController { top = next }
		let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
		controller.popoverPresentationController?.sourceView = top.view
		controller.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
		top.present(controller, animated: true)
	}
}

/// Button with a symbol, available on iOS 16.
struct ZagButton: View {
	let title: String
	let symbol: String
	var role: ButtonRole?
	let action: () -> Void
	init(_ title: String, _ symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
		self.title = title; self.symbol = symbol; self.role = role; self.action = action
	}
	var body: some View {
		Button(role: role, action: action) { Label(title, systemImage: symbol) }
	}
}

struct ZagValueRow: View {
	let title: String
	let value: String
	var body: some View {
		HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary) }
	}
}

extension View {
	/// "Close X and open Y?" with Cancel and Close and Open.
	func zagGuestSwitchAlert(_ request: Binding<ZagGuestSwitch.Request?>) -> some View {
		alert(request.wrappedValue?.title ?? "", isPresented: Binding(get: { request.wrappedValue != nil }, set: { if !$0 { request.wrappedValue = nil } })) {
			Button(ZagRuntimeTextBridge.text("Close and Open"), role: .destructive) {
				let proceed = request.wrappedValue?.proceed
				request.wrappedValue = nil
				proceed?()
			}
			Button(ZagRuntimeTextBridge.text("Cancel"), role: .cancel) { request.wrappedValue = nil }
		} message: {
			Text(request.wrappedValue?.detail ?? "")
		}
	}
}
