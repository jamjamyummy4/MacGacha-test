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
    /// Goes up after every library operation, so keys and info are read again.
    @State private var filesRevision = 0
    /// Goes up when the inspector saves a mod's info.
    @State private var infoRevision = 0
    @State private var presets: [ModPreset] = []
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
                ModAgentSheet(gameID: gameID, selectedIDs: ids, describing: true)
            case .newPreset:
                NameSheet(title: String(localized: "Save Preset"),
                    message: String(localized: "Keeps which mods are on and their saved settings (outfits, toggles). A preset with the same name is replaced."),
                    initial: "", action: String(localized: "Save")) { name in
                    model.saveModPreset(named: name, gameID: gameID)
                }
            }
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
                        warning: clashWarning(in: folder))
                        .contextMenu {
                            Button("Rename Folder…") { sheet = .renameFolder(folder) }
                            Button("Show in Finder") { model.revealModSupportFolder(named: folder, gameID: gameID) }
                            Divider()
                            Button("Delete Folder", role: .destructive) {
                                if section == .folder(folder) { section = .unsorted }
                                model.deleteModSupportFolder(folder, gameID: gameID)
                            }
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
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { sheet = .newFolder([]) } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                    .buttonStyle(.borderless)
                    .disabled(busy)
                Spacer()
            }
            .padding(10)
        }
    }

    private func sidebarRow(_ item: ModLibrarySection, title: String, systemImage: String, count: Int?,
        warning: Text? = nil) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            if let warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(warning)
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
    private var importFolder: String? {
        if case .folder(let folder) = section ?? .all { return folder }
        return nil
    }

    @ViewBuilder
    private var detail: some View {
        if section == .rules {
            SortingRulesView(gameID: gameID, folders: folders)
        } else {
            libraryDetail
        }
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
        .toolbar { toolbar }
        .inspector(isPresented: $showsInspector) {
            ModInspector(gameID: gameID, mods: selectedMods, folders: folders, check: check, infos: infos,
                revision: filesRevision,
                onRename: { sheet = .renameMod($0) }, onRemove: { removing = $0 },
                onNewFolder: { sheet = .newFolder($0) }, onInfoSaved: { infoRevision += 1 },
                onDescribe: { sheet = .describe($0) })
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
                .help(mod.disabledByName ? String(localized: "Off because its folder name starts with DISABLED.") : "")
            }
            .width(34)
            TableColumn("Name", value: \.name, comparator: String.StandardComparator.localizedStandard) { mod in
                HStack(spacing: 6) {
                    Text(mod.name)
                        .help(infos[mod.id]?.summary ?? "")
                    if keyCounts[mod.id] != nil {
                        ModTagLabel(text: String(localized: "Toggles"), automatic: true)
                    }
                    ForEach((infos[mod.id]?.tags ?? []).prefix(3), id: \.self) { tag in
                        ModTagLabel(text: tag, automatic: false)
                    }
                    if let problems = problemCount(mod), problems > 0 {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help(Text("\(problems) problems found by Check", comment: "Mod row badge; the argument is a count"))
                    }
                    let partners = clashPartners(mod)
                    if !partners.isEmpty {
                        Image(systemName: "rectangle.on.rectangle.angled")
                            .foregroundStyle(.orange)
                            .help(Text("Clashes with \(partners.formatted(.list(type: .and))): both are on and change the same parts, so only one shows in the game.",
                                comment: "Mod row badge; the argument is a list of mod names"))
                    }
                }
            }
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

    @ViewBuilder
    private func rowMenu(_ ids: [String]) -> some View {
        let mods = allMods.filter { ids.contains($0.id) }
        if !mods.isEmpty {
            Button("Turn On") { model.setModSupportModsEnabled(ids, enabled: true, gameID: gameID) }
            Button("Turn Off") { model.setModSupportModsEnabled(ids, enabled: false, gameID: gameID) }
            Divider()
            moveMenu(ids)
            if mods.count == 1, let mod = mods.first {
                Button("Rename…") { sheet = .renameMod(mod) }
            }
            Button("Find Character Folder…") { sheet = .sort(ids) }
            Button("Ask the Agent…") { sheet = .agent(ids) }
            Divider()
            if mods.count == 1, let mod = mods.first {
                Button("Show in Finder") { model.revealModSupportMod(mod.id, gameID: gameID) }
                Button("Remove…", role: .destructive) { removing = mod }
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
    }

    /// Groups of mods in the folder that are on and replace the same parts
    /// (the same hashes), from the last check. Mods for different outfits
    /// of one character use different hashes, so they never count.
    private func clashWarning(in folder: String) -> Text? {
        let inFolder = Set(allMods.filter { $0.group == folder }.map(\.name))
        let groups = (check?.conflicts ?? []).map { $0.mods.filter(inFolder.contains) }.filter { $0.count > 1 }
        guard !groups.isEmpty else { return nil }
        let list = groups.map { $0.formatted(.list(type: .and)) }.joined(separator: "; ")
        return Text("Mods that are on and change the same parts clash in the game: \(list). Turn all but one of each off.",
            comment: "Folder badge help; the argument is groups of mod names")
    }

    /// Other mods that are on and replace some of the same parts, from the last check.
    private func clashPartners(_ mod: ManagedMod) -> [String] {
        guard mod.enabled else { return [] }
        var partners: [String] = []
        for conflict in check?.conflicts ?? [] where conflict.mods.contains(mod.name) {
            for name in conflict.mods where name != mod.name && !partners.contains(name) { partners.append(name) }
        }
        return partners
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

    private func problemCount(_ mod: ManagedMod) -> Int? {
        guard let report = check?.mods.first(where: { $0.id == mod.id }) else { return nil }
        return report.missingFiles.count + report.hiddenMissingIndexBuffers.count + report.emptyBuffers.count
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
                        }
                    }
                    Menu("Delete Preset") {
                        ForEach(presets) { preset in
                            Button(preset.name, role: .destructive) { model.deleteModPreset(preset, gameID: gameID) }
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
                Button("Check Mods") { Task { check = try? await model.checkModSupportMods(gameID: gameID).get() } }
                Button("Update Outdated Hashes") {
                    model.updateOutdatedModHashes(selection.isEmpty ? nil : Array(selection), gameID: gameID)
                }
                Button("Add Character Hashes…") { chooseHashFiles() }
                Divider()
                Button("Use Saved Mod Settings as Defaults") {
                    model.makeSavedModSettingsDefaults(selection.isEmpty ? nil : Array(selection), gameID: gameID)
                }
                .help("Writes each mod's saved toggles and outfits into its INI as the starting values, so it starts that way even without saved settings")
                Button("Restore Original Defaults") {
                    model.restoreOriginalModDefaults(selection.isEmpty ? nil : Array(selection), gameID: gameID)
                }
                Divider()
                Button("Refresh from Disk") { model.rescanModSupportLibrary(gameID: gameID) }
                if let ignored = snapshot?.ignoredFolders, !ignored.isEmpty {
                    Button("Restore Ignored (\(ignored.count))") { model.restoreIgnoredModSupport(gameID: gameID) }
                }
                Divider()
                Button("Show Mods Folder") { model.revealModSupportFolder(gameID: gameID) }
                Toggle("Apply Changes to Running Game Automatically", isOn: $autoApply)
            } label: {
                Label("More Actions", systemImage: "ellipsis.circle")
            }
            .disabled(busy)
            Button { showsInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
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
                } else if reload {
                    Label("Copied to the running game. Press F10 (fn+F10) in game to reload mods.",
                        systemImage: "keyboard")
                    Spacer(minLength: 8)
                    Button("Dismiss") { model.dismissModLiveApplyPrompt(gameID: gameID) }.buttonStyle(.borderless)
                } else if let notice {
                    Label(notice, systemImage: "info.circle").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
            .lineLimit(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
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
    case newPreset

    var id: String {
        switch self {
        case .newFolder(let ids): "new:" + ids.joined(separator: ",")
        case .renameFolder(let name): "folder:" + name
        case .renameMod(let mod): "mod:" + mod.id
        case .sort(let ids): "sort:" + (ids ?? []).joined(separator: ",")
        case .agent(let ids): "agent:" + ids.joined(separator: ",")
        case .describe(let ids): "describe:" + ids.joined(separator: ",")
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
            if let report = check?.mods.first(where: { $0.id == mod.id }) {
                let problems = report.missingFiles + report.hiddenMissingIndexBuffers + report.emptyBuffers
                if !problems.isEmpty {
                    Section("Problems") {
                        ForEach(problems.prefix(12), id: \.self) { Text($0).font(.caption) }
                    }
                }
            }
            Section {
                Button("Rename…") { onRename(mod) }
                Button("Show in Finder") { model.revealModSupportMod(mod.id, gameID: gameID) }
                Button("Remove…", role: .destructive) { onRemove(mod) }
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
                                            model.undoModLibraryChange(change.id, gameID: gameID)
                                        }
                                        .disabled(model.isModSupportBusy(for: gameID))
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 320)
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
            String(localized: "Agent: \(change.movedMods) mods moved or renamed, \(change.editedFiles) files fixed",
                comment: "History entry; the arguments are counts")
        case .preset:
            String(localized: "Applied preset \(change.subject)", comment: "History entry; the argument is a preset name")
        case .renameFolder:
            String(localized: "Renamed folder to \(change.subject)", comment: "History entry; the argument is a folder")
        case .deleteFolder:
            String(localized: "Deleted folder \(change.subject)", comment: "History entry; the argument is a folder")
        case .rules:
            String(localized: "Changed sorting rules")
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
