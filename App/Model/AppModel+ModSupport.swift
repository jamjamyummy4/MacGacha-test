// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import AppKit
import Foundation
import LauncherCore
import ModSupport

/// What the panel is currently doing. A nil activity means controls are idle.
enum ModSupportActivity: Equatable {
    case installing, repairing, updating, importing, removing, saving, moving, refreshing, applyingLive
    /// Moving, renaming or sorting mods, or undoing such a change.
    case organizing
}

extension ModSupportActivity {
    var label: String {
        switch self {
        case .installing: String(localized: "Installing XXMI…")
        case .repairing: String(localized: "Repairing XXMI…")
        case .updating: String(localized: "Updating XXMI…")
        case .importing: String(localized: "Importing mod…")
        case .removing: String(localized: "Removing mod…")
        case .saving: String(localized: "Saving changes…")
        case .moving: String(localized: "Moving mods folder…")
        case .refreshing: String(localized: "Refreshing Mods…")
        case .applyingLive: String(localized: "Applying mods to the running game…")
        case .organizing: String(localized: "Organizing mods…")
        }
    }
}

enum ModSupportViewState: Equatable {
    case loading
    case ready
    case failed(String)
}

@MainActor extension AppModel {
    /// Global Star Rail is the verified profile. Global Zenless Zone Zero and
    /// Global Genshin Impact use the same D3DMetal/D3D11 candidate experimentally. Each game has its own
    /// profile and storage.
    nonisolated static func supportsModSupport(gameID: String) -> Bool {
        ModSupportProfile.find(gameID: gameID) != nil
    }

    static let defaultModSupportGame = ModSupportProfile.starRail.gameID

    /// True when the game's next launch could not inject: the selected bundle
    /// is neither the D3DMetal one injection is verified on nor one of the DXMT
    /// bundles it runs on experimentally (for example after a newer recommended
    /// Wine was selected). Launch still fails closed; this only explains why in
    /// the XXMI panel.
    func modSupportRuntimeIneligible(for gameID: String) -> Bool {
        guard let profile = ModSupportProfile.find(gameID: gameID) else { return false }
        let backend = launchSettings(for: gameID).backend
        guard let bundle = effectiveRuntimeManifest?.defaultBundle(for: backend) else { return false }
        switch backend {
        case .d3dmetal: return bundle.id.rawValue != profile.verifiedRuntimeBundleID
        case .dxmt: return !profile.experimentalRuntimeBundleIDs.contains(bundle.id.rawValue)
        }
    }

    /// True when the game's mods will load on DXMT, which is experimental.
    func modSupportUsesExperimentalRuntime(for gameID: String) -> Bool {
        guard let profile = ModSupportProfile.find(gameID: gameID),
            launchSettings(for: gameID).backend == .dxmt,
            let bundle = effectiveRuntimeManifest?.defaultBundle(for: .dxmt) else { return false }
        return profile.experimentalRuntimeBundleIDs.contains(bundle.id.rawValue)
    }

    var modSupportSnapshot: ModSupportSnapshot? { modSupportSnapshots[Self.defaultModSupportGame] }
    var modSupportViewState: ModSupportViewState {
        modSupportViewStates[Self.defaultModSupportGame] ?? .loading
    }
    var modSupportActivity: ModSupportActivity? { modSupportActivities[Self.defaultModSupportGame] }
    var modSupportPackage: BundledXXMIPackage? { modSupportPackages[Self.defaultModSupportGame] }
    var modSupportError: String? { modSupportErrors[Self.defaultModSupportGame] }
    var modSupportTask: Task<Void, Never>? { modSupportTasks[Self.defaultModSupportGame] }

