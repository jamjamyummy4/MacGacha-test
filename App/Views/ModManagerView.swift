// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import AppKit
import ModSupport
import SwiftUI
import UniformTypeIdentifiers

/// The Mod Manager window: one game's mod library, sorted into folders
/// (usually one per character). Everything here goes through the store, so
/// every move and rename keeps the mod's ID, on/off choice and saved settings,
/// and every change can be undone from History.
struct ModManagerView: View {
    @Environment(AppModel.self) private var model
    let gameID: String

    @State private var section: ModLibrarySection? = .all
    @State private var selection: Set<String> = []
    @State private var searchText = ""
    @State private var sortOrder = [KeyPathComparator(\ManagedMod.name, comparator: String.StandardComparator.localizedStandard)]
    @State private var showsInspector = true
    @State private var sheet: ModManagerSheet?
    @State private var removing: ManagedMod?
    @State private var showsHistory = false
    @State private var check: ModCheckReport?
    /// What the user and the agent wrote about each mod, by ID.
    @State private var infos: [String: ModInfo] = [:]
    /// How many in-game keys each mod has, by ID (none: left out).
    @State private var keyCounts: [String: Int] = [:]
    /// Whether `keyCounts` has been read, so a mod missing from it is static.
    @State private var countsLoaded = false
    /// Goes up after every library operation, so keys and info are read again.
    @State private var filesRevision = 0
    /// Goes up when the inspector saves a mod's info.
    @State private var infoRevision = 0
    @State private var presets: [ModPreset] = []
    @State private var deletingPreset: ModPreset?
    @State private var isDropTargeted = false
    @AppStorage(ModManagerPreferences.autoApplyKey) private var autoApply = false

    private var game: LauncherGame {
        LauncherGame.all.first { $0.id == gameID } ?? LauncherGame.all[0]
    }

    private var snapshot: ModSupportSnapshot? { model.modSupportSnapshot(for: gameID) }
    private var allMods: [ManagedMod] { snapshot?.mods ?? [] }
    private var folders: [String] { snapshot?.folders ?? [] }
    private var busy: Bool { model.isModSupportBusy(for: gameID) }
    /// What the automatic check depends on.
    private var checkKey: [String] {
        allMods.filter(\.enabled).map { "\($0.id)\u{1F}\($0.name)\u{1F}\($0.folderPath)\u{1F}\($0.fileCount)" }
    }

    /// What the key counts depend on.
    private var filesKey: [String] {
        allMods.map { "\($0.id)\u{1F}\($0.folderPath)\u{1F}\($0.fileCount)" } + ["\(filesRevision)"]
    }

