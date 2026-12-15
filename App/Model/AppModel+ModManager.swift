// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
import ModSupport

/// Mod Manager settings, kept in user defaults.
enum ModManagerPreferences {
    /// Copy library changes into a running game a moment after they're made.
    static let autoApplyKey = "modManagerAutoApply"
    static let agentProviderKey = "modManagerAgentProvider"
    static let agentModelKey = "modManagerAgentModel"
    static let claudePathKey = "modManagerClaudePath"

    static var autoApply: Bool { UserDefaults.standard.bool(forKey: autoApplyKey) }
}

/// Debounced automatic live applies, one pending per game.
@MainActor private enum AutomaticLiveApply {
    static var pending: [String: Task<Void, Never>] = [:]
}

@MainActor extension AppModel {
    // MARK: - Running game

    /// After a library change, and only with automatic applying on and a
    /// game running with mods: waits for changes to settle, then copies the
    /// changed mods into the game. The player still reloads in game (F10).
    func scheduleAutomaticLiveApply(gameID: String) {
        guard ModManagerPreferences.autoApply, canApplyModsToRunningGame(gameID: gameID) else { return }
        AutomaticLiveApply.pending[gameID]?.cancel()
        AutomaticLiveApply.pending[gameID] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self else { return }
            // Busy with another change: that one schedules its own apply.
            guard self.modSupportTasks[gameID] == nil else { return }
            AutomaticLiveApply.pending[gameID] = nil
            self.applyModsToRunningGame(gameID: gameID)
        }
    }

    // MARK: - Library edits

    func moveModSupportMods(_ ids: [String], toFolder folder: String?, gameID: String) {
        guard !ids.isEmpty else { return }
        let edits = ids.map { ModLibraryEdit.move(modID: $0, toFolder: folder) }
        // Unsorted gets a name too, so every move has the same History title.
        applyModLibraryEdits(edits, kind: .edit, subject: folder ?? String(localized: "Unsorted"), gameID: gameID)
    }

    func renameModSupportMod(_ id: String, to name: String, gameID: String) {
        applyModLibraryEdits([.rename(modID: id, name: name)], kind: .edit, subject: name, gameID: gameID)
    }

    func createModSupportFolder(_ name: String, moving ids: [String] = [], gameID: String) {
        let edits = [ModLibraryEdit.createFolder(name)] + ids.map { .move(modID: $0, toFolder: name) }
        applyModLibraryEdits(edits, kind: .edit, subject: name, gameID: gameID)
    }

    func setModSupportModsEnabled(_ ids: [String], enabled: Bool, gameID: String) {
        guard !ids.isEmpty else { return }
        runModSupport(.saving, gameID: gameID, changesMods: true) { store in
            try await store.setModsEnabled(ids: ids, enabled: enabled)
        }
    }

    /// Turns clashing mods off as one change History can undo, with a notice.
    func turnOffClashingMods(_ mods: [ManagedMod], gameID: String) {
        guard !mods.isEmpty else { return }
        let names = ListFormatter.localizedString(byJoining: mods.map(\.name))
        runModSupportWithNotice(.saving, gameID: gameID, changesMods: true) { store in
            _ = try await store.applyLibraryEdits(mods.map { .setEnabled(modID: $0.id, enabled: false) },
                kind: .clash, subject: names, strict: false)
            return String(localized: "Turned off: \(names). History can undo it.",
                comment: "Notice after resolving a mod clash; the argument is a list of mod names")
        }
    }

    func renameModSupportFolder(_ name: String, to newName: String, gameID: String) {
        runModSupport(.organizing, gameID: gameID, changesMods: true) { store in
            try await store.renameModFolder(name, to: newName)
        }
    }

    /// Its mods move to Unsorted; the folder goes when nothing else is in it.
    func deleteModSupportFolder(_ name: String, gameID: String) {
        runModSupport(.organizing, gameID: gameID, changesMods: true) { store in
            try await store.deleteModFolder(name)
        }
    }

    /// Imports one after another; the notice sums up what happened.
    func importModSupport(urls: [URL], into folder: String?, gameID: String) {
        guard !urls.isEmpty else { return }
        runModSupportWithNotice(.importing, gameID: gameID, changesMods: true) { store in
            var imported = 0
            var failed: [String] = []
            var skipped: [String] = []
            for url in urls {
                do {
                    skipped += try await store.importMod(from: url, into: folder).skippedFiles
                    imported += 1
                } catch LauncherError.cancelled {
                    throw LauncherError.cancelled
                } catch {
                    // A single import keeps its own error message.
                    if urls.count == 1 { throw error }
                    failed.append(url.lastPathComponent)
                }
            }
            var notices: [String] = []
            if urls.count > 1 {
                notices.append(String(localized: "Mods imported: \(imported) of \(urls.count).",
                    comment: "Notice after importing several mods; the arguments are counts"))
            }
            if !failed.isEmpty {
                notices.append(String(localized: "Couldn't import: \(failed.joined(separator: ", ")).",
                    comment: "Notice after importing several mods; the argument is a list of file names"))
            }
            if let skippedNotice = AppModel.skippedFilesNotice(skipped) { notices.append(skippedNotice) }
            return notices.isEmpty ? nil : notices.joined(separator: " ")
        }
    }

    /// Applies edits as one change that can be undone. Not strict by
    /// default: an edit that can't be made (a name already taken) is left
    /// out and its reason shown, rather than a generic error.
    func applyModLibraryEdits(_ edits: [ModLibraryEdit], kind: ModLibraryChange.Kind, subject: String = "",
        strict: Bool = false, gameID: String) {
        guard !edits.isEmpty else { return }
        runModSupportWithNotice(.organizing, gameID: gameID, changesMods: true) { store in
            let result = try await store.applyLibraryEdits(edits, kind: kind, subject: subject, strict: strict)
            guard !result.skipped.isEmpty else { return nil }
            let shown = result.skipped.prefix(3).joined(separator: "; ")
            return String(localized: "\(result.skipped.count) changes were left out: \(shown)",
                comment: "Notice after organizing mods; the arguments are a count and the first reasons")
        }
    }

    /// Adds the hashes in character fix scripts or hash.json files. Sorting
    /// and the agent use them to tell whose mod is whose, and Update
    /// Outdated Hashes uses the updates they list.
    func importModHashes(from urls: [URL], gameID: String) {
        guard !urls.isEmpty else { return }
        runModSupportWithNotice(.organizing, gameID: gameID) { store in
            let result = try await store.importHashes(from: urls)
            guard result.characterHashes > 0 || result.updates > 0 else {
                return String(localized: "No hashes found in these files.",
                    comment: "Notice after adding character hash files")
            }
            return String(localized: "Known hashes added: \(result.characterHashes) (characters: \(result.characters)). Hash updates added: \(result.updates).",
                comment: "Notice after adding character hash files; the arguments are counts")
        }
    }

    /// Replaces hashes a game update replaced, in the given mods (or every
    /// mod that is on), as one change that History can undo.
    func updateOutdatedModHashes(_ ids: [String]?, gameID: String) {
        runModSupportWithNotice(.organizing, gameID: gameID, changesMods: true) { store in
            let edits = try await store.outdatedHashEdits(modIDs: ids)
            guard !edits.isEmpty else {
                return String(localized: "No outdated hashes found. If mods stopped showing after a game update, add a newer fix script with Add Character Hashes.",
                    comment: "Notice after Update Outdated Hashes")
            }
            let result = try await store.applyLibraryEdits(edits, kind: .edit,
                subject: String(localized: "Outdated hashes", comment: "History entry for Update Outdated Hashes"),
                strict: false)
            var notice = String(localized: "Updated outdated hashes. INI files changed: \(result.change?.editedFiles ?? 0). History can undo it.",
                comment: "Notice after Update Outdated Hashes; the argument is a count")
            if !result.skipped.isEmpty {
                let shown = result.skipped.prefix(3).joined(separator: "; ")
                notice += " " + String(localized: "\(result.skipped.count) changes were left out: \(shown)",
                    comment: "Notice after organizing mods; the arguments are a count and the first reasons")
            }
            return notice
        }
    }

    // MARK: - Sorting rules

    /// What saving the rules editor did.
    enum SortingRulesSave {
        case saved(ModSortingRules)
        /// The file changed outside MacGacha (Finder, a text editor), so
        /// nothing was written; this is what it holds now.
        case reloaded(ModSortingRules)
        case failed(String)
    }

    func modSortingRules(gameID: String) async -> ModSortingRules? {
        try? await store(for: gameID).sortingRules()
    }

    /// Saves the editor's rules over the file it read, as a change History can undo.
    func saveModSortingRules(_ rules: [ModSortingRule], over base: ModSortingRules,
        gameID: String) async -> SortingRulesSave {
        let store = store(for: gameID)
        do {
            return .saved(try await store.saveSortingRules(rules, over: base))
        } catch is ModSortingRulesChanged {
            if let current = try? await store.sortingRules() { return .reloaded(current) }
            return .failed(String(localized: "The sorting rules file couldn't be read."))
        } catch {
            return .failed(launcherError(error).userMessage)
        }
    }

    func modAgentNotes(gameID: String) async -> String {
        await store(for: gameID).agentNotes()
    }

    func modAgentNotesURL(gameID: String) async -> URL? {
        await store(for: gameID).agentNotesURL()
    }

    func modSortingRulesURL(gameID: String) async -> URL? {
        try? await store(for: gameID).sortingRulesURL()
    }

    /// Keeps a reviewed plan's notes, and the suggestions the user turned
    /// down, so the next run doesn't repeat them. Best effort.
    func recordModAgentReview(_ plan: ModAgentPlan, declined: [ModLibraryEdit], gameID: String) {
        let store = store(for: gameID)
        Task { try? await store.recordAgentReview(plan, declined: declined) }
    }

    // MARK: - Mod info and keys

    func modInfo(gameID: String) async -> [String: ModInfo] {
        await store(for: gameID).modInfo()
    }

    /// Saves what the user wrote about a mod; nil, or why it couldn't be saved.
    func saveModInfo(_ info: ModInfo, modID: String, gameID: String) async -> String? {
        do {
            try await store(for: gameID).saveModInfo(info, for: modID)
            return nil
        } catch {
            return launcherError(error).userMessage
        }
    }

    func modControls(_ modID: String, gameID: String) async -> ModControls? {
        try? await store(for: gameID).modControls(modID: modID)
    }

    func modKeyCounts(gameID: String) async -> [String: Int] {
        (try? await store(for: gameID).modKeyCounts()) ?? [:]
    }

    /// Binds one of a mod's keys (or its back key) to `value` in the mod's
    /// INI, as a change History can undo.
    func rebindModKey(_ binding: ModKeyBinding, back: Bool = false, to value: String, modID: String,
        gameID: String) {
        let subject = modSupportSnapshot(for: gameID)?.mods.first { $0.id == modID }?.name ?? ""
        runModSupportWithNotice(.organizing, gameID: gameID, changesMods: true) { store in
            let edit: ModLibraryEdit
            do {
                edit = try await store.keyRebindEdit(modID: modID, file: binding.file, section: binding.section,
                    back: back, to: value)
            } catch let error as ModININotText {
                return String(localized: "\(error.file) isn't plain text MacGacha can safely change, so the key wasn't changed.",
                    comment: "Notice after rebinding a mod key; the argument is a file")
            }
            try await store.applyLibraryEdits([edit], kind: .edit, subject: subject)
            return String(localized: "Key changed to \(ModKeyNames.display(value)). Press F10 in the game to reload mods.",
                comment: "Notice after rebinding a mod key; the argument is a key")
        }
    }

    // MARK: - Saved settings, defaults and presets

    func modSavedSettings(_ modID: String, gameID: String) async -> [String: String] {
        await store(for: gameID).modSavedSettings(modID: modID)
    }

    /// One of a mod's INI files as text, or nil when it can't be read.
    func modINIText(_ modID: String, file: String, gameID: String) async -> String? {
        try? await store(for: gameID).modINIText(modID: modID, file: file)
    }

    /// The running game's mod session folder, while it runs with mods.
    func liveModSessionDirectory(gameID: String) async -> URL? {
        guard isRunningLaunchState(gameID) else { return nil }
        let session = await launchServices.session(gameID)
        guard session?.state == .running else { return nil }
        return session?.injection?.sessionDirectory
    }

    /// A mod's settings: the running game's values while it runs with mods,
    /// else the saved ones.
    func modSettings(_ modID: String, gameID: String) async -> ModSettings? {
        let session = await liveModSessionDirectory(gameID: gameID)
        return try? await store(for: gameID).modSettings(modID: modID, sessionDirectory: session)
    }

    /// Copies settings saved under an earlier copy of a mod to it. Returns
    /// a problem to show, or nil when it worked.
    func adoptModSettings(_ modID: String, from oldID: String, gameID: String) async -> String? {
        do {
            _ = try await store(for: gameID).adoptModSettings(modID: modID, from: oldID)
            return nil
        } catch is ModSettingsSessionActive {
            return String(localized: "Close the game first: it saves its own settings when it closes.")
        } catch {
            return launcherError(error).userMessage
        }
    }

    enum ModSettingOutcome: Equatable {
        /// Written into the running game: the player presses F10.
        case live
        /// Saved for the next launch.
        case saved
        case failed(String)
    }

    /// Changes one of a mod's settings: in the running game when it runs
    /// with mods (it takes effect after F10), else in the saved settings.
    func setModSetting(_ settingID: String, to value: String, modID: String, gameID: String) async -> ModSettingOutcome {
        let session = await liveModSessionDirectory(gameID: gameID)
        do {
            switch try await store(for: gameID).setModSetting(modID: modID, settingID: settingID, to: value,
                sessionDirectory: session) {
            case .live: return .live
            case .saved: return .saved
            }
        } catch is ModSettingsSessionActive {
            return .failed(String(localized: "The game is starting or closing with mods. Try again in a moment."))
        } catch {
            return .failed(launcherError(error).userMessage)
        }
    }

    /// Writes the saved settings into the mods' INIs as their starting
    /// values (the given mods, or every mod that is on).
    func makeSavedModSettingsDefaults(_ ids: [String]?, gameID: String) {
        runModSupportWithNotice(.organizing, gameID: gameID, changesMods: true) { store in
            let change = try await store.savedSettingsDefaultsChange(modIDs: ids)
            guard !change.edits.isEmpty else {
                return String(localized: "The mods already start with their saved settings, or have none yet. Settings are saved when the game closes.",
                    comment: "Notice after Use Saved Mod Settings as Defaults")
            }
            try await store.applyLibraryEdits(change.edits, kind: .edit,
                subject: String(localized: "Saved settings as defaults", comment: "History entry subject"), strict: false)
            return String(localized: "Starting values changed: \(change.values). Restore Original Defaults or History can undo it.",
                comment: "Notice after Use Saved Mod Settings as Defaults; the argument is a count")
        }
    }

    func restoreOriginalModDefaults(_ ids: [String]?, gameID: String) {
        runModSupportWithNotice(.organizing, gameID: gameID, changesMods: true) { store in
            let change = try await store.originalDefaultsChange(modIDs: ids)
            guard !change.edits.isEmpty else {
                return String(localized: "The mods already start with the values they came with.",
                    comment: "Notice after Restore Original Defaults")
            }
            try await store.applyLibraryEdits(change.edits, kind: .edit,
                subject: String(localized: "Original defaults", comment: "History entry subject"), strict: false)
            return String(localized: "Starting values restored: \(change.values).",
                comment: "Notice after Restore Original Defaults; the argument is a count")
        }
    }

    func modPresets(gameID: String) async -> [ModPreset] {
        await store(for: gameID).modPresets()
    }

    func saveModPreset(named name: String, gameID: String) {
        runModSupportWithNotice(.saving, gameID: gameID) { store in
            let preset = try await store.savePreset(named: name)
            return String(localized: "Saved preset “\(preset.name)” with \(preset.enabledMods.count) mods on.",
                comment: "Notice after saving a preset; the arguments are a name and a count")
        }
    }

    /// Turns on the preset's mods, turns the rest off, and brings back its
    /// saved settings.
    func applyModPreset(_ preset: ModPreset, gameID: String) {
        runModSupportWithNotice(.organizing, gameID: gameID, changesMods: true) { store in
            let applied = try await store.applyPreset(id: preset.id)
            let switched = applied.result.change?.switchedMods ?? 0
            guard applied.missing > 0 else {
                return String(localized: "Switched to “\(preset.name)”: \(switched) mods turned on or off. History can undo it, and Restore Saved Mod Settings brings back the earlier settings.",
                    comment: "Notice after applying a preset; the arguments are a name and a count")
            }
            return String(localized: "Switched to “\(preset.name)”. Mods turned on or off: \(switched). Mods in the preset that are no longer in the library: \(applied.missing).",
                comment: "Notice after applying a preset; the arguments are a name and two counts")
        }
    }

    func deleteModPreset(_ preset: ModPreset, gameID: String) {
        runModSupportWithNotice(.saving, gameID: gameID) { store in
            try await store.deletePreset(id: preset.id)
            return String(localized: "Deleted preset “\(preset.name)”.", comment: "Notice; the argument is a preset name")
        }
    }

    func undoModLibraryChange(_ id: String, title: String, gameID: String) {
        runModSupportWithNotice(.organizing, gameID: gameID, changesMods: true) { store in
            let result = try await store.undoLibraryChange(id: id)
            guard !result.keptSteps.isEmpty else {
                return String(localized: "Undone: \(title).", comment: "Notice after undoing a mod library change; the argument is the History entry")
            }
            return String(localized: "Undone, except \(result.keptSteps.count) changes made again since: \(result.keptSteps.prefix(3).joined(separator: ", ")).",
                comment: "Notice after undoing a mod library change; the arguments are a count and a list")
        }
    }

    func modLibraryHistory(gameID: String) async -> [ModLibraryChange] {
        (try? await store(for: gameID).libraryHistory()) ?? []
    }

    func modSortSuggestions(_ ids: [String]?, gameID: String) async -> [ModSortSuggestion] {
        (try? await store(for: gameID).suggestSorting(modIDs: ids)) ?? []
    }

    // MARK: - Agent

    /// Briefs the agent, runs it with the chosen provider and reads its plan.
    /// Nothing changes until the plan is applied.
    func runModAgent(_ request: ModAgentRequest, provider: ModAgentProvider, model: String,
        gameID: String) async throws -> ModAgentPlan {
        let store = store(for: gameID)
        // Clashes help sorting too: two mods that replace the same parts are
        // for the same outfit.
        let check = try? await store.checkMods()
        let briefing = try await store.agentBriefing(request, check: check)
        let answer: String
        switch provider {
        case .claudeCode:
            answer = try await ClaudeCodeAgent.run(briefing)
        case .api:
            guard let key = ClaudeAPIKeychain.load() else {
                throw ModAgentError(String(localized: "Add your Claude API key first."))
            }
            answer = try await ClaudeAPIAgent.run(briefing, key: key, model: model)
        }
        do {
            return try ModAgentPlan.parse(answer, allowedModIDs: Set(request.modIDs))
        } catch {
            throw ModAgentError.unreadablePlan
        }
    }
}

/// Where the agent runs.
enum ModAgentProvider: String, CaseIterable, Identifiable, Sendable {
    /// The Claude Code already installed on this Mac, with its own sign-in.
    case claudeCode
    /// The Claude API, with the user's own key from the Keychain.
    case api

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claudeCode: String(localized: "Claude Code")
        case .api: String(localized: "Claude API")
        }
    }
}

/// API models offered for the agent. Opus is the most capable; Haiku the cheapest.
enum ModAgentModel: String, CaseIterable, Identifiable, Sendable {
    case opus = "claude-opus-5-5"
    case sonnet = "claude-sonnet-5-5"
    case haiku = "claude-haiku-5-5"

    var id: String { rawValue }

    /// The product name, from the model ID ("claude-opus-5-5" → "Claude Opus 5.5").
    var title: String {
        let parts = rawValue.split(separator: "-").map(String.init)
        let words = parts.prefix { $0.first?.isLetter == true }.map(\.capitalized)
        return (words + [parts.dropFirst(words.count).joined(separator: ".")]).joined(separator: " ")
    }
}