    var isModSupportBusy: Bool { !modSupportActivities.isEmpty }
    var modSupportInstalledVersion: String? { modSupportInstalledVersion(for: Self.defaultModSupportGame) }
    var modSupportAvailableVersion: String? { modSupportAvailableVersion(for: Self.defaultModSupportGame) }
    var modSupportNeedsRiskAcknowledgment: Bool {
        modSupportNeedsRiskAcknowledgment(for: Self.defaultModSupportGame)
    }
    var modSupportModsDirectory: URL? { modSupportModsDirectory(for: Self.defaultModSupportGame) }

    func modSupportSnapshot(for gameID: String) -> ModSupportSnapshot? { modSupportSnapshots[gameID] }
    func modSupportViewState(for gameID: String) -> ModSupportViewState {
        modSupportViewStates[gameID] ?? .loading
    }
    func modSupportActivity(for gameID: String) -> ModSupportActivity? { modSupportActivities[gameID] }
    func modSupportPackage(for gameID: String) -> BundledXXMIPackage? { modSupportPackages[gameID] }
    func modSupportError(for gameID: String) -> String? { modSupportErrors[gameID] }
    func modSupportNotice(for gameID: String) -> String? { modSupportNotices[gameID] }

    /// "a.exe, b.dll and 3 more", for a notice about left-out program files.
    nonisolated static func skippedFilesNotice(_ files: [String]) -> String? {
        guard !files.isEmpty else { return nil }
        let shown = files.prefix(3).joined(separator: ", ")
        let list = files.count > 3
            ? String(localized: "\(shown) and \(files.count - 3) more",
                comment: "A shortened file list; the first argument is the listed names, the second how many more")
            : shown
        return String(localized: "Program files were left out because mods can't contain them: \(list). The rest of the mod works as usual.",
            comment: "Notice after importing or refreshing mods; the argument is a list of file names")
    }
    func isModSupportBusy(for gameID: String) -> Bool { modSupportActivities[gameID] != nil }
    func modSupportInstalledVersion(for gameID: String) -> String? {
        modSupportSnapshots[gameID]?.installedVersion
    }
    /// Whether the built-in package is an upgrade, the same, or older than the
    /// installed one (for example a newer package imported on its own).
    func modSupportPackageRelation(for gameID: String) -> ModPackageRelation {
        .between(installed: modSupportInstalledVersion(for: gameID), bundled: modSupportAvailableVersion(for: gameID))
    }
    func modSupportAvailableVersion(for gameID: String) -> String? {
        modSupportPackages[gameID]?.manifest.version
    }
    func modSupportNeedsRiskAcknowledgment(for gameID: String) -> Bool {
        modSupportSnapshots[gameID]?.riskAcknowledged == false
    }
    func modSupportModsDirectory(for gameID: String) -> URL? {
        modSupportSnapshots[gameID]?.modsDirectory
    }

    func refreshModSupport(gameID: String = AppModel.defaultModSupportGame) async {
        guard modSupportTasks[gameID] == nil else { return }
        if modSupportSnapshots[gameID] == nil { modSupportViewStates[gameID] = .loading }
        do {
            let snapshot = try await store(for: gameID).snapshot()
            modSupportSnapshots[gameID] = snapshot
            modSupportViewStates[gameID] = .ready
            modSupportErrors[gameID] = nil
        } catch {
            let message = launcherError(error).userMessage
            modSupportErrors[gameID] = message
            if modSupportSnapshots[gameID] == nil { modSupportViewStates[gameID] = .failed(message) }
        }
        if modSupportPackages[gameID] == nil {
            modSupportPackages[gameID] = try? await BundledXXMIPackage.load(gameID: gameID)
        }
    }

    func installBundledModSupport(gameID: String = AppModel.defaultModSupportGame) {
        installBundledModSupport(activity: .installing, gameID: gameID)
    }
    func repairBundledModSupport(gameID: String = AppModel.defaultModSupportGame) {
        installBundledModSupport(activity: .repairing, gameID: gameID)
    }
    func updateBundledModSupport(gameID: String = AppModel.defaultModSupportGame) {
        installBundledModSupport(activity: .updating, gameID: gameID)
    }