    var body: some View {
        Group {
            if !AppModel.supportsModSupport(gameID: gameID) {
                ContentUnavailableView("Mods aren't available for \(game.name)", systemImage: "wrench",
                    description: Text("Mod Manager works with the games that XXMI supports."))
            } else if snapshot == nil, case .failed(let message) = model.modSupportViewState(for: gameID) {
                ContentUnavailableView {
                    Label("Mods couldn't be loaded", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await model.refreshModSupport(gameID: gameID) } }
                }
            } else if snapshot == nil {
                ProgressView("Loading mods…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NavigationSplitView {
                    sidebar
                        .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
                } detail: {
                    detail
                }
            }
        }
        .navigationTitle(Text("Mod Manager — \(game.name)", comment: "Window title; the argument is the game"))
        .task {
            guard AppModel.supportsModSupport(gameID: gameID) else { return }
            await model.refreshModSupport(gameID: gameID)
        }
        .task(id: model.launchState(for: gameID)) { await model.refreshModLiveApplyEligibility(gameID: gameID) }
        // Checks again whenever mods are turned on or off, moved or changed,
        // so clash badges follow the library. The check only reads files.
        .task(id: checkKey) {
            guard AppModel.supportsModSupport(gameID: gameID), snapshot != nil else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled,
                case .success(let report) = await model.checkModSupportMods(gameID: gameID) else { return }
            check = report
        }
        .task(id: filesKey) {
            guard AppModel.supportsModSupport(gameID: gameID), snapshot != nil else { return }
            infos = await model.modInfo(gameID: gameID)
            keyCounts = await model.modKeyCounts(gameID: gameID)
            countsLoaded = true
            presets = await model.modPresets(gameID: gameID)
        }
        .task(id: infoRevision) {
            guard infoRevision > 0 else { return }
            infos = await model.modInfo(gameID: gameID)
        }
        .onChange(of: busy) { _, busy in
            if !busy { filesRevision += 1 }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newFolder(let ids):
                NameSheet(title: String(localized: "New Folder"),
                    message: ids.isEmpty ? String(localized: "Usually a character's name, as the game writes it.")
                        : String(localized: "The \(ids.count) selected mods move into it.",
                            comment: "New folder sheet; the argument is a count"),
                    initial: "", action: String(localized: "Create")) { name in
                    model.createModSupportFolder(name, moving: ids, gameID: gameID)
                }
            case .renameFolder(let folder):
                NameSheet(title: String(localized: "Rename Folder"), message: nil, initial: folder,
                    action: String(localized: "Rename")) { name in
                    model.renameModSupportFolder(folder, to: name, gameID: gameID)
                    if section == .folder(folder) { section = .folder(name) }
                }
            case .renameMod(let mod):
                NameSheet(title: String(localized: "Rename Mod"),
                    message: String(localized: "Its folder is renamed too. The game, its saved settings and its on/off choice aren't affected."),
                    initial: mod.name, action: String(localized: "Rename")) { name in
                    model.renameModSupportMod(mod.id, to: name, gameID: gameID)
                }
            case .sort(let ids):
                SortSuggestionsSheet(gameID: gameID, modIDs: ids)
            case .agent(let ids):
                ModAgentSheet(gameID: gameID, selectedIDs: ids)
            case .describe(let ids):
                ModAgentSheet(gameID: gameID, selectedIDs: ids, job: .describe)
            case .fix(let ids):
                ModAgentSheet(gameID: gameID, selectedIDs: ids, job: .fix)
            case .newPreset:
                NameSheet(title: String(localized: "Save Preset"),
                    message: String(localized: "Keeps which mods are on and their saved settings (outfits, toggles). A preset with the same name is replaced."),
                    initial: "", action: String(localized: "Save")) { name in
                    model.saveModPreset(named: name, gameID: gameID)
                }
            }
        }
        .confirmationDialog(Text("Delete the preset “\(deletingPreset?.name ?? "")”?", comment: "Confirmation; the argument is a preset name"),
            isPresented: Binding(get: { deletingPreset != nil }, set: { if !$0 { deletingPreset = nil } }),
            presenting: deletingPreset) { preset in
            Button("Delete Preset", role: .destructive) { model.deleteModPreset(preset, gameID: gameID) }
        } message: { _ in
            Text("Your mods and their settings stay as they are. A deleted preset can't be brought back.")
        }
        .sheet(item: $removing) { mod in
            RemoveModSheet(mod: mod) { deletingFiles in
                model.removeModSupport(mod.id, deletingFiles: deletingFiles, gameID: gameID)
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $section) {
            Section("Library") {
                sidebarRow(.all, title: String(localized: "All Mods"), systemImage: "square.stack.3d.up",
                    count: allMods.count)
                sidebarRow(.enabled, title: String(localized: "Turned On"), systemImage: "checkmark.circle",
                    count: allMods.filter(\.enabled).count)
                sidebarRow(.unsorted, title: String(localized: "Unsorted"), systemImage: "tray",
                    count: allMods.filter { $0.group == nil }.count)
                sidebarRow(.rules, title: String(localized: "Sorting Rules"), systemImage: "list.bullet.rectangle",
                    count: nil)
            }
            Section("Folders") {
                ForEach(folders, id: \.self) { folder in
                    sidebarRow(.folder(folder), title: folder, systemImage: "folder",
                        count: allMods.filter { $0.group == folder }.count,
                        clashes: clashGroups(in: folder))
                        .contextMenu {
                            Button("Rename Folder…") { sheet = .renameFolder(folder) }
                                .help("Gives the folder a new name, here and on disk")
                            Button("Show in Finder") { model.revealModSupportFolder(named: folder, gameID: gameID) }
                                .help("Opens the folder in Finder")
                            Divider()
                            Button("Delete Folder", role: .destructive) {
                                if section == .folder(folder) { section = .unsorted }
                                model.deleteModSupportFolder(folder, gameID: gameID)
                            }
                            .help("Moves its mods to Unsorted and deletes the empty folder. History can undo it.")
                        }
                }
                if folders.isEmpty {
                    Text("Make a folder for each character, or use Sort to do it for you.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Button { sheet = .newFolder([]) } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                        .buttonStyle(.borderless)
                        .disabled(busy)
                        .help("Make a folder, usually for one character's mods")
                    Spacer()
                }
                .padding(10)
            }
            .background(.bar)
        }
    }

    private func sidebarRow(_ item: ModLibrarySection, title: String, systemImage: String, count: Int?,
        clashes: [[ManagedMod]] = []) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            if !clashes.isEmpty, case .folder(let folder) = item {
                folderClashBadge(folder, groups: clashes)
            }
            if let count {
                Text(count, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .tag(item)
        // Drop mods here to move them.
        .dropDestination(for: String.self) { ids, _ in
            let known = ids.filter { id in allMods.contains { $0.id == id } }
            guard !known.isEmpty, !busy else { return false }
            switch item {
            case .unsorted: model.moveModSupportMods(known, toFolder: nil, gameID: gameID)
            case .folder(let folder): model.moveModSupportMods(known, toFolder: folder, gameID: gameID)
            case .all, .enabled, .rules: return false
            }
            return true
        }
    }

    // MARK: - Detail

    private var visibleMods: [ManagedMod] {
        var mods = allMods
        switch section ?? .all {
        case .all: break
        case .enabled: mods = mods.filter(\.enabled)
        case .unsorted: mods = mods.filter { $0.group == nil }
        case .folder(let folder): mods = mods.filter { $0.group == folder }
        case .rules: mods = []
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            mods = mods.filter {
                $0.name.localizedCaseInsensitiveContains(query) || ($0.group ?? "").localizedCaseInsensitiveContains(query)
                    || ($0.origin ?? "").localizedCaseInsensitiveContains(query)
                    || automaticTag($0).localizedCaseInsensitiveContains(query)
                    || infos[$0.id].map { info in
                        info.summary.localizedCaseInsensitiveContains(query)
                            || info.tags.contains { $0.localizedCaseInsensitiveContains(query) }
                            || (info.originalName ?? "").localizedCaseInsensitiveContains(query)
                    } == true
            }
        }
        return mods.sorted(using: sortOrder)
    }

    private var selectedMods: [ManagedMod] { allMods.filter { selection.contains($0.id) } }

    /// "Toggles" for mods with keys or settings, "Static" for the rest (once known).
    private func automaticTag(_ mod: ManagedMod) -> String {
        if keyCounts[mod.id] != nil { return String(localized: "Toggles") }
        return countsLoaded ? String(localized: "Static") : ""
    }
    private var importFolder: String? {
        if case .folder(let folder) = section ?? .all { return folder }
        return nil
    }

    /// The toolbar (and with it History) stays while Sorting Rules is open,
    /// so a rule change can be undone right there.
    private var detail: some View {
        Group {
            if section == .rules {
                SortingRulesView(gameID: gameID, folders: folders)
            } else {
                libraryDetail
            }
        }
        .toolbar { toolbar }
    }

    private var libraryDetail: some View {
        VStack(spacing: 0) {
            if visibleMods.isEmpty {
                emptyState
            } else {
                table
            }
            statusBar
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: Text("Search Mods"))
        // Mods the search or section hides aren't selected, so the inspector
        // and the actions never work on something out of sight.
        .onChange(of: visibleMods.map(\.id)) { _, ids in
            let visible = Set(ids)
            if !selection.isSubset(of: visible) { selection.formIntersection(visible) }
        }
        .inspector(isPresented: $showsInspector) {
            ModInspector(gameID: gameID, mods: selectedMods, folders: folders, check: check, infos: infos,
                revision: filesRevision,
                onRename: { sheet = .renameMod($0) }, onRemove: { removing = $0 },
                onNewFolder: { sheet = .newFolder($0) }, onInfoSaved: { infoRevision += 1 },
                onDescribe: { sheet = .describe($0) }, onFix: { sheet = .fix($0) },
                clashes: Dictionary(uniqueKeysWithValues: selectedMods.map { ($0.id, clashPartners($0)) }))
                .inspectorColumnWidth(min: 240, ideal: 280, max: 380)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !busy, !urls.isEmpty else { return false }
            model.importModSupport(urls: urls, into: importFolder, gameID: gameID)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private var emptyState: some View {
        Group {
            if !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else if allMods.isEmpty {
                ContentUnavailableView {
                    Label("No mods yet", systemImage: "square.and.arrow.down")
                } description: {
                    Text("Drop mod folders or ZIP, RAR or 7z archives here, or choose Import.")
                } actions: {
                    Button("Import…") { chooseImport() }
                }
            } else {
                ContentUnavailableView("Nothing here", systemImage: "tray",
                    description: Text("Drag mods onto a folder in the sidebar to sort them, or drop new ones here."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var table: some View {
        Table(of: ManagedMod.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("On", value: \.enabledSortKey) { mod in
                Toggle("Enabled", isOn: Binding(get: { mod.enabled && !mod.disabledByName }, set: { value in
                    model.setModSupportModsEnabled(selection.contains(mod.id) ? Array(selection) : [mod.id],
                        enabled: value, gameID: gameID)
                }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(busy || mod.disabledByName)
                .help(mod.disabledByName ? String(localized: "Off because its folder name starts with DISABLED.")
                    : String(localized: "Turns the mod on or off for the next launch. With several mods selected, all of them change."))
            }
            .width(34)
            TableColumn("Name", value: \.name, comparator: String.StandardComparator.localizedStandard) { mod in
                HStack(spacing: 6) {
                    Text(mod.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(infos[mod.id]?.summary.isEmpty == false ? infos[mod.id]!.summary : mod.name)
                    Spacer(minLength: 0)
                    rowBadges(mod)
                }
            }
            .width(min: 160, ideal: 280)
            TableColumn("Tags") { mod in
                HStack(spacing: 4) {
                    if let count = keyCounts[mod.id] {
                        ModTagLabel(text: String(localized: "Toggles"), automatic: true)
                            .help(Text("Keys and settings to change in game: \(count). Select the mod to see them.",
                                comment: "Mod tag help; the argument is a count"))
                    }
                    ForEach((infos[mod.id]?.tags ?? []).filter { !ModTagLabel.isAutomatic($0) }.prefix(3), id: \.self) { tag in
                        ModTagLabel(text: tag, automatic: false)
                            .help("A tag from you or the agent. Edit tags in the inspector; search finds them.")
                    }
                }
                .lineLimit(1)
            }
            .width(min: 60, ideal: 150)
            TableColumn("Folder", value: \.folderSortKey) { mod in
                Text(mod.group ?? String(localized: "Unsorted"))
                    .foregroundStyle(mod.group == nil ? .secondary : .primary)
            }
            .width(min: 90, ideal: 140)
            TableColumn("Files", value: \.fileCount) { mod in
                Text(mod.fileCount, format: .number).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(50)
            TableColumn("Added", value: \.addedSortKey) { mod in
                Text(mod.addedAt.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "")
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 100)
        } rows: {
            ForEach(visibleMods) { mod in
                TableRow(mod).draggable(mod.id)
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            rowMenu(Array(ids))
        } primaryAction: { ids in
            if let id = ids.first { model.revealModSupportMod(id, gameID: gameID) }
        }
        .disabled(busy && model.modSupportActivity(for: gameID) == .organizing)
    }

    /// The table's context menu. macOS 15 drops `.help` from a Table's
    /// context-menu items (a List's keeps it); it is kept here for when that
    /// changes, and the same actions have help in the inspector.
    @ViewBuilder
    private func rowMenu(_ ids: [String]) -> some View {
        let mods = allMods.filter { ids.contains($0.id) }
        if !mods.isEmpty {
            Button("Turn On") { model.setModSupportModsEnabled(ids, enabled: true, gameID: gameID) }
                .help("Turns these mods on for the next launch")
            Button("Turn Off") { model.setModSupportModsEnabled(ids, enabled: false, gameID: gameID) }
                .help("Turns these mods off for the next launch")
            Divider()
            moveMenu(ids)
            if mods.count == 1, let mod = mods.first {
                Button("Rename…") { sheet = .renameMod(mod) }
                    .help("Gives the mod a new name, here and on disk")
            }
            Button("Find Character Folder…") { sheet = .sort(ids) }
                .help("Suggests the character folder for these mods; you review every move first")
            Button("Ask the Agent…") { sheet = .agent(ids) }
                .help("Opens the agent with these mods to sort, rename, fix or describe them")
            Divider()
            if mods.count == 1, let mod = mods.first {
                Button("Show in Finder") { model.revealModSupportMod(mod.id, gameID: gameID) }
                    .help("Opens the mod's folder in Finder")
                Button("Remove…", role: .destructive) { removing = mod }
                    .help("Takes the mod out of the library, after asking whether to delete its files")
            }
        }
    }

    private func moveMenu(_ ids: [String]) -> some View {
        Menu("Move To") {
            Button("Unsorted") { model.moveModSupportMods(ids, toFolder: nil, gameID: gameID) }
            if !folders.isEmpty { Divider() }
            ForEach(folders, id: \.self) { folder in
                Button(folder) { model.moveModSupportMods(ids, toFolder: folder, gameID: gameID) }
            }
            Divider()
            Button("New Folder…") { sheet = .newFolder(ids) }
        }
        .help("Moves these mods into a folder")
    }

    /// Groups of mods in the folder that are on and replace the same parts
    /// (the same hashes), from the last check. Mods for different outfits
    /// of one character use different hashes, so they never count.
    private func clashGroups(in folder: String) -> [[ManagedMod]] {
        let inFolder = allMods.filter { $0.group == folder && $0.enabled }
        return (check?.conflicts ?? []).map { conflict in
            inFolder.filter { conflict.mods.contains($0.name) }
        }
        .filter { $0.count > 1 }
    }

    /// Other mods that are on and replace some of the same parts, from the last check.
    private func clashPartners(_ mod: ManagedMod) -> [ManagedMod] {
        guard mod.enabled else { return [] }
        var names: [String] = []
        for conflict in check?.conflicts ?? [] where conflict.mods.contains(mod.name) {
            for name in conflict.mods where name != mod.name && !names.contains(name) { names.append(name) }
        }
        return allMods.filter { $0.enabled && $0.id != mod.id && names.contains($0.name) }
    }

    private static func names(_ mods: [ManagedMod]) -> String {
        mods.map(\.name).formatted(.list(type: .and))
    }

    private var clashExplanation: Text {
        Text("Mods that are on and replace the same parts of a character (the same hashes) clash: the game shows only one of them, and which one can change from launch to launch. Keep one of each group on. Mods for different outfits use different parts, so they never clash.")
    }

    private func folderClashBadge(_ folder: String, groups: [[ManagedMod]]) -> some View {
        InfoBadge(systemImage: "exclamationmark.triangle.fill",
            summary: Text("Groups of mods here that clash in game: \(groups.count). Click for details.",
                comment: "Folder badge help; the argument is a count")) {
            Text("Clashing Mods in \(folder)", comment: "Popover title; the argument is a folder").font(.headline)
            clashExplanation.font(.callout).fixedSize(horizontal: false, vertical: true)
            ForEach(groups.indices, id: \.self) { index in
                Label(Self.names(groups[index]), systemImage: "rectangle.on.rectangle.angled")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Select Them") {
                section = .folder(folder)
                selection = Set(groups.flatMap { $0.map(\.id) })
            }
        }
    }

    @ViewBuilder
    private func rowBadges(_ mod: ManagedMod) -> some View {
        if let report = check?.mods.first(where: { $0.id == mod.id }), ModProblemList.count(report) > 0 {
            let problems = ModProblemList.count(report)
            InfoBadge(systemImage: "exclamationmark.triangle.fill",
                summary: Text("Problems found by Check: \(problems). Click for details.",
                    comment: "Mod row badge help; the argument is a count")) {
                Text("Problems in \(mod.name)", comment: "Popover title; the argument is a mod").font(.headline)
                ModProblemList(report: report)
                HStack {
                    Button("Ask the Agent to Fix…") { sheet = .fix([mod.id]) }
                        .help("Opens the agent with this mod; it proposes fixes and you review each change before it is applied")
                    Button("Show in Finder") { model.revealModSupportMod(mod.id, gameID: gameID) }
                        .help("Opens the mod's folder in Finder")
                }
            }
        }
        if let unreadable = check?.unreadable.first(where: { $0.id == mod.id }) {
            InfoBadge(systemImage: "doc.questionmark",
                summary: Text("Check couldn't read this mod. Click for details.")) {
                Text("Couldn't Check \(mod.name)", comment: "Popover title; the argument is a mod").font(.headline)
                Text(verbatim: unreadable.reason).font(.callout).textSelection(.enabled)
                Text("Its problems and clashes aren't shown. The game may still load it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Show in Finder") { model.revealModSupportMod(mod.id, gameID: gameID) }
                    .help("Opens the mod's folder in Finder")
            }
        }
        let partners = clashPartners(mod)
        if !partners.isEmpty {
            InfoBadge(systemImage: "rectangle.on.rectangle.angled",
                summary: Text("Clashes with \(Self.names(partners)): only one shows in game. Click for details.",
                    comment: "Mod row badge help; the argument is a list of mod names")) {
                Text("Clashes for \(mod.name)", comment: "Popover title; the argument is a mod").font(.headline)
                clashExplanation.font(.callout).fixedSize(horizontal: false, vertical: true)
                Text("It clashes with: \(Self.names(partners))", comment: "Clash popover; the argument is a list of mod names")
                    .font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Keep This One") {
                        model.turnOffClashingMods(partners, gameID: gameID)
                    }
                    .help(Text("Keeps \(mod.name) on and turns off \(Self.names(partners)). History can undo it.",
                        comment: "Button help; the arguments are a mod and a list of mods"))
                    Button("Turn This One Off") {
                        model.turnOffClashingMods([mod], gameID: gameID)
                    }
                    .help(Text("Turns off \(mod.name). History can undo it.", comment: "Button help; the argument is a mod"))
                }
                .disabled(busy)
            }
        }
    }

    private func chooseHashFiles() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add Character Hashes")
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose character fix scripts (such as the GIFix scripts modders share after a game update) or hash.json files. MacGacha only reads which character each hash belongs to and which hashes an update replaced; it never runs them.")
        panel.allowedContentTypes = [.pythonScript, .json, .plainText]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            model.importModHashes(from: panel.urls, gameID: gameID)
        }
    }


    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { chooseImport() } label: { Label("Import", systemImage: "plus") }
                .help("Import mod folders or ZIP, RAR or 7z archives")
                .disabled(busy)
            Button {
                sheet = .sort(selection.isEmpty ? nil : Array(selection))
            } label: { Label("Sort", systemImage: "wand.and.stars") }
                .help("Suggest a character folder for each unsorted mod (or the selected ones)")
                .disabled(busy || allMods.isEmpty)
            Button { sheet = .agent(Array(selection)) } label: { Label("Agent", systemImage: "sparkles") }
                .help("Ask Claude to sort, name, fix or describe mods: the selected ones, the unsorted ones or all of them")
                .disabled(busy || allMods.isEmpty)
            Menu {
                Button("Save Current Setup as Preset…") { sheet = .newPreset }
                if !presets.isEmpty {
                    Section("Switch To") {
                        ForEach(presets) { preset in
                            Button(preset.name) { model.applyModPreset(preset, gameID: gameID) }
                                .help(Self.presetHelp(preset))
                        }
                    }
                    Menu("Delete Preset") {
                        ForEach(presets) { preset in
                            Button(preset.name, role: .destructive) { deletingPreset = preset }
                        }
                    }
                }
            } label: {
                Label("Presets", systemImage: "square.stack.3d.up")
            }
            .help("Save which mods are on and their settings, and switch between setups")
            .disabled(busy || allMods.isEmpty)
            Button { showsHistory = true } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                .help("Recent changes, with Undo")
                .popover(isPresented: $showsHistory, arrowEdge: .bottom) {
                    ModHistoryPopover(gameID: gameID)
                }
            Menu {
                Button("Check Mods") {
                    Task {
                        let result = await model.checkModSupportMods(gameID: gameID)
                        if case .success(let report) = result { check = report }
                        model.noteModCheck(result, gameID: gameID)
                    }
                }
                .help("Looks for missing files and clashes in the mods that are on. Orange badges mark what it finds; click one for details.")
                Button(selection.isEmpty ? String(localized: "Update Outdated Hashes")
                    : String(localized: "Update Outdated Hashes in Selected Mods")) {
                    model.updateOutdatedModHashes(selection.isEmpty ? nil : Array(selection), gameID: gameID)
                }
                .help("After a game update, points mods at the characters' new hashes, from the character fix scripts you added. History can undo it.")
                Button("Add Character Hashes…") { chooseHashFiles() }
                    .help("Reads which hashes belong to which character from fix scripts or hash.json files, for Sort, the agent and Update Outdated Hashes")
                Divider()
                Button(selection.isEmpty ? String(localized: "Use Saved Mod Settings as Defaults")
                    : String(localized: "Use Saved Settings as Defaults for Selected Mods")) {
                    model.makeSavedModSettingsDefaults(selection.isEmpty ? nil : Array(selection), gameID: gameID)
                }
                .help("Writes each mod's saved toggles and outfits into its INI as the starting values, so it starts that way even without saved settings. With nothing selected: every mod that is on.")
                Button(selection.isEmpty ? String(localized: "Restore Original Defaults")
                    : String(localized: "Restore Original Defaults for Selected Mods")) {
                    model.restoreOriginalModDefaults(selection.isEmpty ? nil : Array(selection), gameID: gameID)
                }
                .help("Puts back the starting values the mods came with, before Use Saved Mod Settings as Defaults changed them")
                Divider()
                Button("Refresh from Disk") { model.rescanModSupportLibrary(gameID: gameID) }
                    .help("Reads the mods folder again, after you change it in Finder")
                if let ignored = snapshot?.ignoredFolders, !ignored.isEmpty {
                    Button("Restore Ignored (\(ignored.count))") { model.restoreIgnoredModSupport(gameID: gameID) }
                        .help(Text("Brings back mods you removed from the list without deleting their files: \(ignored.joined(separator: ", "))",
                            comment: "Menu item help; the argument is a list of folders"))
                }
                Divider()
                Button("Show Mods Folder") { model.revealModSupportFolder(gameID: gameID) }
                    .help("Opens the folder that holds the mod library in Finder")
                Toggle("Apply Changes to Running Game Automatically", isOn: $autoApply)
                    .help("While the game runs, copies each change into it right away; press F10 in game to reload")
            } label: {
                Label("More Actions", systemImage: "ellipsis.circle")
            }
            .help("Check mods, update hashes, change starting values and more")
            .disabled(busy)
            Button { showsInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
                .help("Show or hide the details of the selected mods")
        }
        if model.canApplyModsToRunningGame(gameID: gameID) {
            ToolbarItem(placement: .navigation) {
                Button { model.applyModsToRunningGame(gameID: gameID) } label: {
                    Label("Apply to Game", systemImage: "play.circle")
                }
                .help("Copy changed mods into the running game; then press F10 in game")
                .disabled(busy)
            }
        }
    }

    // MARK: - Status

    @ViewBuilder
    private var statusBar: some View {
        let activity = model.modSupportActivity(for: gameID)
        let error = model.modSupportError(for: gameID)
        let notice = model.modSupportNotice(for: gameID)
        let reload = model.showsModLiveApplyPrompt(gameID: gameID)
        if activity != nil || error != nil || notice != nil || reload {
            Divider()
            HStack(spacing: 8) {
                if let activity {
                    ProgressView().controlSize(.small)
                    Text(activity.label)
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary)
                        .help(error)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    dismissButton
                } else if reload {
                    Label("Copied to the running game. Press F10 (fn+F10) in game to reload mods.",
                        systemImage: "keyboard")
                    Spacer(minLength: 8)
                    Button("Dismiss") { model.dismissModLiveApplyPrompt(gameID: gameID) }.buttonStyle(.borderless)
                } else if let notice {
                    Label(notice, systemImage: "info.circle").foregroundStyle(.secondary)
                        .help(notice)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    dismissButton
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
            .lineLimit(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var dismissButton: some View {
        Button {
            model.dismissModSupportMessages(gameID: gameID)
        } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
        }
        .buttonStyle(.borderless)
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
    }

    static func presetHelp(_ preset: ModPreset) -> String {
        let date = preset.date.formatted(date: .abbreviated, time: .shortened)
        return preset.hasSettings
            ? String(localized: "Turns on the mods in it (\(preset.enabledMods.count)), turns the rest off and puts back the settings saved with it. Saved \(date). History can undo it.",
                comment: "Preset help; the arguments are a count and a date")
            : String(localized: "Turns on the mods in it (\(preset.enabledMods.count)) and turns the rest off. Saved \(date). History can undo it.",
                comment: "Preset help; the arguments are a count and a date")
    }

    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Mods")
        panel.prompt = String(localized: "Import")
        panel.message = importFolder.map {
            String(localized: "Choose mod folders or ZIP, RAR or 7z archives. They go into \($0).",
                comment: "Import panel message; the argument is a folder name")
        } ?? String(localized: "Choose mod folders or ZIP, RAR or 7z archives.")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.folder] + ["zip", "rar", "7z"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK {
            model.importModSupport(urls: panel.urls, into: importFolder, gameID: gameID)
        }
    }
}

// MARK: - Model helpers

enum ModLibrarySection: Hashable {
    case all, enabled, unsorted
    case folder(String)
    /// The `_Sorting Rules.md` editor.
    case rules
}

enum ModManagerSheet: Identifiable {
    case newFolder([String])
    case renameFolder(String)
    case renameMod(ManagedMod)
    case sort([String]?)
    case agent([String])
    /// The agent sheet with only its Describe job on.
    case describe([String])
    /// The agent sheet with only its Fix job on.
    case fix([String])
    case newPreset

    var id: String {
        switch self {
        case .newFolder(let ids): "new:" + ids.joined(separator: ",")
        case .renameFolder(let name): "folder:" + name
        case .renameMod(let mod): "mod:" + mod.id
        case .sort(let ids): "sort:" + (ids ?? []).joined(separator: ",")
        case .agent(let ids): "agent:" + ids.joined(separator: ",")
        case .describe(let ids): "describe:" + ids.joined(separator: ",")
        case .fix(let ids): "fix:" + ids.joined(separator: ",")
        case .newPreset: "preset"
        }
    }
}

extension ManagedMod {
    var enabledSortKey: Int { enabled ? 0 : 1 }
    var folderSortKey: String { group ?? "" }
    var addedSortKey: Date { addedAt ?? .distantPast }
}

@MainActor extension AppModel {
    func revealModSupportFolder(named folder: String, gameID: String) {
        guard let directory = modSupportModsDirectory(for: gameID) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([directory.appendingPathComponent(folder, isDirectory: true)])
    }
}

// MARK: - Inspector

private struct ModInspector: View {
    @Environment(AppModel.self) private var model
    let gameID: String
    let mods: [ManagedMod]
    let folders: [String]
    let check: ModCheckReport?
    let infos: [String: ModInfo]
    let revision: Int
    let onRename: (ManagedMod) -> Void
    let onRemove: (ManagedMod) -> Void
    let onNewFolder: ([String]) -> Void
    let onInfoSaved: () -> Void
    let onDescribe: ([String]) -> Void
    let onFix: ([String]) -> Void
    /// The mods each selected mod clashes with, by ID.
    let clashes: [String: [ManagedMod]]

    var body: some View {
        Group {
            if mods.count == 1, let mod = mods.first {
                single(mod)
            } else if mods.count > 1 {
                multiple
            } else {
                ContentUnavailableView("No Selection", systemImage: "square.dashed",
                    description: Text("Select a mod to see its details."))
            }
        }
        .disabled(model.isModSupportBusy(for: gameID))
    }

    private func single(_ mod: ManagedMod) -> some View {
        Form {
            Section {
                Text(mod.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                Toggle("Turned On", isOn: Binding(get: { mod.enabled && !mod.disabledByName }, set: {
                    model.setModSupportModsEnabled([mod.id], enabled: $0, gameID: gameID)
                }))
                .disabled(mod.disabledByName)
                .help("Turns the mod on or off for the next launch")
                .accessibilityLabel(Text("Turned On"))
                if mod.disabledByName {
                    Text("Off because its folder name starts with DISABLED. Rename the folder in Finder, then Refresh, to use it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ModInfoSections(gameID: gameID, mod: mod, info: infos[mod.id] ?? ModInfo(),
                filesKey: "\(mod.folderPath)|\(mod.fileCount)|\(revision)", onSaved: onInfoSaved,
                onDescribe: { onDescribe([mod.id]) })
                .id(mod.id)
            Section {
                LabeledContent("Folder") {
                    Picker("Folder", selection: Binding(get: { mod.group ?? "" }, set: { value in
                        model.moveModSupportMods([mod.id], toFolder: value.isEmpty ? nil : value, gameID: gameID)
                    })) {
                        Text("Unsorted").tag("")
                        ForEach(folders, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .help("The folder this mod is in. Choosing another moves it there.")
                }
                LabeledContent("Files") { Text(mod.fileCount, format: .number).monospacedDigit() }
                if let added = mod.addedAt {
                    LabeledContent("Added") { Text(added.formatted(date: .abbreviated, time: .shortened)) }
                }
                if let origin = mod.origin {
                    LabeledContent("Imported From") { Text(origin).textSelection(.enabled) }
                }
                LabeledContent("On Disk") {
                    Text(mod.folderPath).font(.caption.monospaced()).textSelection(.enabled)
                }
                if let original = infos[mod.id]?.originalName, original != mod.name {
                    LabeledContent("Original Name") { Text(original).textSelection(.enabled) }
                }
            }
            if let report = check?.mods.first(where: { $0.id == mod.id }), ModProblemList.count(report) > 0 {
                Section("Problems") {
                    ModProblemList(report: report, limit: 12)
                    Button("Ask the Agent to Fix…") { onFix([mod.id]) }
                        .help("Opens the agent with this mod; it proposes fixes and you review each change before it is applied")
                }
            }
            if let unreadable = check?.unreadable.first(where: { $0.id == mod.id }) {
                Section("Problems") {
                    Text("Check couldn't read this mod, so its problems and clashes aren't shown.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: unreadable.reason).font(.caption).textSelection(.enabled)
                }
            }
            if let partners = clashes[mod.id], !partners.isEmpty {
                Section("Clashes") {
                    Text("These are on and replace the same parts, so the game shows only one of them. Keep one on.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(partners) { partner in
                        LabeledContent(partner.name) {
                            Button("Turn Off") {
                                model.turnOffClashingMods([partner], gameID: gameID)
                            }
                            .help(Text("Turns off \(partner.name). History can undo it.", comment: "Button help; the argument is a mod"))
                        }
                    }
                }
            }
            Section {
                Button("Rename…") { onRename(mod) }
                    .help("Gives the mod a new name, here and on disk")
                Button("Show in Finder") { model.revealModSupportMod(mod.id, gameID: gameID) }
                    .help("Opens the mod's folder in Finder")
                Button("Remove…", role: .destructive) { onRemove(mod) }
                    .help("Takes the mod out of the library, after asking whether to delete its files")
            }
        }
        .formStyle(.grouped)
    }

    private var multiple: some View {
        Form {
            Section {
                Text("\(mods.count) mods selected", comment: "Inspector; the argument is a count")
                    .font(.title3.weight(.semibold))
                Text("\(mods.filter(\.enabled).count) turned on", comment: "Inspector; the argument is a count")
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Turn All On") { model.setModSupportModsEnabled(mods.map(\.id), enabled: true, gameID: gameID) }
                Button("Turn All Off") { model.setModSupportModsEnabled(mods.map(\.id), enabled: false, gameID: gameID) }
                Menu("Move To") {
                    Button("Unsorted") { model.moveModSupportMods(mods.map(\.id), toFolder: nil, gameID: gameID) }
                    ForEach(folders, id: \.self) { folder in
                        Button(folder) { model.moveModSupportMods(mods.map(\.id), toFolder: folder, gameID: gameID) }
                    }
                    Divider()
                    Button("New Folder…") { onNewFolder(mods.map(\.id)) }
                }
                Button("Ask the Agent to Describe…") { onDescribe(mods.map(\.id)) }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Sheets

/// Asks for one name.
private struct NameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let message: String?
    let initial: String
    let action: String
    let commit: (String) -> Void
    @State private var name = ""

    init(title: String, message: String?, initial: String, action: String, commit: @escaping (String) -> Void) {
        self.title = title
        self.message = message
        self.initial = initial
        self.action = action
        self.commit = commit
        _name = State(initialValue: initial)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || trimmed.contains("/") || trimmed.hasPrefix(".") || trimmed == initial)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func submit() {
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.hasPrefix("."), trimmed != initial else { return }
        commit(trimmed)
        dismiss()
    }
}

/// Rule-based suggestions, each with a checkbox; applied as one change.
private struct SortSuggestionsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let gameID: String
    let modIDs: [String]?
    @State private var suggestions: [ModSortSuggestion]?
    @State private var chosen: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sort Mods").font(.headline)
            if let suggestions {
                if suggestions.isEmpty {
                    Text("No clear matches. Mods that don't name a character in their name, archive or INI files stay where they are; the agent can look closer.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("MacGacha matched these mods to characters by their names and INI files. Untick any that look wrong.")
                        .font(.callout).foregroundStyle(.secondary)
                    List(suggestions) { suggestion in
                        Toggle(isOn: Binding(get: { chosen.contains(suggestion.id) }, set: { on in
                            if on { chosen.insert(suggestion.id) } else { chosen.remove(suggestion.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(suggestion.modName)
                                    Image(systemName: "arrow.right").foregroundStyle(.secondary).imageScale(.small)
                                    Text(suggestion.folder).fontWeight(.medium)
                                    if suggestion.createsFolder {
                                        Text("new folder").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Text(Self.reason(suggestion.reason)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                    .frame(minHeight: 220)
                }
            } else {
                ProgressView("Reading mods…").frame(maxWidth: .infinity, minHeight: 120)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(String(localized: "Move \(chosen.count) Mods", comment: "Sort sheet button; the argument is a count")) {
                    let edits = (suggestions ?? []).filter { chosen.contains($0.id) }
                        .map { ModLibraryEdit.move(modID: $0.modID, toFolder: $0.folder) }
                    model.applyModLibraryEdits(edits, kind: .sort, strict: false, gameID: gameID)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty || model.isModSupportBusy(for: gameID))
            }
        }
        .padding(20)
        .frame(width: 560)
        .task {
            let found = await model.modSortSuggestions(modIDs, gameID: gameID)
            suggestions = found
            chosen = Set(found.map(\.id))
        }
    }

    static func reason(_ reason: ModSortSuggestion.Reason) -> String {
        switch reason {
        case .name: String(localized: "The mod's name says so")
        case .archive: String(localized: "The archive or folder it came in says so")
        case .iniFile: String(localized: "An INI file's name says so")
        case .iniSections: String(localized: "Its INI sections name the character")
        case .userRule: String(localized: "One of your sorting rules")
        case .hashes: String(localized: "It uses the character's hashes")
        }
    }
}

/// History of library changes, newest first, with Undo.
private struct ModHistoryPopover: View {
    @Environment(AppModel.self) private var model
    let gameID: String
    @State private var changes: [ModLibraryChange]?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("History").font(.headline)
            if let changes {
                if changes.isEmpty {
                    Text("No changes yet. Moves, renames, sorting and agent changes show up here and can be undone.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(changes) { change in
                                HStack(alignment: .firstTextBaseline) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(Self.title(change)).strikethrough(change.undone)
                                        Text(change.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 12)
                                    if change.undone {
                                        Text("Undone").font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Button("Undo") {
                                            model.undoModLibraryChange(change.id, title: Self.title(change), gameID: gameID)
                                        }
                                        .disabled(model.isModSupportBusy(for: gameID))
                                        .help("Reverses this change. Anything changed again since is left as it is.")
                                        .accessibilityLabel(Text("Undo \(Self.title(change))",
                                            comment: "History; the argument is the change"))
                                    }
                                }
                            }
                        }
                    }
                    // A popover sizes a ScrollView to almost nothing, so give it
                    // a height: about 48 points a row, up to 320.
                    .frame(height: min(CGFloat(changes.count) * 48, 320))
                }
            } else {
                ProgressView()
            }
        }
        .padding(14)
        .frame(width: 360)
        .task(id: model.isModSupportBusy(for: gameID)) {
            guard !model.isModSupportBusy(for: gameID) else { return }
            changes = await model.modLibraryHistory(gameID: gameID)
        }
    }

    static func title(_ change: ModLibraryChange) -> String {
        switch change.kind {
        case .sort:
            String(localized: "Sorted \(change.movedMods) mods", comment: "History entry; the argument is a count")
        case .agent where change.describedMods > 0 && change.movedMods == 0 && change.editedFiles == 0:
            String(localized: "Agent: \(change.describedMods) mods described", comment: "History entry; the argument is a count")
        case .agent:
            String(localized: "Agent: mods moved or renamed: \(change.movedMods), files fixed: \(change.editedFiles)",
                comment: "History entry; the arguments are counts")
        case .preset:
            String(localized: "Applied preset \(change.subject)", comment: "History entry; the argument is a preset name")
        case .renameFolder:
            String(localized: "Renamed folder to \(change.subject)", comment: "History entry; the argument is a folder")
        case .deleteFolder:
            String(localized: "Deleted folder \(change.subject)", comment: "History entry; the argument is a folder")
        case .clash:
            String(localized: "Turned off clashing mods: \(change.subject)", comment: "History entry; the argument is a list of mods")
        case .rules:
            change.subject.isEmpty ? String(localized: "Changed sorting rules")
                : String(localized: "Changed sorting rule: \(change.subject)",
                    comment: "History entry; the argument is the rule's text")
        case .edit where change.movedMods == 0 && change.editedFiles > 0:
            change.subject.isEmpty
                ? String(localized: "Changed \(change.editedFiles) INI files", comment: "History entry; the argument is a count")
                : String(localized: "Changed \(change.editedFiles) INI files: \(change.subject)",
                    comment: "History entry; the arguments are a count and what the change was")
        case .edit:
            change.subject.isEmpty
                ? String(localized: "Moved \(change.movedMods) mods", comment: "History entry; the argument is a count")
                : String(localized: "Moved or renamed \(change.movedMods) mods: \(change.subject)",
                    comment: "History entry; the arguments are a count and a mod or folder name")
        }
    }
}
