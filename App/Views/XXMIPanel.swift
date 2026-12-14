// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import AppKit
import ModSupport
import SwiftUI
import UniformTypeIdentifiers

/// Manages the bundled XXMI compatibility package and the user's mod library.
/// Every supported game has its own package, settings and mod library; other
/// selections explain why they are unavailable.
struct XXMIPanel: View {
    @Environment(AppModel.self) private var model
    let gameID: String
    @State private var searchText = ""
    @AppStorage("xxmiModSortOrder") private var sortOrder: ModSortOrder = .nameAscending
    @State private var pendingRemoval: ManagedMod?
    @State private var confirmingRisk = false
    @State private var isDropTargeted = false
    @State private var settingsBackups: [ModUserSettingsBackup] = []
    @State private var checkingMods = false
    @State private var choosingBackup = false
    @State private var storage: ModStorageUsage?

    private var game: LauncherGame {
        LauncherGame.all.first { $0.id == gameID } ?? LauncherGame.all[0]
    }

    var body: some View {
        Group {
            if AppModel.supportsModSupport(gameID: gameID) {
                supportedContent
            } else {
                ContentUnavailableView {
                    Label("XXMI is not available for this game", systemImage: "wrench")
                } description: {
                    Text("XXMI mod support is available for Global Honkai: Star Rail, Zenless Zone Zero and Genshin Impact on the D3DMetal runtime. It is not available for \(game.name), and this game will never be modified.")
                }
            }
        }
        .navigationTitle("XXMI")
        .task {
            guard AppModel.supportsModSupport(gameID: gameID) else { return }
            await model.refreshModSupport(gameID: gameID)
        }
        .task(id: model.launchState(for: gameID)) {
            await model.refreshModLiveApplyEligibility(gameID: gameID)
        }
        .confirmationDialog("Enable mod injection?", isPresented: $confirmingRisk) {
            Button("Enable Mods", role: .destructive) {
                model.setModSupportInjection(true, acknowledgingRisk: true, gameID: gameID)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Mods inject code into the game. HoYoverse may treat this as cheating and permanently ban the account. Enable only if you accept that risk.")
        }
        .sheet(isPresented: $checkingMods) {
            ModCheckSheet(gameID: gameID)
        }
        #if DEBUG
        // `-MacGachaDebugModCheck` (see DebugCapture).
        .onChange(of: DebugCapture.shared.openModCheck, initial: true) { _, open in
            if open { checkingMods = true }
        }
        .onChange(of: DebugCapture.shared.openRestoreMenu) { _, open in choosingBackup = open }
        #endif
        .sheet(item: $pendingRemoval) { mod in
            RemoveModSheet(mod: mod) { deletingFiles in
                model.removeModSupport(mod.id, deletingFiles: deletingFiles, gameID: gameID)
            }
        }
    }

    private var supportedContent: some View {
        Group {
            if model.modSupportSnapshot(for: gameID) == nil,
                model.modSupportViewState(for: gameID) == .loading {
                ProgressView("Checking XXMI…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if case .failed(let message) = model.modSupportViewState(for: gameID),
                model.modSupportSnapshot(for: gameID) == nil {
                ContentUnavailableView {
                    Label("XXMI could not be checked", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await model.refreshModSupport(gameID: gameID) } }
                }
            } else {
                Form {
                    packageSection
                    injectionSection
                    if model.canApplyModsToRunningGame(gameID: gameID) {
                        runningGameSection
                    }
                    modsSection
                    folderSection
                    modCheckSection
                    warningsAndLogsSection
                    savedSettingsSection
                    storageSection
                    advancedSection
                }
                .formStyle(.grouped)
            }
        }
    }

    // MARK: - Package

    private var packageRelationNote: String? {
        switch model.modSupportPackageRelation(for: gameID) {
        case .bundledOlder:
            String(localized: "The installed package is newer than the one built into this app. To repair it, import the same package again.")
        case .unknownOrder:
            String(localized: "The installed package is not a regular release. Import a release package or use the built-in one.")
        default: nil
        }
    }

    private var packageSection: some View {
        Section {
            LabeledContent("Installed") {
                Text(model.modSupportInstalledVersion(for: gameID) ?? String(localized: "Not installed"))
                    .foregroundStyle(model.modSupportInstalledVersion(for: gameID) == nil ? .secondary : .primary)
                    .monospacedDigit()
            }
            LabeledContent("Available") {
                Text(model.modSupportAvailableVersion(for: gameID) ?? String(localized: "Built-in package unavailable"))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let activity = model.modSupportActivity(for: gameID) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(activityLabel(activity))
                    Spacer()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(activityLabel(activity))
            }
            if let error = model.modSupportError(for: gameID) {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.modSupportNotice(for: gameID) {
                Label(notice, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = packageRelationNote {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if model.modSupportSnapshot(for: gameID)?.isInstalled == true {
                    switch model.modSupportPackageRelation(for: gameID) {
                    case .same:
                        Button("Repair") { model.repairBundledModSupport(gameID: gameID) }
                    case .bundledNewer:
                        Button("Update") { model.updateBundledModSupport(gameID: gameID) }
                    case .bundledOlder, .unknownOrder:
                        // Never a silent downgrade: the button names the version it installs.
                        if let bundled = model.modSupportAvailableVersion(for: gameID) {
                            Button("Use Built-in \(bundled)") { model.repairBundledModSupport(gameID: gameID) }
                        }
                    case .notInstalled, .noBundledPackage:
                        EmptyView()
                    }
                } else {
                    Button("Install") { model.installBundledModSupport(gameID: gameID) }
                }
                Button("Import Package…") { choosePackage() }
                Spacer()
            }
            .disabled(model.isModSupportBusy(for: gameID))
        } header: {
            Text("Package")
        } footer: {
            Text("Installing the package does not turn injection on. A package imported from a folder replaces the built-in version only after every file is verified.")
        }
    }

    // MARK: - Injection

    private var injectionSection: some View {
        Section {
            Toggle("Inject XXMI on next launch", isOn: injectionBinding)
                .disabled(model.isModSupportBusy(for: gameID)
                    || (model.modSupportSnapshot(for: gameID)?.isInstalled != true
                        && model.modSupportSnapshot(for: gameID)?.injectionEnabled != true))
                .help("Mod injection applies to the next launch, not a running game")
            if model.modSupportSnapshot(for: gameID)?.injectionEnabled == true,
                model.modSupportSnapshot(for: gameID)?.isInstalled != true {
                Label("Injection is on, but the package is not installed. The game will not start until XXMI is installed or injection is turned off.",
                    systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if model.modSupportSnapshot(for: gameID)?.injectionEnabled == true,
                model.modSupportRuntimeIneligible(for: gameID) {
                Label("Mods work with D3DMetal on Wine 11.20 with D3DMetal 4.0b3, or experimentally with DXMT on MacGacha Wine 11.22 or 11.20. The selected runtime isn't one of these, so the game will not start with injection on. Choose one of them in Dependencies, or turn injection off.",
                    systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if model.modSupportSnapshot(for: gameID)?.injectionEnabled == true,
                model.modSupportUsesExperimentalRuntime(for: gameID) {
                Label("Mods on DXMT are experimental. If a mod looks wrong or the game doesn't start, set Graphics to D3DMetal in Game Settings.",
                    systemImage: "flask")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if model.modSupportNeedsRiskAcknowledgment(for: gameID) {
                Text("Turning injection on asks for a ban-risk acknowledgment first. Mods are off until you enable them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Injection")
        } footer: {
            Text("Changes apply to the next launch. A running game keeps the mods it started with.")
        }
    }

    // MARK: - Running game

    /// Offered only while a session launched with injection is running. The
    /// update is a manual action; nothing watches the library or sends keys.
    /// Its button sits beside Done in the sheet toolbar (`PanelSheet`).
    private var runningGameSection: some View {
        Section {
            if model.showsModLiveApplyPrompt(gameID: gameID) {
                HStack(alignment: .top, spacing: 8) {
                    Label("Mods were copied to the running game. Switch to the game and press F10 (fn+F10 on a Mac keyboard) to reload them.",
                        systemImage: "keyboard")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Dismiss") { model.dismissModLiveApplyPrompt(gameID: gameID) }
                        .buttonStyle(.borderless)
                }
            }
        } header: {
            Text("Running Game")
        } footer: {
            Text("Copies your enabled mods into the running game. Nothing changes in game until you reload mods there; don't press F10 while MacGacha is applying. Editing the library alone only affects the next launch.")
        }
    }

    // MARK: - Folder

    private var folderSection: some View {
        Section {
            LabeledContent("Mods Folder") {
                Text(model.modSupportModsDirectory(for: gameID)?.path ?? String(localized: "Not available"))
                    .foregroundStyle(model.modSupportModsDirectory(for: gameID) == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button("Move Mods Folder…") { chooseModsFolderDestination() }
                    .disabled(model.isModSupportBusy(for: gameID))
                Spacer()
            }
        } header: {
            Text("Mods Folder")
        } footer: {
            Text("Moving the folder copies your imported mods to the new location and removes the old folder. Existing files are never overwritten.")
        }
    }

    // MARK: - Mods

    private var modsSection: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search Mods", text: $searchText)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search Mods")
                Picker("Sort Mods", selection: $sortOrder) {
                    ForEach(ModSortOrder.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Sort Mods")
            }
            dropZone
            if mods.isEmpty {
                Text(searchText.isEmpty
                    ? String(localized: "No mods are imported yet. Add a folder or ZIP archive to get started.")
                    : String(localized: "No mods match your search."))
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else {
                ForEach(mods) { mod in
                    ModRow(mod: mod, busy: model.isModSupportBusy(for: gameID),
                        onToggle: { model.setModSupportEnabled(mod.id, enabled: $0, gameID: gameID) },
                        onReveal: { model.revealModSupportMod(mod.id, gameID: gameID) },
                        onRemove: { pendingRemoval = mod })
                }
            }
        } header: {
            HStack {
                Text("Mods")
                Spacer()
                Button("Show Mods Folder") { model.revealModSupportFolder(gameID: gameID) }
                    .buttonStyle(.link)
                    .accessibilityLabel("Show Mods Folder in Finder")
                Button("Refresh") { model.rescanModSupportLibrary(gameID: gameID) }
                    .disabled(model.isModSupportBusy(for: gameID))
                if let ignored = model.modSupportSnapshot(for: gameID)?.ignoredFolders, !ignored.isEmpty {
                    Button("Restore Ignored (\(ignored.count))") { model.restoreIgnoredModSupport(gameID: gameID) }
                        .disabled(model.isModSupportBusy(for: gameID))
                        .help(ignored.joined(separator: "\n"))
                }
                Button("Import…") { chooseMod() }
                    .disabled(model.isModSupportBusy(for: gameID))
            }
        } footer: {
            Text("Enabled mods are copied into each new launch, so editing or removing them never changes a running game. Only mod folders and ZIP archives are accepted.")
        }
    }

    private var mods: [ManagedMod] {
        model.filteredModSupportMods(matching: searchText, gameID: gameID, sortedBy: sortOrder)
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color(nsColor: .quaternaryLabelColor).opacity(0.08))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isDropTargeted ? Color.accentColor : Color(nsColor: .separatorColor),
                        style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
            .overlay {
                Label(isDropTargeted ? String(localized: "Drop to import") : String(localized: "Drop a mod folder or ZIP here"),
                    systemImage: isDropTargeted ? "arrow.down.circle.fill" : "square.and.arrow.down")
                    .foregroundStyle(.secondary)
            }
            .frame(height: 56)
            .dropDestination(for: URL.self) { urls, _ in
                guard !model.isModSupportBusy(for: gameID), urls.count == 1,
                    let url = urls.first else { return false }
                model.importModSupport(from: url, gameID: gameID)
                return true
            } isTargeted: { isDropTargeted = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Import mods")
            .accessibilityHint("Drop a folder or ZIP archive to import a mod")
            .accessibilityValue(isDropTargeted ? String(localized: "Ready to import") : "")
    }

    // MARK: - Advanced

    private var d3dxSettings: ModD3DXSettings {
        model.modSupportSnapshot(for: gameID)?.d3dxSettings ?? ModD3DXSettings()
    }

    private func updateD3DXSettings(_ change: (inout ModD3DXSettings) -> Void) {
        guard !model.isModSupportBusy(for: gameID) else { return }
        var settings = d3dxSettings
        change(&settings)
        guard settings != d3dxSettings else { return }
        model.setModSupportD3DXSettings(settings, gameID: gameID)
    }

    // MARK: - Mod check

    private var modCheckSection: some View {
        Section {
            HStack(alignment: .center, spacing: 12) {
                Text("Find missing files, empty buffers, mods that replace the same parts, and the warnings from the last game")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Check Mods…") { checkingMods = true }
            }
        } header: {
            Text("Mod Check")
        }
    }

    // MARK: - Warnings and logs

    private var warningsAndLogsSection: some View {
        Section {
            Toggle("Mute on-screen warnings", isOn: Binding(
                get: { d3dxSettings.muteWarnings },
                set: { value in updateD3DXSettings { $0.muteWarnings = value } }))
                .help("Hides 3DMigoto's orange messages and their beep in game, like Mute Warnings in the XXMI Launcher. They're still saved to the log and shown in Check Mods.")
            Picker("Log detail", selection: Binding(
                get: { d3dxSettings.logLevel },
                set: { value in updateD3DXSettings { $0.logLevel = value } })) {
                Text("Off").tag(ModD3DXSettings.LogLevel.disabled)
                Text("Problems only").tag(ModD3DXSettings.LogLevel.warning)
                Text("Detailed").tag(ModD3DXSettings.LogLevel.info)
                Text("Everything (slow)").tag(ModD3DXSettings.LogLevel.debug)
            }
            .help("How much 3DMigoto writes to d3d11_log.txt, which MacGacha copies to its Logs folder.")
            HStack(spacing: 8) {
                Button("Open 3DMigoto Log") { model.openLatestModSupportEngineLog(gameID: gameID) }
                Button("Open Session Log") { model.openLatestModSupportSessionLog(gameID: gameID) }
                Button("Show Logs Folder") { model.revealModSupportLogs(gameID: gameID) }
                Spacer()
            }
        } header: {
            Text("Warnings and Logs")
        } footer: {
            Text("Muted warnings are still saved to the log and listed in Check Mods. The 3DMigoto log is from the last game launched with mods; the session log is MacGacha's record of preparing it.")
        }
    }

    // MARK: - Saved mod settings

    private var savedSettingsSection: some View {
        Section {
            HStack(spacing: 8) {
                // A button with a popover rather than a Menu: a Menu in a Form draws
                // borderless, unlike the buttons beside it.
                Button("Restore Saved Mod Settings") { choosingBackup = true }
                    .popover(isPresented: $choosingBackup, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 6) {
                            if settingsBackups.isEmpty {
                                Text("No earlier versions yet").foregroundStyle(.secondary)
                            }
                            ForEach(settingsBackups) { backup in
                                Button(String(localized: "Version \(backup.revision) (\(Self.backupDetail(backup)))")) {
                                    choosingBackup = false
                                    model.restoreModSupportSettings(revision: backup.revision, gameID: gameID)
                                }
                            }
                        }
                        .padding(12)
                    }
                Button("Import d3dx_user.ini…") { chooseUserSettings() }
                Button("Show Saved Settings") { model.revealModSupportSettings(gameID: gameID) }
                Spacer()
            }
            .disabled(model.isModSupportBusy(for: gameID))
        } header: {
            Text("Saved Mod Settings")
        } footer: {
            Text("The toggles and values mods remember (d3dx_user.ini). MacGacha keeps the last 10 versions; restoring one while the game is running discards that session's changes.")
        }
        .task(id: model.isModSupportBusy(for: gameID)) {
            guard !model.isModSupportBusy(for: gameID) else { return }
            settingsBackups = await model.modSupportSettingsBackups(gameID: gameID)
        }
    }

    // MARK: - Advanced

    private var advancedSection: some View {
        Section {
            Toggle("Keep shader cache between launches", isOn: Binding(
                get: { d3dxSettings.shaderCache },
                set: { value in updateD3DXSettings { $0.shaderCache = value } }))
                .help("Keeps 3DMigoto's shader matches and the shaders it compiles for the mod package and your mods, so later launches skip that work and the game stutters less as new areas load. Turning this off deletes the cache.")
            Picker("Hunting", selection: Binding(
                get: { d3dxSettings.hunting ?? -1 },
                set: { value in updateD3DXSettings { $0.hunting = value < 0 ? nil : value } })) {
                Text("Package default").tag(-1)
                Text("Off").tag(0)
                Text("On").tag(1)
                Text("Off until toggled in game").tag(2)
            }
            Text("Hunting is a 3DMigoto tool for mod makers: its keys highlight and skip the game's shaders and buffers to find their hashes. On turns those keys on; \"Off until toggled in game\" keeps them off until its own key is pressed. For playing, Off or the package default is best.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Advanced")
        } footer: {
            Text("Changes apply to the next launch. A running game keeps the mods it started with.")
        }
    }

    // MARK: - Storage

    /// "Dec 14, 2026 at 7:02 PM · 86 KB": when the version was put aside, and its size.
    nonisolated static func backupDetail(_ backup: ModUserSettingsBackup) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(backup.size), countStyle: .file)
        guard let date = backup.date else { return size }
        return date.formatted(date: .abbreviated, time: .shortened) + " · " + size
    }

    /// "0 KB" rather than the formatter's "Zero KB" or "0 bytes"; sizes start at KB.
    nonisolated static func byteCount(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: value)
    }

    private func sizeText(_ bytes: Int64??) -> Text {
        switch bytes {
        case .some(.some(let value)): Text(Self.byteCount(value))
        case .some(.none): Text("Unavailable")
        case .none: Text(verbatim: "…")
        }
    }

    private var storageSection: some View {
        Section {
            LabeledContent("Mods library") { sizeText(storage.map(\.library)) }
            LabeledContent("XXMI package versions") { sizeText(storage.map(\.packages)) }
            LabeledContent("Shader cache") {
                HStack(spacing: 12) {
                    sizeText(storage.map(\.shaderCache))
                    Button("Clear") { model.clearModSupportShaderCache(gameID: gameID) }
                        .disabled(model.isModSupportBusy(for: gameID))
                        .accessibilityLabel("Clear Shader Cache")
                }
            }
            LabeledContent("Launch sessions") { sizeText(storage.map(\.sessions)) }
        } header: {
            Text("Storage")
        } footer: {
            Text("Launch sessions are removed after each game. While a game runs, its session shares space with your library, so it may be counted twice here.")
        }
        .task(id: model.isModSupportBusy(for: gameID)) {
            guard !model.isModSupportBusy(for: gameID) else { return }
            storage = await model.modSupportStorageUsage(gameID: gameID)
        }
    }

    // MARK: - Actions and labels

    private var injectionBinding: Binding<Bool> {
        Binding(
            get: { model.modSupportSnapshot(for: gameID)?.injectionEnabled ?? false },
            set: { enabled in
                guard !model.isModSupportBusy(for: gameID) else { return }
                if enabled, model.modSupportNeedsRiskAcknowledgment(for: gameID) {
                    confirmingRisk = true
                } else {
                    model.setModSupportInjection(enabled, acknowledgingRisk: false, gameID: gameID)
                }
            }
        )
    }

    private func activityLabel(_ activity: ModSupportActivity) -> String {
        switch activity {
        case .installing: String(localized: "Installing XXMI…")
        case .repairing: String(localized: "Repairing XXMI…")
        case .updating: String(localized: "Updating XXMI…")
        case .importing: String(localized: "Importing mod…")
        case .removing: String(localized: "Removing mod…")
        case .saving: String(localized: "Saving changes…")
        case .moving: String(localized: "Moving mods folder…")
        case .refreshing: String(localized: "Refreshing Mods…")
        case .applyingLive: String(localized: "Applying mods to the running game…")
        }
    }

    private func chooseMod() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Mod")
        panel.prompt = String(localized: "Import")
        panel.message = String(localized: "Choose a mod folder or ZIP archive.")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder] + [UTType(filenameExtension: "zip")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url { model.importModSupport(from: url, gameID: gameID) }
    }

    private func chooseModsFolderDestination() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Move Mods Folder")
        panel.prompt = String(localized: "Move Here")
        let folderName = ModSupportProfile.find(gameID: gameID)?.suggestedLibraryFolderName
            ?? "MacGacha-Mods"
        panel.message = String(localized: "Choose where to create the mods folder. \(folderName) is added inside it.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let parent = panel.url {
            let destination = parent.appendingPathComponent(folderName, isDirectory: true)
            model.moveModSupportDirectory(to: destination, gameID: gameID)
        }
    }

    private func chooseUserSettings() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Saved Mod Settings")
        panel.prompt = String(localized: "Import")
        panel.message = String(localized: "Choose a d3dx_user.ini, for example from the XXMI Launcher on Windows. Its values replace the matching saved settings; the previous version can be restored.")
        panel.allowedContentTypes = [UTType(filenameExtension: "ini") ?? .plainText]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            model.importModSupportSettings(from: url, gameID: gameID)
        }
    }

    private func choosePackage() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import XXMI Package")
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the folder containing the XXMI package manifest and ZIP archive.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            model.importModSupportPackage(from: url, gameID: gameID)
        }
    }
}

private struct ModRow: View {
    let mod: ManagedMod
    let busy: Bool
    let onToggle: @MainActor @Sendable (Bool) -> Void
    let onReveal: @MainActor @Sendable () -> Void
    let onRemove: @MainActor @Sendable () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(mod.name).font(.body)
                Text("\(mod.fileCount) files", comment: "Number of files in an imported mod; the argument is a count")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if mod.disabledByName {
                    Text("Off because its folder name starts with DISABLED. Rename the folder in Finder, then Refresh, to use it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Toggle("Enabled", isOn: Binding(get: { mod.enabled && !mod.disabledByName }, set: onToggle))
                .labelsHidden()
                .disabled(busy || mod.disabledByName)
                .accessibilityLabel(Text("Enable \(mod.name)", comment: "Mod toggle; the argument is the mod's name"))
            Button(action: onReveal) {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
            .accessibilityLabel(Text("Show \(mod.name) in Finder", comment: "Reveal a mod folder; the argument is the mod's name"))
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(busy)
            .help("Remove Mod")
            .accessibilityLabel(Text("Remove \(mod.name)", comment: "Remove a mod; the argument is the mod's name"))
        }
        .padding(.vertical, 2)
    }
}

/// Removing a mod either deletes its library folder or keeps it on disk and
/// stops MacGacha from picking it up again on Refresh.
private struct RemoveModSheet: View {
    @Environment(\.dismiss) private var dismiss
    let mod: ManagedMod
    let remove: (Bool) -> Void
    @State private var deletingFiles = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Remove \(mod.name)?", comment: "Mod removal confirmation; the argument is the mod's name")
                .font(.headline)
            Toggle("Delete mod files from disk too", isOn: $deletingFiles)
            Group {
                if deletingFiles {
                    Text("The mod's folder in your mods library is deleted. The original folder or ZIP you imported from is not changed.")
                } else {
                    Text("The mod's folder stays in your mods library, and MacGacha ignores it, even when you refresh. Use Restore Ignored to bring it back.")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(role: .destructive) {
                    remove(deletingFiles)
                    dismiss()
                } label: {
                    if deletingFiles { Text("Delete Mod") } else { Text("Remove Mod") }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