    private func installBundledModSupport(activity: ModSupportActivity, gameID: String) {
        runModSupport(activity, gameID: gameID) { store in
            let package = try await BundledXXMIPackage.load(gameID: gameID)
            try await store.install(manifest: package.manifest, archive: package.archiveURL)
        }
    }

    /// Testable seam for the same verified install used by the built-in package.
    func installModSupport(package: BundledXXMIPackage, activity: ModSupportActivity = .installing,
        gameID: String = AppModel.defaultModSupportGame) {
        runModSupport(activity, gameID: gameID) { store in
            try await store.install(manifest: package.manifest, archive: package.archiveURL)
        }
    }

    /// Installs a package the user selected explicitly, without replacing the app.
    func importModSupportPackage(from directory: URL,
        gameID: String = AppModel.defaultModSupportGame) {
        runModSupport(.updating, gameID: gameID) { store in
            let package = try await BundledXXMIPackage.load(directory: directory, gameID: gameID)
            try await store.install(manifest: package.manifest, archive: package.archiveURL)
        }
    }

    func importModSupport(from url: URL, gameID: String = AppModel.defaultModSupportGame) {
        runModSupportWithNotice(.importing, gameID: gameID, changesMods: true) { store in
            AppModel.skippedFilesNotice(try await store.importMod(from: url).skippedFiles)
        }
    }

    func setModSupportEnabled(_ id: String, enabled: Bool,
        gameID: String = AppModel.defaultModSupportGame) {
        runModSupport(.saving, gameID: gameID, changesMods: true) { store in
            try await store.setModEnabled(id: id, enabled: enabled)
        }
    }

    /// Without `deletingFiles` the folder stays on disk and refresh ignores it.
    func removeModSupport(_ id: String, deletingFiles: Bool = true, gameID: String = AppModel.defaultModSupportGame) {
        runModSupport(.removing, gameID: gameID, changesMods: true) { store in
            try await store.removeMod(id: id, deletingFiles: deletingFiles)
        }
    }

    /// Brings back every mod folder that was removed but kept on disk, disabled.
    func restoreIgnoredModSupport(gameID: String = AppModel.defaultModSupportGame) {
        runModSupport(.refreshing, gameID: gameID) { store in
            try await store.restoreIgnoredMods()
        }
    }

    func setModSupportInjection(_ enabled: Bool, acknowledgingRisk: Bool,
        gameID: String = AppModel.defaultModSupportGame) {
        runModSupport(.saving, gameID: gameID) { store in
            try await store.setInjectionEnabled(enabled, acknowledgingRisk: acknowledgingRisk)
        }
    }

    /// Log level, shader cache and hunting for the next launch.
    func setModSupportD3DXSettings(_ settings: ModD3DXSettings,
        gameID: String = AppModel.defaultModSupportGame) {
        runModSupport(.saving, gameID: gameID) { store in
            try await store.setD3DXSettings(settings)
        }
    }

    func clearModSupportShaderCache(gameID: String = AppModel.defaultModSupportGame) {
        runModSupport(.saving, gameID: gameID) { store in
            try await store.clearShaderCache()
        }
    }

    /// Earlier versions of the saved mod settings, newest first.
    func modSupportSettingsBackups(gameID: String = AppModel.defaultModSupportGame) async
        -> [ModUserSettingsBackup] {
        (try? await store(for: gameID).userSettingsBackups()) ?? []
    }

