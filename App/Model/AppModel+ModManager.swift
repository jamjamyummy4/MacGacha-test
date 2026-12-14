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
        applyModLibraryEdits(edits, kind: .edit, subject: folder ?? "", gameID: gameID)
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
                notices.append(String(localized: "Imported \(imported) of \(urls.count) mods.",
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

    func undoModLibraryChange(_ id: String, gameID: String) {
        runModSupportWithNotice(.organizing, gameID: gameID, changesMods: true) { store in
            let result = try await store.undoLibraryChange(id: id)
            guard !result.keptSteps.isEmpty else { return nil }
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
        var check: ModCheckReport?
        if request.fix { check = try? await store.checkMods() }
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
