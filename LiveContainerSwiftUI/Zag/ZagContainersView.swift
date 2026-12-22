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
	/// Build 86: per app, the installed bundle and its profiles' data.
	@State private var storage: [String: (app: Int64, data: Int64)]?
	@State private var backupStats: (count: Int, bytes: Int64) = (0, 0)
	@State private var showDashboard = false
	@State private var dashboardGuest: String?
	@State private var showMemory = false
	@AppStorage("ZagStore.containersFullScreen") private var containersFullScreen = false
	/// Build 88: the Add to Home Screen sheet.
	@State private var homeScreenTarget: ZagHomeScreenTarget?
	@State private var recovered = false
	@State private var showGuide = false
	@State private var showAbout = false
	@State private var focusedGuest: String?
	@State private var searchText = ""
    @AppStorage("ZagStore.containers.runningCollapsed") private var runningCollapsed = false
    @AppStorage("ZagStore.containers.installedCollapsed") private var installedCollapsed = false
    @AppStorage("ZagStore.containers.unusedCollapsed") private var unusedCollapsed = false
    @AppStorage("ZagStore.containers.favoritesCollapsed") private var favoritesCollapsed = false
    @AppStorage("ZagStore.containers.recentCollapsed") private var recentCollapsed = false
    @AppStorage("ZagStore.containers.updatesCollapsed") private var updatesCollapsed = false
    @AppStorage("ZagStore.containers.readyCollapsed") private var readyCollapsed = false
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
			query.isEmpty || ZagGuestPreferences.displayName(model).localizedCaseInsensitiveContains(query)
                || (model.appInfo.displayName() ?? "").localizedCaseInsensitiveContains(query)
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
    /// Build 84: a backup chosen from the plus menu, waiting for confirmation.
    struct RestoreCandidate { let url: URL; let model: LCAppModel; let profile: String; let created: Date }
    @State private var confirmCloseAll = false
    @State private var showOverview = false
    @ObservedObject private var pressure = ZagRuntimeMemoryPressure.shared
    @State private var sessionTick = 0
    @State private var restoreCandidate: RestoreCandidate?
    private var restoreRequest: Binding<Bool> { presentation?.restore ?? .constant(false) }

    var body: some View {
        Group {
            if pushed { pageContent }
            else { NavigationView { pageContent }.navigationViewStyle(.stack) }
        }
        .background(dockObserver)
        .tint(presentation == nil ? Color.blue : Color.primary)
        .sheet(isPresented: $showGuide) { ZagStoreGuide() }
        .sheet(isPresented: $showOverview) { if #available(iOS 16.0, *) { overviewSheet } }
        .sheet(isPresented: presentation?.about ?? $showAbout) {
            ZagHostAbout(dismissal: presentation?.dismissal) { recoverNow(report: true) }
        }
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
        .fileImporter(isPresented: restoreRequest,
                      allowedContentTypes: [UTType(filenameExtension: ZagDataArchive.fileExtension) ?? .data, .data]) { result in
            guard case .success(let url) = result else { return }
            chooseRestore(url)
        }
        .alert(ZagRuntimeTextBridge.text("Close All Apps?"), isPresented: $confirmCloseAll) {
            Button(ZagRuntimeTextBridge.text("Close All"), role: .destructive) { Task { await closeAll() } }
            Button(ZagRuntimeTextBridge.text("Cancel"), role: .cancel) {}
        } message: {
            Text(ZagRuntimeTextBridge.text("Every running app closes. Their profile data is kept; anything not yet saved inside an app may be lost."))
        }
        .alert(ZagRuntimeTextBridge.text("Restore Backup?"), isPresented: Binding(
            get: { restoreCandidate != nil }, set: { if !$0 { restoreCandidate = nil } })) {
            Button(ZagRuntimeTextBridge.text("Restore")) {
                guard let candidate = restoreCandidate else { return }
                restoreCandidate = nil
                Task { await restore(candidate) }
            }
            Button(ZagRuntimeTextBridge.text("Cancel"), role: .cancel) { restoreCandidate = nil }
        } message: {
            if let candidate = restoreCandidate {
                Text(ZagRuntimeTextBridge.text("“{0}” from {1} will be added to {2} as a new profile. Existing profiles are not changed.",
                    candidate.profile, candidate.created.formatted(date: .abbreviated, time: .shortened),
                    ZagGuestPreferences.displayName(candidate.model)))
            }
        }
        .sheet(item: $homeScreenTarget) { target in
            if #available(iOS 16.0, *) { ZagHomeScreenSetupView(model: target.model, profile: target.profile) }
        }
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
            if #available(iOS 16.0, *) {
                presentation.list(AnyView(workspace(presentation)), canRunGuests && busy == nil && switchRequest == nil)
            } else {
                presentation.list(AnyView(pageList), canRunGuests && busy == nil && switchRequest == nil)
            }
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
							ZagSymbol.image("zag.containers", textStyle: .largeTitle)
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
                                Button(ZagRuntimeTextBridge.text("Add to Home Screen")) {
                                    homeScreenTarget = ZagHomeScreenTarget(model: model, profile: nil)
                                }.disabled(!canRunGuests)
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

    /// Build 84 sections. Every guest appears once, in the first section that
    /// applies: Running, Updates, Favorites, Recent, Installed. Ready to Install
    /// lists Store-imported apps that no guest has yet.
    struct Sections {
        var running: [LCAppModel] = []
        var updates: [(LCAppModel, ZagContainerCatalogItem)] = []
        var favorites: [LCAppModel] = []
        var recent: [LCAppModel] = []
        var installed: [LCAppModel] = []
        var ready: [ZagContainerCatalogItem] = []
    }
    static let recentWindow: TimeInterval = 7 * 86_400
    static let recentLimit = 4

    private func sections(_ presentation: ZagContainerPagePresentation) -> Sections {
        var result = Sections()
        let now = Date()
        let installedIDs = Set(ZagHostLibrary.guests.compactMap { $0.appInfo.bundleIdentifier() })
        for model in shownGuests {
            let path = model.appInfo.relativeBundlePath ?? ""
            if canRunGuests && activeProfile(model) != nil { result.running.append(model); continue }
            if let update = presentation.catalog
                .filter({ $0.bundleIdentifier == model.appInfo.bundleIdentifier()
                          && ZagContainerCatalogItem.isNewer($0.version, than: model.appInfo.version()) })
                .max(by: { $0.version.compare($1.version, options: .numeric) == .orderedAscending }) {
                result.updates.append((model, update)); continue
            }
            if favorites.contains(path) { result.favorites.append(model); continue }
            if sortMode == "name", result.recent.count < Self.recentLimit,
               let last = model.appInfo.lastLaunched, now.timeIntervalSince(last) < Self.recentWindow {
                result.recent.append(model); continue
            }
            result.installed.append(model)
        }
        result.recent.sort { ($0.appInfo.lastLaunched ?? .distantPast) > ($1.appInfo.lastLaunched ?? .distantPast) }
        let query = effectiveSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        result.ready = presentation.catalog.filter { item in
            !installedIDs.contains(item.bundleIdentifier) && seen.insert(item.bundleIdentifier).inserted
                && (query.isEmpty || item.name.localizedCaseInsensitiveContains(query)
                    || item.bundleIdentifier.localizedCaseInsensitiveContains(query))
        }
        return result
    }

    // MARK: Build 85 workspace

    @available(iOS 16.0, *)
    private func workspace(_ presentation: ZagContainerPagePresentation) -> some View {
        let _ = sessionTick
        let _ = activeDockProfiles
        return ScrollView {
            ZagThemeReader {
                VStack(spacing: 0) {
                    ZagWorkspaceView(snapshot: workspaceSnapshot(presentation), actions: workspaceActions(presentation))
                    unusedDataPane
                }
            }
        }
        .refreshable { await refresh() }
        .background(ZagThemeReader { ZagWorkspaceGround() })
        .navigationTitle(ZagRuntimeTextBridge.text("Containers"))
        // Build 86: tiles, cards and Manage push the app page. Build 85 set
        // focusedGuest, but only the old list rows carried the destination.
        .navigationDestination(isPresented: Binding(
            get: { focusedGuest.flatMap(guestModel) != nil },
            set: { if !$0 { focusedGuest = nil } })) {
            if let model = focusedGuest.flatMap(guestModel) {
                ZagGuestDetailView(presentation: presentation, model: model)
            }
        }
        .navigationDestination(isPresented: $showDashboard) { dashboardPage(presentation) }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            // Session states (starting, minimized) change without a dock event.
            if !activeDockProfiles.isEmpty { sessionTick &+= 1 }
        }
    }

    private func guestModel(_ id: String) -> LCAppModel? {
        ZagHostLibrary.guests.first { $0.appInfo.relativeBundlePath == id }
    }

    @available(iOS 16.0, *)
    private func workspaceSnapshot(_ presentation: ZagContainerPagePresentation) -> ZagWorkspaceSnapshot {
        let groups = sections(presentation)
        let guests = shownGuests
        let all = ZagHostLibrary.guests
        let sessions = canRunGuests ? ZagWorkspaceRuntime.sessions() : []
        let runningBundles = Set(sessions.map(\.appID))
        var snapshot = ZagWorkspaceSnapshot()
        var signed = 0, unsigned = 0, checked = presentation.signer != nil
        for model in all where checked {
            switch ZagGuestSigning.status(of: model, signer: presentation.signer) {
            case .current: signed += 1
            case .needsResigning: unsigned += 1
            default: break
            }
        }
        snapshot.apps = guests.map { model in
            let path = model.appInfo.relativeBundlePath ?? ""
            return ZagWorkspaceApp(
                id: path, name: ZagGuestPreferences.displayName(model), profileCount: model.uiContainers.count,
                size: sizes[path], favorite: favorites.contains(path), lastLaunched: model.appInfo.lastLaunched,
                needsResigning: checked && ZagGuestSigning.status(of: model, signer: presentation.signer) == .needsResigning,
                running: runningBundles.contains(path), icon: AnyView(ZagGuestIcon(model: model, side: 64)))
        }
        snapshot.sessions = sessions
        snapshot.updates = groups.updates.map { model, item in
            let path = model.appInfo.relativeBundlePath ?? ""
            return ZagWorkspaceUpdate(id: item.id, appID: path, name: ZagGuestPreferences.displayName(model),
                                      installed: model.appInfo.version() ?? "?", available: item.version,
                                      backsUpProfiles: ZagGuestPreferences.backsUpBeforeUpdate(path) ? model.uiContainers.count : nil,
                                      icon: AnyView(ZagGuestIcon(model: model, side: 64)))
        }
        snapshot.ready = groups.ready.map { ZagWorkspaceReady(id: $0.id, name: $0.name, version: $0.version, icon: $0.icon) }
        snapshot.installedCount = all.count
        snapshot.profileCount = all.reduce(0) { $0 + $1.uiContainers.count }
        snapshot.sessionLimit = concurrentMode ? 2 : 1
        snapshot.experimental = concurrentMode
        snapshot.signedCount = checked ? signed : nil
        snapshot.needsResigningCount = unsigned
        snapshot.canRun = canRunGuests
        snapshot.unavailableReason = canRunGuests ? nil : ZagRuntimeTextBridge.text(ZagRuntimeSharedStorage.supportsDevelopmentContainers()
            ? "Containers are turned off in Settings."
            : "Containers are unavailable with this signing configuration. Ordinary app signing remains available.")
        snapshot.lowMemory = pressure.refusesAdditionalSession
        snapshot.enabled = busy == nil && switchRequest == nil
        snapshot.searching = !effectiveSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return snapshot
    }

    /// Catalog items that re-sign guests whose signature is not this Store's.
    @available(iOS 16.0, *)
    private func resignItems(_ presentation: ZagContainerPagePresentation) -> [ZagContainerCatalogItem] {
        guard presentation.signer != nil else { return [] }
        return ZagHostLibrary.guests.compactMap { model in
            guard ZagGuestSigning.status(of: model, signer: presentation.signer) == .needsResigning else { return nil }
            return presentation.catalog.first { $0.bundleIdentifier == model.appInfo.bundleIdentifier() }
        }
    }

    @available(iOS 16.0, *)
    private func workspaceActions(_ presentation: ZagContainerPagePresentation) -> ZagWorkspaceActions {
        let model: (String) -> LCAppModel? = { id in ZagHostLibrary.guests.first { $0.appInfo.relativeBundlePath == id } }
        var actions = ZagWorkspaceActions()
        actions.open = { id in
            guard let model = model(id) else { return }
            Task { await openGuest(model, profile: activeProfile(model) ?? model.uiDefaultDataFolder, link: nil) }
        }
        actions.manage = { id in focusedGuest = id }
        actions.toggleFavorite = { id in if let model = model(id) { toggleFavorite(model) } }
        actions.addToHomeScreen = { id in if let model = model(id) { homeScreenTarget = ZagHomeScreenTarget(model: model, profile: nil) } }
        actions.bringToFront = { ZagWorkspaceRuntime.bringToFront($0) }
        actions.closeAll = { confirmCloseAll = true }
        actions.showOverview = { showOverview = true }
        actions.update = { id in presentation.catalog.first { $0.id == id }?.install() }
        let updates = sections(presentation).updates.map(\.1.id)
        if updates.count > 1, let queue = presentation.installQueue { actions.updateAll = { queue(updates) } }
        let resign = resignItems(presentation).map(\.id)
        if !resign.isEmpty, let queue = presentation.installQueue { actions.resignAll = { queue(resign) } }
        actions.install = { id in presentation.catalog.first { $0.id == id }?.install() }
        actions.importIPA = onImportIPA
        actions.showAbout = { presentation.about.wrappedValue = true }
        actions.showWorkspace = { showDashboard = true }
        actions.refreshSizes = { Task { await refresh() } }
        return actions
    }

    // MARK: Build 86 Your Workspace

    @available(iOS 16.0, *)
    private func dashboardPage(_ presentation: ZagContainerPagePresentation) -> some View {
        let _ = sessionTick
        let _ = activeDockProfiles
        return ScrollView {
            ZagThemeReader {
                ZagWorkspaceDashboard(snapshot: dashboardSnapshot(presentation), actions: dashboardActions(presentation))
            }
        }
        .refreshable { await refresh() }
        .background(ZagThemeReader { ZagWorkspaceGround() })
        .navigationTitle(ZagRuntimeTextBridge.text("Your Workspace"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: Binding(
            get: { dashboardGuest.flatMap(guestModel) != nil },
            set: { if !$0 { dashboardGuest = nil } })) {
            if let model = dashboardGuest.flatMap(guestModel) {
                ZagGuestDetailView(presentation: presentation, model: model)
            }
        }
        .navigationDestination(isPresented: $showMemory) {
            if let memory = presentation.memory { memory() }
        }
        .task { if storage == nil { await refresh() } }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if !activeDockProfiles.isEmpty { sessionTick &+= 1 }
        }
    }

    /// Any guest running or starting: the runtime refuses data operations.
    private var dataLocked: Bool {
        ZagHostLibrary.profileMaintenanceActive || ZagGuestSwitch.inProgress || ZagGuestSwitch.launchClaimed || !ZagGuestSwitch.running().isEmpty
    }

    /// Installed apps with a Store source, for Refresh All (re-sign every app).
    @available(iOS 16.0, *)
    private func refreshItems(_ presentation: ZagContainerPagePresentation) -> [ZagContainerCatalogItem] {
        ZagHostLibrary.guests.compactMap { model in
            presentation.catalog.filter { $0.bundleIdentifier == model.appInfo.bundleIdentifier() }
                .max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }
        }
    }

    @available(iOS 16.0, *)
    private func dashboardSnapshot(_ presentation: ZagContainerPagePresentation) -> ZagWorkspaceDashboardSnapshot {
        let workspace = workspaceSnapshot(presentation)
        let all = ZagHostLibrary.guests
        var snapshot = ZagWorkspaceDashboardSnapshot()
        snapshot.sessions = workspace.sessions
        snapshot.sessionLimit = workspace.sessionLimit
        snapshot.fullScreen = containersFullScreen
        snapshot.concurrent = concurrentMode
        snapshot.savedWindows = all.flatMap(\.uiContainers).filter { ZagGuestPreferences.windowFrame(profile: $0.folderName) != nil }.count
        if let storage {
            snapshot.storage = all.compactMap { model in
                let path = model.appInfo.relativeBundlePath ?? ""
                guard let measured = storage[path] else { return nil }
                return ZagWorkspaceStorageItem(id: path, name: ZagGuestPreferences.displayName(model), appBytes: measured.app,
                                               dataBytes: measured.data, profileCount: model.uiContainers.count,
                                               icon: AnyView(ZagGuestIcon(model: model, side: 64)))
            }.sorted { $0.appBytes + $0.dataBytes > $1.appBytes + $1.dataBytes }
        }
        snapshot.unusedBytes = orphans.reduce(0) { $0 + $1.size }
        snapshot.unusedCount = orphans.count
        snapshot.backupCount = backupStats.count
        snapshot.backupBytes = backupStats.bytes
        snapshot.backupFolderAvailable = ZagHostLibrary.automaticBackupFolder != nil
        snapshot.autoBackupApps = all.filter { ZagGuestPreferences.backsUpBeforeUpdate($0.appInfo.relativeBundlePath ?? "") }.count
        snapshot.installedCount = workspace.installedCount
        snapshot.profileCount = workspace.profileCount
        snapshot.favoriteCount = all.filter { favorites.contains($0.appInfo.relativeBundlePath ?? "") }.count
        snapshot.signedCount = workspace.signedCount
        snapshot.needsResigningCount = workspace.needsResigningCount
        snapshot.refreshableCount = presentation.installQueue == nil ? 0 : refreshItems(presentation).count
        snapshot.updates = workspace.updates
        snapshot.teamIdentifier = ZagHostIdentity.teamIdentifier
        snapshot.profileExpiry = ZagHostIdentity.expirationDate
        snapshot.canRun = workspace.canRun
        snapshot.enabled = workspace.enabled
        snapshot.dataLocked = dataLocked
        snapshot.lowMemory = workspace.lowMemory
        snapshot.memoryAvailable = presentation.memory != nil
        return snapshot
    }

    @available(iOS 16.0, *)
    private func dashboardActions(_ presentation: ZagContainerPagePresentation) -> ZagWorkspaceDashboardActions {
        let workspace = workspaceActions(presentation)
        var actions = ZagWorkspaceDashboardActions()
        actions.bringToFront = { ZagWorkspaceRuntime.bringToFront($0) }
        actions.minimize = { ZagWorkspaceRuntime.minimize($0); sessionTick &+= 1 }
        actions.close = { ZagWorkspaceRuntime.close($0); sessionTick &+= 1 }
        actions.closeAll = { confirmCloseAll = true }
        actions.setFullScreen = { containersFullScreen = $0 }
        actions.setConcurrent = { concurrentMode = $0 }
        actions.resetWindows = {
            for container in ZagHostLibrary.guests.flatMap(\.uiContainers) {
                ZagGuestPreferences.setWindowFrame(nil, profile: container.folderName)
            }
            sessionTick &+= 1
        }
        actions.manage = { dashboardGuest = $0 }
        actions.deleteUnused = {
            for orphan in orphans { deleteOrphan(orphan) }
            Task { await refresh() }
        }
        actions.backUpAll = { Task { await backUpEverything() } }
        actions.shareBackups = {
            let files = ZagHostLibrary.guests.flatMap { ZagHostLibrary.automaticBackups($0) }
            if !files.isEmpty { ZagShare.present(files) }
        }
        actions.update = workspace.update
        actions.updateAll = workspace.updateAll
        actions.resignAll = workspace.resignAll
        let refreshIDs = refreshItems(presentation).map(\.id)
        if !refreshIDs.isEmpty, let queue = presentation.installQueue { actions.refreshAll = { queue(refreshIDs) } }
        actions.measure = { await self.refresh() }
        if presentation.memory != nil { actions.memory = { showMemory = true } }
        return actions
    }

    /// Every profile of every app, one archive each, offered together in the
    /// share sheet. Refused while any guest runs or starts.
    private func backUpEverything() async {
        guard busy == nil, !dataLocked else { return }
        var files: [URL] = []
        for model in ZagHostLibrary.guests {
            for container in model.uiContainers {
                busy = ZagRuntimeTextBridge.text("Backing up “{0}”…", container.name)
                do { files.append(try await ZagHostLibrary.backup(container, of: model)) }
                catch {
                    busy = nil
                    message = (ZagRuntimeTextBridge.text("Couldn’t Back Up"), error.localizedDescription)
                    return
                }
            }
        }
        busy = nil
        if !files.isEmpty { ZagShare.present(files) }
    }

    @available(iOS 16.0, *)
    private var overviewSheet: some View {
        ZagThemeReader {
            ZagRunningOverview(
                sessions: ZagWorkspaceRuntime.sessions(), sessionLimit: concurrentMode ? 2 : 1, experimental: concurrentMode,
                lowMemorySince: pressure.refusesAdditionalSession ? pressure.lastEvent.map { Date().timeIntervalSince($0) } : nil,
                actions: ZagRunningActions(
                    bringToFront: { id in showOverview = false; ZagWorkspaceRuntime.bringToFront(id) },
                    minimize: { ZagWorkspaceRuntime.minimize($0); sessionTick &+= 1 },
                    close: { ZagWorkspaceRuntime.close($0); sessionTick &+= 1 },
                    closeAll: { showOverview = false; confirmCloseAll = true },
                    done: { showOverview = false }))
            .id(sessionTick)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in sessionTick &+= 1 }
    }

    @available(iOS 16.0, *)
    @ViewBuilder
    private var unusedDataPane: some View {
        if !orphans.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ZagSectionTitle(title: ZagRuntimeTextBridge.text("Unused Data"),
                                subtitle: ZagRuntimeTextBridge.text("Data folders that no installed app uses."))
                VStack(spacing: 0) {
                    ForEach(orphans) { orphan in
                        HStack {
                            Text(String(orphan.id.prefix(8)) + "…").font(.body.monospaced())
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: orphan.size, countStyle: .file)).foregroundStyle(.secondary)
                            Button(role: .destructive) { deleteOrphan(orphan) } label: {
                                Image(systemName: "trash").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(Text(ZagRuntimeTextBridge.text("Delete")))
                        }
                        .padding(.leading, 16).padding(.trailing, 4)
                        .frame(minHeight: 52)
                    }
                }
                .zagPane(radius: 22)
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 24)
        }
    }

    @ViewBuilder
    private func integratedRows(_ presentation: ZagContainerPagePresentation) -> some View {
        let groups = sections(presentation)
        if !shownGuests.isEmpty {
            Section {
                HStack {
                    if concurrentMode && canRunGuests {
                        Text(ZagRuntimeTextBridge.text("Running") + " \(groups.running.count)/2").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !groups.running.isEmpty {
                        Button { confirmCloseAll = true } label: {
                            Label(ZagRuntimeTextBridge.text("Close All"), systemImage: "xmark.circle").font(.subheadline)
                        }
                        .buttonStyle(.borderless)
                        .disabled(busy != nil || switchRequest != nil)
                        .padding(.trailing, 12)
                    }
                    Menu {
                        Button { sortMode = "name" } label: { Label(ZagRuntimeTextBridge.text("Name"), systemImage: sortMode == "name" ? "checkmark" : "textformat") }
                        Button { sortMode = "recent" } label: { Label(ZagRuntimeTextBridge.text("Recently Used"), systemImage: sortMode == "recent" ? "checkmark" : "clock") }
                        Button { sortMode = "size"; Task { await refresh() } } label: { Label(ZagRuntimeTextBridge.text("Size"), systemImage: sortMode == "size" ? "checkmark" : "internaldrive") }
                    } label: { Label(ZagRuntimeTextBridge.text("Sort"), systemImage: "arrow.up.arrow.down").font(.subheadline) }
                }.listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
        }
        if !groups.running.isEmpty {
            integratedSection(groups.running, title: "Running", collapsed: $runningCollapsed, presentation: presentation)
        }
        if !groups.updates.isEmpty {
            Section {
                presentation.header(.init(title: "Updates", count: groups.updates.count, collapsed: updatesCollapsed,
                                          toggle: { withAnimation(.easeInOut(duration: 0.28)) { updatesCollapsed.toggle() } }))
                if !updatesCollapsed {
                    ForEach(Array(groups.updates.enumerated()), id: \.element.0) { index, pair in
                        integratedRow(pair.0, last: index == groups.updates.count - 1, presentation: presentation, update: pair.1)
                    }
                }
            }
        }
        if !groups.favorites.isEmpty {
            integratedSection(groups.favorites, title: "Favorites", collapsed: $favoritesCollapsed, presentation: presentation)
        }
        if !groups.recent.isEmpty {
            integratedSection(groups.recent, title: "Recent", collapsed: $recentCollapsed, presentation: presentation)
        }
        if !groups.installed.isEmpty {
            integratedSection(groups.installed, title: "Installed", collapsed: $installedCollapsed, presentation: presentation)
        }
        if !groups.ready.isEmpty && canRunGuests {
            Section {
                presentation.header(.init(title: "Ready to Install", count: groups.ready.count, collapsed: readyCollapsed,
                                          toggle: { withAnimation(.easeInOut(duration: 0.28)) { readyCollapsed.toggle() } }))
                if !readyCollapsed {
                    ForEach(Array(groups.ready.enumerated()), id: \.element.id) { index, item in
                        presentation.row(.init(name: item.name, subtitle: item.version, icon: item.icon,
                                               active: false, enabled: busy == nil && switchRequest == nil,
                                               last: index == groups.ready.count - 1,
                                               open: item.install, manage: item.install, action: "Install"))
                    }
                }
            }
        }
        if ZagHostLibrary.guests.isEmpty && canRunGuests && groups.ready.isEmpty {
            Section {
                VStack(spacing: 12) {
                    ZagSymbol.image("zag.containers", textStyle: .largeTitle).foregroundStyle(.secondary)
                    Text(ZagRuntimeTextBridge.text("No Apps")).font(.title3.bold())
                    Text(ZagRuntimeTextBridge.text("Import an IPA or choose an imported app."))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if let onImportIPA {
                        Button(ZagRuntimeTextBridge.text("Import IPA"), action: onImportIPA)
                            .buttonStyle(.bordered).disabled(busy != nil || switchRequest != nil)
                    }
                }.frame(maxWidth: .infinity).padding(.vertical)
            }
        } else if !effectiveSearch.isEmpty && shownGuests.isEmpty && groups.ready.isEmpty && !ZagHostLibrary.guests.isEmpty {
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

    private func integratedRow(_ model: LCAppModel, last: Bool, presentation: ZagContainerPagePresentation,
                               update: ZagContainerCatalogItem? = nil) -> some View {
        let name = ZagGuestPreferences.displayName(model)
        let active = activeProfile(model) != nil
        let enabled = canRunGuests && busy == nil && switchRequest == nil
        let version = update.map { ZagRuntimeTextBridge.text("{0} → {1}", model.appInfo.version() ?? "", $0.version) } ?? model.appInfo.version()
        let signing = ZagGuestSigning.status(of: model, signer: presentation.signer)
        let subtitle = [signing == .needsResigning ? ZagRuntimeTextBridge.text(signing.title) : nil, version, sizes[model.appInfo.relativeBundlePath ?? ""].map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        }, model.uiContainers.count > 1 ? ZagRuntimeTextBridge.text("{0} profiles", String(model.uiContainers.count)) : nil].compactMap { $0 }.joined(separator: ", ")
        let open: () -> Void = {
            Task { await self.openGuest(model, profile: self.activeProfile(model) ?? model.uiDefaultDataFolder, link: nil) }
        }
        return presentation.row(.init(name: name, subtitle: subtitle,
                                      icon: AnyView(ZagGuestIcon(model: model, side: 62)),
                                      active: active, enabled: enabled, last: last,
                                      open: update?.install ?? open, manage: { focusedGuest = model.appInfo.relativeBundlePath },
                                      action: update != nil ? "Update" : active ? "Resume" : "Open"))
            .contextMenu {
                Button(action: open) {
                    Label(ZagRuntimeTextBridge.text(active ? "Resume" : "Open"), systemImage: "play")
                }.disabled(!enabled)
                if let update {
                    Button(action: update.install) {
                        Label(ZagRuntimeTextBridge.text("Update"), systemImage: "arrow.down.circle")
                    }.disabled(!enabled)
                }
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
                Button { homeScreenTarget = ZagHomeScreenTarget(model: model, profile: nil) } label: {
                    Label(ZagRuntimeTextBridge.text("Add to Home Screen"), systemImage: "plus.app")
                }.disabled(!enabled)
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

    /// Reads only the backup's validated manifest to find its app; nothing is
    /// restored until the user confirms.
    private func chooseRestore(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let manifest = try ZagDataArchive.manifest(of: url)
            guard let model = ZagHostLibrary.guests.first(where: { $0.appInfo.bundleIdentifier() == manifest.bundleIdentifier }) else {
                message = (ZagRuntimeTextBridge.text("Couldn’t Restore"),
                           ZagRuntimeTextBridge.text("Install {0} in Containers first, then restore its backup.", manifest.bundleIdentifier))
                return
            }
            restoreCandidate = .init(url: url, model: model, profile: manifest.profileName, created: manifest.created)
        } catch {
            message = (ZagRuntimeTextBridge.text("Couldn’t Restore"), error.localizedDescription)
        }
    }

    private func closeAll() async {
        guard busy == nil, !ZagGuestSwitch.inProgress else { return }
        busy = ZagRuntimeTextBridge.text("Closing…")
        defer { busy = nil }
        do { try await ZagGuestSwitch.closeRunningGuests(opening: nil) }
        catch { message = (ZagRuntimeTextBridge.text("Couldn’t Close"), error.localizedDescription) }
    }

    private func restore(_ candidate: RestoreCandidate) async {
        busy = ZagRuntimeTextBridge.text("Restoring…")
        defer { busy = nil }
        do {
            let profile = try await ZagHostLibrary.restore(candidate.url, to: candidate.model)
            message = (ZagRuntimeTextBridge.text("Backup Restored"),
                       ZagRuntimeTextBridge.text("{0} now has the profile “{1}”.", ZagGuestPreferences.displayName(candidate.model), profile.name))
            await refresh()
        } catch {
            message = (ZagRuntimeTextBridge.text("Couldn’t Restore"), error.localizedDescription)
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

	/// Upstream launch links, Home Screen shortcuts and the Open Container
	/// Shortcuts action (Build 88): strictly validated, then the ordinary
	/// open path below. A removed app or profile is reported, never guessed.
	private func launchShortcut(_ url: URL) async {
		guard let request = ZagHomeScreenLink.parse(url) else {
			message = ("Couldn’t Open", ZagRuntimeTextBridge.text("This shortcut’s link isn’t valid. Create it again from the app’s menu in Containers."))
			return
		}
		switch ZagHomeScreenLink.resolve(request) {
		case .appMissing:
			message = ("Couldn’t Open", ZagRuntimeTextBridge.text("The app for this shortcut is no longer installed in Containers. Install it again, or delete the shortcut."))
		case .profileMissing(let model):
			message = ("Couldn’t Open", ZagRuntimeTextBridge.text("The profile this shortcut opens was removed from {0}. Create a new shortcut from the app’s profiles.", ZagGuestPreferences.displayName(model)))
		case .ready(let model, let profile):
			ZagHomeScreenLink.prepareWindow(request.window, profile: profile ?? model.uiDefaultDataFolder)
			await openGuest(model, profile: profile, link: request.link)
		}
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
		Self.announceInstallFinished()
		if let target = p.reply?.answer(["result": "cancelled"]) { UIApplication.shared.open(target) }
	}

	/// Build 85: tells the Store's install queue (Update All, Re-sign All)
	/// that this review ended, so it may offer the next app.
	static func announceInstallFinished() {
		NotificationCenter.default.post(name: Notification.Name("ZagContainers.installFinished"), object: nil)
	}

	private func install(_ p: Pending) async {
		busy = "Installing…"
		defer { busy = nil; Self.announceInstallFinished() }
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
		let backupRoot = ZagHostLibrary.automaticBackupFolder
		let (split, backups) = await Task.detached(priority: .utility) { () -> ([String: (app: Int64, data: Int64)], (count: Int, bytes: Int64)) in
			var result: [String: (app: Int64, data: Int64)] = [:]
			for (key, urls) in targets where result[key] == nil {
				let app = urls.first.map { ZagHostLibrary.size(of: $0) } ?? 0
				result[key] = (app, urls.dropFirst().reduce(Int64(0)) { $0 + ZagHostLibrary.size(of: $1) })
			}
			var count = 0, bytes: Int64 = 0
			if let root = backupRoot, let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isSymbolicLinkKey]) {
				for case let file as URL in walker where file.pathExtension == ZagDataArchive.fileExtension {
					count += 1
					bytes += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0) + ZagHostLibrary.size(of: file)
				}
			}
			return (result, (count, bytes))
		}.value
		storage = split
		backupStats = backups
		sizes = split.mapValues { $0.app + $0.data }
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
    /// Build 88: the Add to Home Screen sheet.
    @State private var homeScreenTarget: ZagHomeScreenTarget?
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
    @State private var editingName = false
    @State private var customName = ""
    @State private var autoBackup = false
    @State private var automaticBackups: [URL] = []
    private var bundleFolder: String { model.appInfo.relativeBundlePath ?? "" }
    private var totalSize: Int64? { profileSizes.isEmpty ? nil : profileSizes.values.reduce(0, +) }
    /// Build 85: the profiles page is this view in profiles mode.
    var showsProfiles = false
    @State private var pushProfiles = false
    @State private var confirmKeep = false
    @State private var stateTick = 0
    @State private var backupProfiles: [String: String] = [:]
    @AppStorage("ZagStore.containers.favorites") private var favoriteKeys = ""

	var body: some View {
		Group {
		if #available(iOS 16.0, *), presentation != nil {
			integratedHome
		} else {
		List {
			Section {
				HStack(spacing: 14) {
					ZagGuestIcon(model: model, side: 72)
					VStack(alignment: .leading, spacing: 3) {
						Text(ZagGuestPreferences.displayName(model)).font(.title3.bold())
						Text([ZagRuntimeTextBridge.text("Version {0}", model.appInfo.version() ?? "?"),
							  totalSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }]
							.compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)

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
                            ZagButton("Add to Home Screen", "plus.app") { homeScreenTarget = ZagHomeScreenTarget(model: model, profile: container.folderName) }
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
                        ZagButton("Add to Home Screen", "plus.app") { homeScreenTarget = ZagHomeScreenTarget(model: model, profile: container.folderName) }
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

			appSection

			Section {
				Button("Remove App, Keep Data", role: .destructive) { remove(keepData: true) }
				Button("Remove App and All Data", role: .destructive) { confirmRemove = true }
			} footer: {
				Text("Kept data is attached again when you reinstall this app from Zag Store. To update the app, install the new version from Zag Store: its data is kept.")
			}
		}
		}
		}
		.tint(presentation == nil ? Color.blue : Color.primary)
		.sheet(item: $homeScreenTarget) { target in
			if #available(iOS 16.0, *) { ZagHomeScreenSetupView(model: target.model, profile: target.profile) }
		}
		.navigationTitle(presentation != nil ? (showsProfiles ? ZagRuntimeTextBridge.text("Profiles") : "") : ZagGuestPreferences.displayName(model))
		.navigationBarTitleDisplayMode(.inline)
		.overlay {
			if let busy { ProgressView(busy).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) }
		}
		.task {
			autoBackup = ZagGuestPreferences.backsUpBeforeUpdate(bundleFolder)
			automaticBackups = ZagHostLibrary.automaticBackups(model)
			await loadSizes()
			await loadBackupProfiles()
		}
		.modifier(ZagClosureModifier { nameAlert($0) })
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



    // MARK: Build 85 app home and profiles (designs 02, 03)

    @available(iOS 16.0, *)
    private var integratedHome: some View {
        let _ = stateTick
        return ScrollView {
            ZagThemeReader {
                if showsProfiles {
                    ZagGuestProfilesView(snapshot: guestSnapshot, actions: guestActions)
                } else {
                    ZagGuestHome(snapshot: guestSnapshot, actions: guestActions)
                }
            }
        }
        .background(ZagThemeReader { ZagWorkspaceGround(tint: ZagWorkspaceRuntime.tint(model)) })
        .refreshable { await loadSizes() }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if showsProfiles {
                    Button { profileName = ZagRuntimeTextBridge.text("Profile {0}", String(model.uiContainers.count + 1)); namingProfile = true } label: {
                        Label(ZagRuntimeTextBridge.text("New Profile"), systemImage: "plus")
                    }
                    .disabled(dataLocked || busy != nil)
                } else {
                    Button { toggleFavorite() } label: {
                        Label(ZagRuntimeTextBridge.text(isFavorite ? "Remove from Favorites" : "Add to Favorites"), systemImage: isFavorite ? "star.fill" : "star")
                    }
                }
            }
        }
        // Build 86: a destination on the stack, not a hidden isActive link.
        .navigationDestination(isPresented: $pushProfiles) {
            ZagGuestDetailView(presentation: presentation, model: model, showsProfiles: true)
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in stateTick &+= 1 }
        .alert(ZagRuntimeTextBridge.text("Remove the app and keep its data?"), isPresented: $confirmKeep) {
            Button(ZagRuntimeTextBridge.text("Remove"), role: .destructive) { remove(keepData: true) }
            Button(ZagRuntimeTextBridge.text("Cancel"), role: .cancel) {}
        } message: { Text(ZagRuntimeTextBridge.text("Its profiles stay and are attached again when you reinstall it from Zag Store.")) }
    }

    private var isFavorite: Bool { favoriteKeys.split(separator: "\n").contains(Substring(bundleFolder)) }
    private func toggleFavorite() {
        var set = Set(favoriteKeys.split(separator: "\n").map(String.init))
        if set.contains(bundleFolder) { set.remove(bundleFolder) } else { set.insert(bundleFolder) }
        favoriteKeys = set.sorted().joined(separator: "\n")
    }

    /// Any guest running or starting: the runtime refuses data operations.
    private var dataLocked: Bool {
        ZagHostLibrary.profileMaintenanceActive || ZagGuestSwitch.inProgress || ZagGuestSwitch.launchClaimed || !ZagGuestSwitch.running().isEmpty
    }

    private var catalogSource: ZagContainerCatalogItem? {
        presentation?.catalog.filter { $0.bundleIdentifier == model.appInfo.bundleIdentifier() }
            .max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }
    }

    @available(iOS 16.0, *)
    private var guestSnapshot: ZagGuestSnapshot {
        let running = Set(ZagGuestSwitch.running().filter { $0.bundle == bundleFolder }.compactMap(\.dataFolder))
        var snapshot = ZagGuestSnapshot()
        snapshot.name = ZagGuestPreferences.displayName(model)
        snapshot.originalName = model.appInfo.displayName() ?? ""
        snapshot.version = model.appInfo.version() ?? "?"
        snapshot.bundleIdentifier = model.appInfo.bundleIdentifier() ?? ""
        snapshot.tint = ZagWorkspaceRuntime.tint(model)
        snapshot.icon = AnyView(ZagGuestIcon(model: model, side: 96))
        snapshot.favorite = isFavorite
        if presentation?.signer != nil {
            switch ZagGuestSigning.status(of: model, signer: presentation?.signer) {
            case .current: snapshot.signing = .current
            case .needsResigning: snapshot.signing = .needsResigning
            default: snapshot.signing = .unknown
            }
        }
        let source = catalogSource
        snapshot.canResign = source != nil
        if let source, ZagContainerCatalogItem.isNewer(source.version, than: model.appInfo.version()) { snapshot.update = source.version }
        snapshot.profiles = model.uiContainers.map { container in
            let folder = container.folderName
            return ZagGuestProfile(id: folder, name: container.name, isDefault: folder == model.uiDefaultDataFolder,
                                   size: profileSizes[folder], lastOpened: ZagGuestPreferences.lastOpened(profile: folder),
                                   running: running.contains(folder),
                                   windowMode: UserDefaults.standard.string(forKey: "ZagStore.containerWindowMode." + folder) ?? "default",
                                   hasSavedWindow: ZagGuestPreferences.windowFrame(profile: folder) != nil)
        }
        snapshot.launchMedian = ZagLaunchTiming.median(bundleFolder)
        snapshot.launchSamples = ZagLaunchTiming.samples(bundleFolder).count
        snapshot.backups = automaticBackups.map { url in
            ZagGuestBackup(id: url.path, date: (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast,
                           profileName: backupProfiles[url.path])
        }
        snapshot.autoBackup = autoBackup
        snapshot.canRun = canRunGuests
        snapshot.dataLocked = dataLocked
        snapshot.busy = busy != nil || switchRequest != nil
        return snapshot
    }

    @available(iOS 16.0, *)
    private var guestActions: ZagGuestActions {
        let container: (String) -> LCContainer? = { id in model.uiContainers.first { $0.folderName == id } }
        var actions = ZagGuestActions()
        actions.open = { launch($0) }
        actions.toggleFavorite = { toggleFavorite() }
        actions.addToHomeScreen = { homeScreenTarget = ZagHomeScreenTarget(model: model, profile: $0) }
        actions.update = { catalogSource?.install() }
        actions.resign = { catalogSource?.install() }
        actions.setAutoBackup = { autoBackup = $0; ZagGuestPreferences.setBacksUpBeforeUpdate($0, for: bundleFolder) }
        actions.shareBackup = { path in
            guard automaticBackups.contains(where: { $0.path == path }) else { return }
            ZagShare.present(URL(fileURLWithPath: path))
        }
        actions.backUpAll = { Task { await backupAll() } }
        actions.setWindowMode = { profile, mode in
            for folder in profile.map({ [$0] }) ?? model.uiContainers.map(\.folderName) where UUID(uuidString: folder) != nil {
                let key = "ZagStore.containerWindowMode." + folder
                if mode == "default" { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(mode, forKey: key) }
            }
            stateTick &+= 1
        }
        actions.resetWindow = { profile in
            for folder in profile.map({ [$0] }) ?? model.uiContainers.map(\.folderName) { ZagGuestPreferences.setWindowFrame(nil, profile: folder) }
            stateTick &+= 1
        }
        actions.editName = { customName = ZagGuestPreferences.customName(bundleFolder) ?? ""; editingName = true }
        actions.clearCache = { profile in
            Task {
                if let profile, let c = container(profile) { await clearCaches(c) }
                else { await clearAllCaches() }
            }
        }
        actions.manageProfiles = { pushProfiles = true }
        actions.remove = { keep in if keep { confirmKeep = true } else { confirmRemove = true } }
        actions.backUp = { id in if let c = container(id) { Task { await backup(c) } } }
        actions.makeDefault = { id in if let c = container(id) { ZagHostLibrary.makeDefault(c, of: model); stateTick &+= 1 } }
        actions.rename = { id in if let c = container(id) { newName = c.name; renaming = c } }
        actions.duplicate = { id in if let c = container(id) { Task { await duplicate(c) } } }
        actions.erase = { id in confirmErase = container(id) }
        actions.delete = { id in confirmDelete = container(id) }
        actions.newProfile = { profileName = ZagRuntimeTextBridge.text("Profile {0}", String(model.uiContainers.count + 1)); namingProfile = true }
        actions.restore = { importing = true }
        return actions
    }

    /// Every profile, one archive each, offered together in the share sheet.
    private func backupAll() async {
        guard busy == nil else { return }
        var files: [URL] = []
        for container in model.uiContainers {
            busy = ZagRuntimeTextBridge.text("Backing up “{0}”…", container.name)
            do { files.append(try await ZagHostLibrary.backup(container, of: model)) }
            catch {
                busy = nil
                message = (ZagRuntimeTextBridge.text("Couldn’t Back Up"), error.localizedDescription)
                return
            }
        }
        busy = nil
        ZagShare.present(files)
    }

    private func clearAllCaches() async {
        guard busy == nil else { return }
        busy = ZagRuntimeTextBridge.text("Clearing Cache…")
        var freed: Int64 = 0
        do {
            for container in model.uiContainers { freed += try await ZagHostLibrary.clearCaches(container) }
            busy = nil
            message = (ZagRuntimeTextBridge.text("Cache Cleared"), ZagRuntimeTextBridge.text("{0} freed. Documents and settings were not changed.",
                ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)))
        } catch {
            busy = nil
            message = ("Couldn’t Complete", error.localizedDescription)
        }
        await loadSizes()
    }

    private func loadBackupProfiles() async {
        let urls = automaticBackups
        backupProfiles = await Task.detached(priority: .utility) {
            Dictionary(urls.compactMap { url in (try? ZagDataArchive.manifest(of: url)).map { (url.path, $0.profileName) } }, uniquingKeysWith: { a, _ in a })
        }.value
    }

    @ViewBuilder
    private var appSection: some View {
			Section {
			if presentation?.signer != nil {
				let signing = ZagGuestSigning.status(of: model, signer: presentation?.signer)
				VStack(alignment: .leading, spacing: 3) {
					Label(ZagRuntimeTextBridge.text(signing.title),
						  systemImage: signing == .current ? "checkmark.seal" : signing == .needsResigning ? "exclamationmark.triangle" : "questionmark.circle")
					Text(ZagRuntimeTextBridge.text(signing.detail)).font(.caption).foregroundStyle(.secondary)
				}
				if signing == .needsResigning, let source = presentation?.catalog.first(where: { $0.bundleIdentifier == model.appInfo.bundleIdentifier() }) {
					Button(ZagRuntimeTextBridge.text("Re-sign Now"), action: source.install).disabled(!canRunGuests)
				}
			}
			Button { homeScreenTarget = ZagHomeScreenTarget(model: model, profile: nil) } label: {
				Label(ZagRuntimeTextBridge.text("Add to Home Screen"), systemImage: "plus.app")
			}
			.disabled(!canRunGuests)
			Button {
				customName = ZagGuestPreferences.customName(bundleFolder) ?? ""
				editingName = true
			} label: {
				HStack {
						Text(ZagRuntimeTextBridge.text("Display Name")).foregroundStyle(.primary)
						Spacer()
						Text(ZagGuestPreferences.displayName(model)).foregroundStyle(.secondary)
					}
			}
			if let median = ZagLaunchTiming.median(bundleFolder) {
				HStack {
					Text(ZagRuntimeTextBridge.text("Typical Launch Time"))
					Spacer()
					Text(String(format: "%.1f s", median)).foregroundStyle(.secondary)
				}
				.accessibilityElement(children: .combine)
			}
			Toggle(ZagRuntimeTextBridge.text("Back Up Before Updates"), isOn: Binding(
				get: { autoBackup },
				set: { autoBackup = $0; ZagGuestPreferences.setBacksUpBeforeUpdate($0, for: bundleFolder) }))
			if !automaticBackups.isEmpty {
				ForEach(automaticBackups, id: \.self) { url in
					Button { ZagShare.present(url) } label: {
						Label((try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?
							.formatted(date: .abbreviated, time: .shortened) ?? url.lastPathComponent, systemImage: "clock.arrow.circlepath")
					}
				}
			}
		} header: {
			Text(ZagRuntimeTextBridge.text("App"))
		} footer: {
			Text(ZagRuntimeTextBridge.text("Before an update is installed, every profile is backed up to Zag Store’s own storage. The newest three backups are kept. If the backup fails, the update is not installed."))
		}
    }

    private func nameAlert<Content: View>(_ content: Content) -> some View {
        content
		.alert(ZagRuntimeTextBridge.text("Display Name"), isPresented: $editingName) {
			TextField(model.appInfo.displayName() ?? "App", text: $customName)
			Button(ZagRuntimeTextBridge.text("Save")) { ZagGuestPreferences.setCustomName(customName, for: bundleFolder); model.objectWillChange.send() }
			if ZagGuestPreferences.customName(bundleFolder) != nil {
				Button(ZagRuntimeTextBridge.text("Use App’s Name")) { ZagGuestPreferences.setCustomName(nil, for: bundleFolder); model.objectWillChange.send() }
			}
			Button(ZagRuntimeTextBridge.text("Cancel"), role: .cancel) {}
		} message: {
			Text(ZagRuntimeTextBridge.text("Shown in Containers only. The app itself is not changed."))
		}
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
        ZagButton("Clear Cache", "sparkles") { Task { await clearCaches(container) } }
            .disabled(busy != nil)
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
                Divider()
                Button {
                    ZagGuestPreferences.setWindowFrame(nil, profile: container.folderName)
                } label: { Label(ZagRuntimeTextBridge.text("Reset Window Size and Position"), systemImage: "arrow.counterclockwise") }
                .disabled(ZagGuestPreferences.windowFrame(profile: container.folderName) == nil)
            } label: { Label(ZagRuntimeTextBridge.text("Launch Window"), systemImage: "macwindow") }
        }
    }

    private func clearCaches(_ container: LCContainer) async {
        guard busy == nil else { return }
        busy = ZagRuntimeTextBridge.text("Clearing Cache…")
        defer { busy = nil }
        do {
            let freed = try await ZagHostLibrary.clearCaches(container)
            message = (ZagRuntimeTextBridge.text("Cache Cleared"), ZagRuntimeTextBridge.text("{0} freed in “{1}”. Documents and settings were not changed.",
                ByteCountFormatter.string(fromByteCount: freed, countStyle: .file), container.name))
            await loadSizes()
        } catch {
            message = ("Couldn’t Complete", error.localizedDescription)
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
	static func present(_ file: URL) { present([file]) }

	static func present(_ files: [URL]) {
		guard !files.isEmpty, let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
		var top = root
		while let next = top.presentedViewController { top = next }
		let controller = UIActivityViewController(activityItems: files, applicationActivities: nil)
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

/// Applies a view-building closure as a modifier (keeps large bodies type-checkable).
struct ZagClosureModifier<Output: View>: ViewModifier {
    let transform: (AnyView) -> Output
    init(_ transform: @escaping (AnyView) -> Output) { self.transform = transform }
    func body(content: Content) -> some View { transform(AnyView(content)) }
}