    /// Imports a d3dx_user.ini (for example from the Windows XXMI Launcher)
    /// into the game's saved mod settings.
    func importModSupportSettings(from url: URL, gameID: String = AppModel.defaultModSupportGame) {
        runModSupportWithNotice(.saving, gameID: gameID) { store in
            let result = try await store.importUserSettings(from: url)
            guard !result.unmatchedFolders.isEmpty else {
                return String(localized: "Imported \(result.variables) saved mod settings.",
                    comment: "Notice after importing a d3dx_user.ini; the argument is a count")
            }
            let folders = result.unmatchedFolders.prefix(3).joined(separator: ", ")
                + (result.unmatchedFolders.count > 3 ? "…" : "")
            return String(localized: "Imported \(result.variables) saved mod settings. Some belong to mods that aren't in your library (\(folders)); they're kept for when you add them.",
                comment: "Notice after importing a d3dx_user.ini; the arguments are a count and a list of folder names")
        }
    }

    func restoreModSupportSettings(revision: Int, gameID: String = AppModel.defaultModSupportGame) {
        runModSupport(.saving, gameID: gameID) { store in
            try await store.restoreUserSettings(revision: revision)
        }
    }

    func moveModSupportDirectory(to destination: URL,
        gameID: String = AppModel.defaultModSupportGame) {
        runModSupport(.moving, gameID: gameID) { store in
            try await store.moveModsDirectory(to: destination)
        }
    }

    /// Picks up folders the user copied into the library in Finder without
    /// moving or deleting them and reports folders that are not safe mods.
    func rescanModSupportLibrary(gameID: String = AppModel.defaultModSupportGame) {
        guard modSupportTasks[gameID] == nil, canBeginGameOrRuntimeOperation() else { return }
        modSupportActivities[gameID] = .refreshing
        modSupportErrors[gameID] = nil
        modSupportNotices[gameID] = nil
        let store = store(for: gameID)
        modSupportTasks[gameID] = Task { [weak self] in
            do {
                let result = try await store.refreshModLibrary()
                let snapshot = try await store.snapshot()
                guard let self else { return }
                self.modSupportSnapshots[gameID] = snapshot
                self.modSupportViewStates[gameID] = .ready
                self.modSupportNotices[gameID] = AppModel.skippedFilesNotice(result.skippedFiles)
                if !result.rejected.isEmpty {
                    self.modSupportErrors[gameID] = String(localized: "Some folders in the mods folder were skipped because they aren't safe mods.")
                }
            } catch {
                guard let self else { return }
                let message = launcherError(error).userMessage
                self.modSupportErrors[gameID] = message
                if self.modSupportSnapshots[gameID] == nil {
                    self.modSupportViewStates[gameID] = .failed(message)
                }
            }
            self?.modSupportActivities[gameID] = nil
            self?.modSupportTasks[gameID] = nil
        }
    }

    func isRunningLaunchState(_ gameID: String) -> Bool {
        switch launchStates[gameID] {
        case .running, .ready: true
        default: false
        }
    }

    /// Re-reads whether the running session was launched with injection. Only
    /// that session can receive an explicit live update.
    func refreshModLiveApplyEligibility(gameID: String) async {
        guard Self.supportsModSupport(gameID: gameID), isRunningLaunchState(gameID) else {
            modLiveApplyEligibility[gameID] = false
            modLiveApplyPrompts.remove(gameID)
            return
        }
        let session = await launchServices.session(gameID)
        guard isRunningLaunchState(gameID) else { modLiveApplyEligibility[gameID] = false; return }
        let eligible = session?.injection != nil && session?.state == .running
        modLiveApplyEligibility[gameID] = eligible
        if !eligible { modLiveApplyPrompts.remove(gameID) }
    }

    func canApplyModsToRunningGame(gameID: String) -> Bool {
        Self.supportsModSupport(gameID: gameID) && isRunningLaunchState(gameID)
            && modLiveApplyEligibility[gameID] == true
    }

    func showsModLiveApplyPrompt(gameID: String) -> Bool {
        modLiveApplyPrompts.contains(gameID) && canApplyModsToRunningGame(gameID: gameID)
    }

    func dismissModLiveApplyPrompt(gameID: String) {
        modLiveApplyPrompts.remove(gameID)
    }

    /// Clears the Mod Manager's status line.
    func dismissModSupportMessages(gameID: String) {
        modSupportErrors[gameID] = nil
        modSupportNotices[gameID] = nil
    }

    /// Says what a check the user asked for found, so it never ends silently.
    func noteModCheck(_ result: Result<ModCheckReport, ModSupportCheckFailure>, gameID: String) {
        switch result {
        case .failure(let failure):
            modSupportErrors[gameID] = failure.message
        case .success(let report):
            let problems = report.mods.filter {
                !$0.missingFiles.isEmpty || !$0.hiddenMissingIndexBuffers.isEmpty || !$0.emptyBuffers.isEmpty
            }.count + report.unreadable.count
            let clashes = report.conflicts.count
            modSupportErrors[gameID] = nil
            modSupportNotices[gameID] = problems == 0 && clashes == 0
                ? String(localized: "Checked the mods that are on: \(report.checkedMods). No problems or clashes.",
                    comment: "Notice after Check Mods; the argument is a count")
                : String(localized: "Checked the mods that are on: \(report.checkedMods). With problems: \(problems). Clashes: \(clashes). Click an orange badge for details.",
                    comment: "Notice after Check Mods; the arguments are counts")
        }
    }

    /// A manual, explicit request: copy the current enabled mods into the
    /// running game's snapshot. Nothing is sent to the game; the player reloads
    /// mods in game afterwards. Library edits alone only affect the next launch.
    func applyModsToRunningGame(gameID: String = AppModel.defaultModSupportGame) {
        guard modSupportTasks[gameID] == nil, canApplyModsToRunningGame(gameID: gameID),
            canBeginGameOrRuntimeOperation() else { return }
        modSupportActivities[gameID] = .applyingLive
        modSupportErrors[gameID] = nil
        modLiveApplyPrompts.remove(gameID)
        let launchServices = launchServices
        modSupportTasks[gameID] = Task { [weak self] in
            do {
                try await launchServices.applyModsToRunningGame(gameID)
                self?.modLiveApplyPrompts.insert(gameID)
            } catch {
                self?.modSupportErrors[gameID] = launcherError(error).userMessage
            }
            self?.modSupportActivities[gameID] = nil
            self?.modSupportTasks[gameID] = nil
            await self?.refreshModLiveApplyEligibility(gameID: gameID)
        }
    }

    func revealModSupportFolder(gameID: String = AppModel.defaultModSupportGame) {
        Task { await revealModSupportLibrary(gameID: gameID) }
    }

    func revealModSupportMod(_ id: String, gameID: String = AppModel.defaultModSupportGame) {
        guard modSupportSnapshots[gameID]?.mods.contains(where: { $0.id == id }) == true else { return }
        Task { await revealModSupportLibrary(gameID: gameID, modID: id) }
    }

    private func revealModSupportLibrary(gameID: String, modID: String? = nil) async {
        do {
            let directory = try await store(for: gameID).modsDirectoryURL()
            let folder = modID.flatMap { id in
                modSupportSnapshots[gameID]?.mods.first { $0.id == id }?.folderPath
            }
            guard modID == nil || folder != nil else { return }
            let url = folder.map { directory.appendingPathComponent($0, isDirectory: true) } ?? directory
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            modSupportErrors[gameID] = launcherError(error).userMessage
        }
    }

    // MARK: - Mod check, storage, logs and settings

    /// A read-only check of the enabled mods and the latest 3DMigoto log.
    func checkModSupportMods(gameID: String = AppModel.defaultModSupportGame) async
        -> Result<ModCheckReport, ModSupportCheckFailure> {
        do { return .success(try await store(for: gameID).checkMods()) }
        catch { return .failure(ModSupportCheckFailure(message: launcherError(error).userMessage)) }
    }

    func modSupportStorageUsage(gameID: String = AppModel.defaultModSupportGame) async -> ModStorageUsage? {
        try? await store(for: gameID).storageUsage()
    }

    /// Recent MacGacha warnings and errors from its event log, newest last.
    func recentModSupportProblems(limit: Int = 30) async -> [String] {
        await refreshLogs()
        return Array(logLines.filter { line in
            let level = LogEntry(line: line).level
            return level == "error" || level == "fault" || level == "warning"
        }.suffix(limit))
    }

    func openLatestModSupportEngineLog(gameID: String = AppModel.defaultModSupportGame) {
        guard let url = store(for: gameID).latestEngineLogURL() else {
            modSupportNotices[gameID] = String(localized: "There's no 3DMigoto log yet. It's saved when a game launched with mods closes, unless Log detail is Off.")
            return
        }
        NSWorkspace.shared.open(url)
    }

    func openLatestModSupportSessionLog(gameID: String = AppModel.defaultModSupportGame) {
        guard let url = store(for: gameID).latestSessionLogURL() else {
            modSupportNotices[gameID] = String(localized: "There's no game session log yet. Session logs are kept when Save session logs is on in Settings.")
            return
        }
        NSWorkspace.shared.open(url)
    }

    func revealModSupportLogs(gameID: String = AppModel.defaultModSupportGame) {
        reveal(store(for: gameID).logsDirectory, gameID: gameID)
    }

    func revealModSupportSettings(gameID: String = AppModel.defaultModSupportGame) {
        reveal(store(for: gameID).userSettingsDirectory, gameID: gameID)
    }

    private func reveal(_ url: URL, gameID: String) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            modSupportNotices[gameID] = String(localized: "That folder doesn't exist yet. It's created the first time it's needed.")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Serializes store mutations and always republishes the durable snapshot.
    /// With `changesMods`, a running game gets the change too when the user
    /// turned on automatic applying (`ModManagerPreferences.autoApply`).
    func runModSupport(_ activity: ModSupportActivity, gameID: String, changesMods: Bool = false,
        _ operation: @escaping @Sendable (ModSupportStore) async throws -> Void) {
        runModSupportWithNotice(activity, gameID: gameID, changesMods: changesMods) { store in
            try await operation(store)
            return nil
        }
    }

    /// The operation may return a notice to show in the panel.
    func runModSupportWithNotice(_ activity: ModSupportActivity, gameID: String, changesMods: Bool = false,
        _ operation: @escaping @Sendable (ModSupportStore) async throws -> String?) {
        guard modSupportTasks[gameID] == nil, canBeginGameOrRuntimeOperation() else { return }
        modSupportActivities[gameID] = activity
        modSupportErrors[gameID] = nil
        modSupportNotices[gameID] = nil
        let store = store(for: gameID)
        modSupportTasks[gameID] = Task { [weak self] in
            do {
                let notice = try await operation(store)
                let snapshot = try await store.snapshot()
                guard let self else { return }
                self.modSupportNotices[gameID] = notice
                let wasInjecting = self.modSupportSnapshots[gameID]?.injectionEnabled
                self.modSupportSnapshots[gameID] = snapshot
                self.modSupportViewStates[gameID] = .ready
                if wasInjecting != snapshot.injectionEnabled {
                    self.modSupportInjectionDidChange(enabled: snapshot.injectionEnabled)
                }
            } catch {
                guard let self else { return }
                let message = launcherError(error).userMessage
                self.modSupportErrors[gameID] = message
                if self.modSupportSnapshots[gameID] == nil {
                    self.modSupportViewStates[gameID] = .failed(message)
                }
            }
            self?.modSupportActivities[gameID] = nil
            self?.modSupportTasks[gameID] = nil
            if changesMods { self?.scheduleAutomaticLiveApply(gameID: gameID) }
        }
    }

    func store(for gameID: String) -> ModSupportStore {
        modSupportStores[gameID] ?? modSupportStore
    }
}

/// Why a mod check could not run, already worded for the user.
struct ModSupportCheckFailure: Error, Equatable {
    let message: String
}
