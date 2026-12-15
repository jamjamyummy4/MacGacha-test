// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// One change to the mod library, asked for by the user, the sorter or the
/// agent. Mods are named by their stable IDs, so a change never depends on
/// where a folder happens to be.
public enum ModLibraryEdit: Sendable, Equatable, Codable {
    /// A new, empty mod folder (a character's, say).
    case createFolder(String)
    /// Moves a mod into a mod folder (created if needed), or to the top of
    /// the library (unsorted) with nil.
    case move(modID: String, toFolder: String?)
    /// A new display name; the mod's own folder is renamed to match.
    case rename(modID: String, name: String)
    /// Replaces the text of one INI file inside a mod. Its earlier bytes are
    /// kept, so the change can be undone.
    case editINI(modID: String, file: String, contents: String)
    /// Turns a mod on or off.
    case setEnabled(modID: String, enabled: Bool)
    /// Adds rules the agent suggested (and the user kept) to
    /// `_Sorting Rules.md`, tagged as the agent's.
    case addSortingRules([String])
    /// Adds to what MacGacha keeps about a mod: a description replaces the
    /// old one, tags and key notes are added. The mod's files don't change.
    case addInfo(modID: String, info: ModInfo)
}

/// A recorded change to the library, which can be undone as a whole.
public struct ModLibraryChange: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case edit, sort, agent, renameFolder, deleteFolder
        /// The user changed `_Sorting Rules.md` in Mod Manager.
        case rules
        /// A preset's mods were turned on and the others off.
        case preset
        /// Clashing mods were turned off from a clash badge or the inspector.
        case clash
    }

    public enum Step: Codable, Sendable, Equatable {
        case createdFolder(String)
        case deletedFolder(String)
        case renamedFolder(from: String, to: String)
        case movedMod(id: String, from: String, to: String, fromName: String, toName: String)
        /// `backup` is the earlier file in this change's backup folder;
        /// `sha256` the new file's digest, so undo never overwrites a later edit.
        case editedFile(path: String, backup: String, sha256: String)
        case setEnabled(id: String, from: Bool)
        /// The mod's info before and after (nil: none).
        case changedInfo(id: String, from: ModInfo?, to: ModInfo?)
    }

    public let id: String
    public let date: Date
    public let kind: Kind
    /// What the change was about: a mod or folder name, or empty.
    public let subject: String
    public internal(set) var steps: [Step]
    public internal(set) var undone: Bool

    /// Mods moved or renamed by this change.
    public var movedMods: Int {
        steps.reduce(0) { count, step in
            if case .movedMod = step { return count + 1 }
            return count
        }
    }

    /// Mods whose description, tags or key notes this change wrote.
    public var describedMods: Int {
        steps.reduce(0) { count, step in
            if case .changedInfo = step { return count + 1 }
            return count
        }
    }

    /// Mods this change turned on or off.
    public var switchedMods: Int {
        steps.reduce(0) { count, step in
            if case .setEnabled = step { return count + 1 }
            return count
        }
    }

    /// INI files this change edited.
    public var editedFiles: Int {
        steps.reduce(0) { count, step in
            if case .editedFile(let path, _, _) = step, path != ModLibraryNotes.rulesName { return count + 1 }
            return count
        }
    }
}

/// What applying a list of edits did.
public struct ModLibraryEditResult: Sendable, Equatable {
    /// The recorded change, or nil when nothing changed.
    public let change: ModLibraryChange?
    /// Edits that were not valid and were left out, each with the reason.
    public let skipped: [String]
}

/// What undoing a change did.
public struct ModLibraryUndoResult: Sendable, Equatable {
    public let undoneSteps: Int
    /// Steps left as they are because the library changed since, described.
    public let keptSteps: [String]
}

extension ModSupportLayout {
    var managerPath: String { "\(gamePath)/ModManager" }
    var historyPath: SafeRelativePath { try! SafeRelativePath("\(managerPath)/history.json") }
    func backupPath(_ changeID: String) -> SafeRelativePath {
        try! SafeRelativePath("\(managerPath)/Backups/\(changeID)")
    }
}

extension ModSupportStore {
    static let maximumHistory = 30
    static let maximumHistoryBytes = 4 << 20
    static let maximumEditedINIBytes = 4 << 20

    // MARK: - Public operations

    /// Applies edits in order. With `strict`, the first invalid edit throws
    /// and the ones before it stay applied (each is saved as it is made);
    /// otherwise invalid edits are skipped and reported. The applied steps
    /// are recorded as one change.
    @discardableResult
    public func applyLibraryEdits(_ edits: [ModLibraryEdit], kind: ModLibraryChange.Kind = .edit,
        subject: String = "", strict: Bool = true) async throws -> ModLibraryEditResult {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                try Self.applyEdits(edits, kind: kind, subject: subject, strict: strict, layout: layout,
                    fileOps: fileOps)
            }
        }
    }

    /// Renames a mod folder and keeps its mods in it.
    public func renameModFolder(_ name: String, to newName: String) async throws {
        let layout = layout, fileOps = fileOps
        try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                var state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                guard let old = state.folders?.first(where: { foldedName($0) == foldedName(name) }) else {
                    throw LauncherError.io("Mod folder is missing")
                }
                let new = try Self.validFolderName(newName)
                guard new != old else { return }
                if foldedName(new) != foldedName(old) {
                    try Self.requireFreeTopLevelName(new, state: state, library: library)
                }
                try Self.renameOnDisk(library, from: SafeRelativePath(old), to: SafeRelativePath(new))
                Self.replaceGroup(old, with: new, in: &state)
                try Self.saveState(state, layout: layout, fs: fs)
                var change = ModLibraryChange(id: UUID().uuidString, date: Date(), kind: .renameFolder,
                    subject: new, steps: [.renamedFolder(from: old, to: new)], undone: false)
                try Self.record(&change, layout: layout, fs: fs)
            }
        }
    }

    /// Moves the folder's mods to the top of the library (unsorted), then
    /// removes the folder if nothing else is in it.
    public func deleteModFolder(_ name: String) async throws {
        let layout = layout, fileOps = fileOps
        try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                guard let folder = state.folders?.first(where: { foldedName($0) == foldedName(name) }) else {
                    throw LauncherError.io("Mod folder is missing")
                }
                let ids = state.mods.filter { $0.group.map(foldedName) == foldedName(folder) }.map(\.id)
                var steps = try Self.applySteps(ids.map { .move(modID: $0, toFolder: nil) }, strict: true,
                    layout: layout, fileOps: fileOps, changeID: nil).steps
                var after = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: after, layout: layout, fileOps: fileOps)
                let path = try SafeRelativePath(folder)
                let marker = try SafeRelativePath(folder + "/" + ModSupportConstants.modFolderMarker)
                let others = try library.contentsOfDirectory(at: path).filter {
                    let leaf = $0.components.last!
                    return leaf != ModSupportConstants.modFolderMarker && leaf != ".DS_Store"
                }
                // Anything left (a file, an ignored folder) keeps the folder.
                if others.isEmpty {
                    try? library.removeFile(at: marker)
                    let finder = try SafeRelativePath(folder + "/.DS_Store")
                    if try library.itemType(at: finder) == .regularFile { try? library.removeFile(at: finder) }
                    try library.removeEmptyDirectory(at: path)
                    after.folders = after.folders?.filter { foldedName($0) != foldedName(folder) }
                    if after.folders?.isEmpty == true { after.folders = nil }
                    try Self.saveState(after, layout: layout, fs: fs)
                    steps.append(.deletedFolder(folder))
                }
                guard !steps.isEmpty else { return }
                var change = ModLibraryChange(id: UUID().uuidString, date: Date(), kind: .deleteFolder,
                    subject: folder, steps: steps, undone: false)
                try Self.record(&change, layout: layout, fs: fs)
            }
        }
    }

    /// Turns several mods on or off at once.
    public func setModsEnabled(ids: [String], enabled: Bool) async throws {
        let layout = layout, fileOps = fileOps
        try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                var state = try Self.loadState(layout: layout, fs: fs)
                var changed = false
                for id in ids {
                    guard let index = state.mods.firstIndex(where: { $0.id == id }) else {
                        throw LauncherError.io("Mod is not imported")
                    }
                    // A DISABLED… folder stays off; see setModEnabled.
                    guard state.mods[index].enabled != enabled,
                        !(enabled && isDisabledByName(state.mods[index].folderPath)) else { continue }
                    state.mods[index].enabled = enabled
                    changed = true
                }
                if changed { try Self.saveState(state, layout: layout, fs: fs) }
            }
        }
    }

    /// Recent changes, newest first.
    public func libraryHistory() async throws -> [ModLibraryChange] {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                return Array(try Self.loadHistory(layout: layout, fs: fs).reversed())
            }
        }
    }

    /// Undoes a recorded change, newest step first. A step whose result was
    /// changed again since (the mod moved on, the file edited again) is kept.
    @discardableResult
    public func undoLibraryChange(id: String) async throws -> ModLibraryUndoResult {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                try Self.undo(id: id, layout: layout, fileOps: fileOps)
            }
        }
    }

    // MARK: - Applying edits

    static func applyEdits(_ edits: [ModLibraryEdit], kind: ModLibraryChange.Kind, subject: String, strict: Bool,
        layout: ModSupportLayout, fileOps: any FileOps) throws -> ModLibraryEditResult {
        let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
        let changeID = UUID().uuidString
        let applied = try applySteps(edits, strict: strict, layout: layout, fileOps: fileOps, changeID: changeID)
        guard !applied.steps.isEmpty else { return ModLibraryEditResult(change: nil, skipped: applied.skipped) }
        var change = ModLibraryChange(id: changeID, date: Date(), kind: kind, subject: subject,
            steps: applied.steps, undone: false)
        try record(&change, layout: layout, fs: fs)
        return ModLibraryEditResult(change: change, skipped: applied.skipped)
    }

    /// Applies each edit and saves the state after it, so the library and
    /// the state never disagree for longer than one rename.
    static func applySteps(_ edits: [ModLibraryEdit], strict: Bool, layout: ModSupportLayout,
        fileOps: any FileOps, changeID: String?) throws -> (steps: [ModLibraryChange.Step], skipped: [String]) {
        let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
        var state = try loadState(layout: layout, fs: fs)
        try layout.ensureDirectories(fs, includeMods: state.modsDirectory == nil)
        let library = try libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
        var steps: [ModLibraryChange.Step] = []
        var skipped: [String] = []
        for edit in edits {
            guard !Task.isCancelled else { throw LauncherError.cancelled }
            do {
                let made = try apply(edit, state: &state, library: library, fs: fs, layout: layout,
                    changeID: changeID, backups: steps.count)
                guard !made.isEmpty else { continue }
                try saveState(state, layout: layout, fs: fs)
                steps += made
            } catch LauncherError.cancelled {
                throw LauncherError.cancelled
            } catch {
                if strict { throw error }
                skipped.append("\(describe(edit, state: state)): \(launcherErrorText(error))")
                // The disk may have changed before the failure; read it again.
                state = try loadState(layout: layout, fs: fs)
            }
        }
        return (steps, skipped)
    }

    private static func apply(_ edit: ModLibraryEdit, state: inout ModSupportState, library: ContainedFileSystem,
        fs: ContainedFileSystem, layout: ModSupportLayout, changeID: String?,
        backups: Int) throws -> [ModLibraryChange.Step] {
        switch edit {
        case .createFolder(let raw):
            let name = try validFolderName(raw)
            if state.hasGroup(name) { return [] }
            // A mod at the top whose own folder has this name ("Xiangling")
            // moves into the new folder ("Xiangling/Xiangling") instead of
            // blocking it.
            if let index = state.mods.firstIndex(where: {
                $0.group == nil && foldedName($0.folderPath) == foldedName(name)
            }) {
                return try createGroup(name, around: index, state: &state, library: library)
            }
            try requireFreeTopLevelName(name, state: state, library: library)
            try createGroup(name, library: library)
            state.folders = (state.folders ?? []) + [name]
            try? writeLibraryNotes(library)
            return [.createdFolder(name)]

        case .move(let id, let rawFolder):
            let index = try modIndex(id, in: state)
            var steps: [ModLibraryChange.Step] = []
            var folder: String?
            if let rawFolder {
                let name = try validFolderName(rawFolder)
                if let existing = state.folders?.first(where: { foldedName($0) == foldedName(name) }) {
                    folder = existing
                } else {
                    steps += try apply(.createFolder(name), state: &state, library: library, fs: fs,
                        layout: layout, changeID: changeID, backups: backups)
                    folder = name
                }
            }
            let mod = state.mods[index]
            guard mod.group.map(foldedName) != folder.map(foldedName) else { return steps }
            let destination = try freeModPath(sortedLeaf(mod), in: folder, state: state, library: library,
                except: mod.id)
            try renameOnDisk(library, from: SafeRelativePath(mod.folderPath), to: SafeRelativePath(destination))
            state.mods[index].folder = destination
            return steps + [.movedMod(id: id, from: mod.folderPath, to: destination, fromName: mod.name,
                toName: mod.name)]

        case .rename(let id, let raw):
            let index = try modIndex(id, in: state)
            guard let name = validateDisplayName(raw) else { throw LauncherError.io("Mod name is invalid") }
            guard !isDisabledByName(name) else {
                throw LauncherError.io("A mod name can't start with DISABLED; turn the mod off instead")
            }
            let mod = state.mods[index]
            guard name != mod.name else { return [] }
            guard !state.mods.contains(where: { $0.id != id && foldedName($0.name) == foldedName(name) }) else {
                throw LauncherError.io("Another mod already has this name")
            }
            var destination = mod.folderPath
            // A DISABLED… folder keeps its name, so the mod stays off.
            if !isDisabledByName(mod.folderPath) {
                let target = mod.group.map { "\($0)/\(name)" } ?? name
                if target != mod.folderPath {
                    if foldedName(target) == foldedName(mod.folderPath) {
                        destination = target
                    } else {
                        destination = try freeModPath(name, in: mod.group, state: state, library: library, except: id)
                    }
                    try renameOnDisk(library, from: SafeRelativePath(mod.folderPath),
                        to: SafeRelativePath(destination))
                }
            }
            state.mods[index].name = name
            state.mods[index].folder = destination
            rememberOriginalName(mod.name, of: id, layout: layout, fs: fs)
            return [.movedMod(id: id, from: mod.folderPath, to: destination, fromName: mod.name, toName: name)]

        case .editINI(let id, let file, let contents):
            guard let changeID else { throw LauncherError.io("INI edits need a recorded change") }
            let mod = state.mods[try modIndex(id, in: state)]
            let relative = try SafeRelativePath(file)
            guard relative.components.last!.lowercased().hasSuffix(".ini") else {
                throw LauncherError.io("Only INI files can be edited")
            }
            let path = try SafeRelativePath(mod.folderPath + "/" + relative.description)
            guard try library.itemType(at: path) == .regularFile else { throw LauncherError.io("INI file is missing") }
            let data = Data(contents.utf8)
            guard data.count <= maximumEditedINIBytes, !data.contains(0) else {
                throw LauncherError.io("INI text is too large")
            }
            let old = try library.readFile(at: path, maxBytes: maximumEditedINIBytes)
            guard old != data else { return [] }
            let backupName = "\(backups + 1).ini"
            let backup = try SafeRelativePath(layout.backupPath(changeID).description + "/" + backupName)
            try fs.createDirectory(at: layout.backupPath(changeID))
            try fs.writeAtomically(old, to: backup)
            try library.writeAtomically(data, to: path)
            let digest = try ModSupportFileSystem.digest(library, at: path)
            return [.editedFile(path: path.description, backup: backupName, sha256: digest.hex)]

        case .addSortingRules(let rules):
            guard let changeID else { throw LauncherError.io("Rules need a recorded change") }
            return try addAgentRules(rules, library: library, fs: fs, layout: layout, changeID: changeID,
                backupName: "\(backups + 1).md")

        case .addInfo(let id, let info):
            let mod = state.mods[try modIndex(id, in: state)]
            // Notes only for keys and settings the mod has.
            let modControls = controls(for: mod, library: library)
            let keys = Set(modControls.keys.map(\.id))
                .union(modControls.persistent.map { ModControls.id(file: $0.file, variable: $0.name) })
            var merged = loadModInfo(layout: layout, fs: fs)[id] ?? ModInfo()
            if !info.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { merged.summary = info.summary }
            // MacGacha tags toggle and static mods itself.
            merged.tags += info.tags.filter { !["toggles", "toggle", "static"].contains($0.lowercased()) }
            merged.keyNotes.merge(info.keyNotes.filter { keys.contains($0.key) }) { _, new in new }
            return try setInfo(merged, of: id, layout: layout, fs: fs).map { [$0] } ?? []

        case .setEnabled(let id, let enabled):
            let index = try modIndex(id, in: state)
            guard state.mods[index].enabled != enabled else { return [] }
            if enabled, isDisabledByName(state.mods[index].folderPath) {
                throw LauncherError.io("Rename the mod's DISABLED folder to enable it")
            }
            state.mods[index].enabled = enabled
            return [.setEnabled(id: id, from: !enabled)]
        }
    }

    // MARK: - Undo

    static func undo(id: String, layout: ModSupportLayout, fileOps: any FileOps) throws -> ModLibraryUndoResult {
        let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
        var history = try loadHistory(layout: layout, fs: fs)
        guard let entry = history.firstIndex(where: { $0.id == id }) else {
            throw LauncherError.io("That change is no longer in the history")
        }
        guard !history[entry].undone else { return ModLibraryUndoResult(undoneSteps: 0, keptSteps: []) }
        var state = try loadState(layout: layout, fs: fs)
        let library = try libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
        var undone = 0
        var kept: [String] = []
        for step in history[entry].steps.reversed() {
            guard !Task.isCancelled else { throw LauncherError.cancelled }
            do {
                if try undoStep(step, changeID: id, state: &state, library: library, fs: fs, layout: layout) {
                    try saveState(state, layout: layout, fs: fs)
                    undone += 1
                } else {
                    kept.append(describe(step))
                }
            } catch LauncherError.cancelled {
                throw LauncherError.cancelled
            } catch {
                kept.append("\(describe(step)): \(launcherErrorText(error))")
                state = try loadState(layout: layout, fs: fs)
            }
        }
        history[entry].undone = true
        try saveHistory(history, layout: layout, fs: fs)
        try? fs.removeItem(at: layout.backupPath(id))
        return ModLibraryUndoResult(undoneSteps: undone, keptSteps: kept)
    }

    /// False when the library changed since and the step is kept.
    private static func undoStep(_ step: ModLibraryChange.Step, changeID: String, state: inout ModSupportState,
        library: ContainedFileSystem, fs: ContainedFileSystem, layout: ModSupportLayout) throws -> Bool {
        switch step {
        case .createdFolder(let name):
            // Already gone: undoing the move that created it around a mod
            // removes it too.
            guard state.hasGroup(name) else { return true }
            guard !state.mods.contains(where: { $0.group.map(foldedName) == foldedName(name) }) else { return false }
            let path = try SafeRelativePath(name)
            let others = try library.contentsOfDirectory(at: path).filter {
                ![ModSupportConstants.modFolderMarker, ".DS_Store"].contains($0.components.last!)
            }
            guard others.isEmpty else { return false }
            for leaf in [ModSupportConstants.modFolderMarker, ".DS_Store"] {
                let file = try SafeRelativePath(name + "/" + leaf)
                if try library.itemType(at: file) == .regularFile { try library.removeFile(at: file) }
            }
            try library.removeEmptyDirectory(at: path)
            state.folders = state.folders?.filter { foldedName($0) != foldedName(name) }
            if state.folders?.isEmpty == true { state.folders = nil }
            return true

        case .deletedFolder(let name):
            guard !state.hasGroup(name) else { return true }
            guard (try? requireFreeTopLevelName(name, state: state, library: library)) != nil else { return false }
            try createGroup(name, library: library)
            state.folders = (state.folders ?? []) + [name]
            return true

        case .renamedFolder(let from, let to):
            guard state.hasGroup(to), !state.hasGroup(from) || foldedName(from) == foldedName(to) else { return false }
            if foldedName(from) != foldedName(to) {
                guard (try? requireFreeTopLevelName(from, state: state, library: library)) != nil else { return false }
            }
            try renameOnDisk(library, from: SafeRelativePath(to), to: SafeRelativePath(from))
            replaceGroup(to, with: from, in: &state)
            return true

        case .movedMod(let id, let from, let to, let fromName, let toName):
            guard let index = state.mods.firstIndex(where: { $0.id == id }),
                state.mods[index].folderPath == to, state.mods[index].name == toName else { return false }
            if let group = modGroup(from), !state.hasGroup(group) { return false }
            if let group = modGroup(to), modGroup(from) == nil, foldedName(group) == foldedName(from) {
                return try unwrapGroup(group, mod: index, to: from, state: &state, library: library)
            }
            if from != to {
                if foldedName(from) != foldedName(to) {
                    guard try library.itemType(at: SafeRelativePath(from)) == nil else { return false }
                }
                try renameOnDisk(library, from: SafeRelativePath(to), to: SafeRelativePath(from))
            }
            if fromName != toName {
                guard !state.mods.contains(where: { $0.id != id && foldedName($0.name) == foldedName(fromName) })
                else { return false }
                state.mods[index].name = fromName
            }
            state.mods[index].folder = from == id ? nil : from
            return true

        case .editedFile(let pathText, let backupName, let sha256):
            let path = try SafeRelativePath(pathText)
            guard try library.itemType(at: path) == .regularFile,
                try ModSupportFileSystem.digest(library, at: path).hex == sha256 else { return false }
            let backup = try SafeRelativePath(layout.backupPath(changeID).description + "/" + backupName)
            let data = try fs.readFile(at: backup, maxBytes: maximumEditedINIBytes)
            try library.writeAtomically(data, to: path)
            return true

        case .setEnabled(let id, let from):
            guard let index = state.mods.firstIndex(where: { $0.id == id }) else { return false }
            if from, isDisabledByName(state.mods[index].folderPath) { return false }
            state.mods[index].enabled = from
            return true

        case .changedInfo(let id, let from, let to):
            return try undoInfo(id: id, from: from, to: to, layout: layout, fs: fs)
        }
    }

    // MARK: - History

    static func loadHistory(layout: ModSupportLayout, fs: ContainedFileSystem) throws -> [ModLibraryChange] {
        guard try fs.itemType(at: layout.historyPath) == .regularFile else { return [] }
        let data = try fs.readFile(at: layout.historyPath, maxBytes: maximumHistoryBytes)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // A damaged history only loses Undo; it never blocks the library.
        return (try? decoder.decode([ModLibraryChange].self, from: data)) ?? []
    }

    static func saveHistory(_ history: [ModLibraryChange], layout: ModSupportLayout, fs: ContainedFileSystem) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var kept = history
        var data = try encoder.encode(kept)
        while data.count > maximumHistoryBytes, kept.count > 1 {
            kept.removeFirst()
            data = try encoder.encode(kept)
        }
        try fs.createDirectory(at: SafeRelativePath(layout.managerPath))
        try fs.writeAtomically(data, to: layout.historyPath)
    }

    /// Appends the change and drops the oldest beyond the limit, with their backups.
    static func record(_ change: inout ModLibraryChange, layout: ModSupportLayout, fs: ContainedFileSystem) throws {
        var history = try loadHistory(layout: layout, fs: fs)
        history.append(change)
        let dropped = history.count > maximumHistory ? Array(history.prefix(history.count - maximumHistory)) : []
        history.removeFirst(dropped.count)
        try saveHistory(history, layout: layout, fs: fs)
        for old in dropped { try? fs.removeItem(at: layout.backupPath(old.id)) }
    }

    // MARK: - Helpers

    static func modIndex(_ id: String, in state: ModSupportState) throws -> Int {
        guard let index = state.mods.firstIndex(where: { $0.id == id }) else {
            throw LauncherError.io("Mod is not imported")
        }
        return index
    }

    static func validFolderName(_ raw: String) throws -> String {
        guard let name = validateDisplayName(raw), !name.hasPrefix(".") else {
            throw LauncherError.io("Folder name is invalid")
        }
        return name
    }

    /// No mod, folder or other item at the top of the library has the name.
    static func requireFreeTopLevelName(_ name: String, state: ModSupportState,
        library: ContainedFileSystem) throws {
        let folded = foldedName(name)
        guard !state.hasGroup(name),
            !state.mods.contains(where: { $0.group == nil && foldedName($0.folderPath) == folded }),
            !(state.ignoredFolders ?? []).contains(where: { foldedName($0) == folded }),
            try library.itemType(at: SafeRelativePath(name)) == nil else {
            throw LauncherError.io("Something in the mods folder already has this name")
        }
    }

    static func createGroup(_ name: String, library: ContainedFileSystem) throws {
        let path = try SafeRelativePath(name)
        try library.createDirectory(at: path)
        try library.writeAtomically(Data(), to: SafeRelativePath(name + "/" + ModSupportConstants.modFolderMarker))
    }

    /// The folder name a mod gets when it is sorted. An imported mod's folder
    /// is named by its ID; a sorted one is named like the mod, so the library
    /// reads well in Finder too.
    static func sortedLeaf(_ mod: ModSupportState.Mod) -> String {
        if mod.folder == nil, validateDisplayName(mod.name) == mod.name, !isDisabledByName(mod.name) {
            return mod.name
        }
        return mod.folderName
    }

    private static func temporaryTopLevelPath() throws -> SafeRelativePath {
        try SafeRelativePath(".macgacha-rename-\(UUID().uuidString)")
    }

    /// Creates the mod folder `name` where the top-level mod at `index` has
    /// its own folder of the same name, and moves that mod inside it.
    private static func createGroup(_ name: String, around index: Int, state: inout ModSupportState,
        library: ContainedFileSystem) throws -> [ModLibraryChange.Step] {
        let mod = state.mods[index]
        let source = try SafeRelativePath(mod.folderPath)
        let temporary = try temporaryTopLevelPath()
        var probe = state
        probe.mods.remove(at: index)
        try library.moveItem(at: source, to: temporary)
        var created = false
        do {
            try requireFreeTopLevelName(name, state: probe, library: library)
            try createGroup(name, library: library)
            created = true
            let destination = name + "/" + sortedLeaf(mod)
            guard ModSupportState.isValidModPath(destination) else { throw LauncherError.io("Folder name is invalid") }
            try library.moveItem(at: temporary, to: SafeRelativePath(destination))
            state.folders = (state.folders ?? []) + [name]
            state.mods[index].folder = destination
            try? writeLibraryNotes(library)
            return [.createdFolder(name), .movedMod(id: mod.id, from: mod.folderPath, to: destination,
                fromName: mod.name, toName: mod.name)]
        } catch {
            if created { try? removeEmptyGroup(name, library: library) }
            try? library.moveItem(at: temporary, to: source)
            throw error
        }
    }

    /// Removes a mod folder that holds nothing but its marker (and Finder's file).
    private static func removeEmptyGroup(_ name: String, library: ContainedFileSystem) throws {
        for leaf in [ModSupportConstants.modFolderMarker, ".DS_Store"] {
            let file = try SafeRelativePath(name + "/" + leaf)
            if try library.itemType(at: file) == .regularFile { try library.removeFile(at: file) }
        }
        try library.removeEmptyDirectory(at: SafeRelativePath(name))
    }

    /// Undoes `createGroup(_:around:)`: when the mod is the only thing left in
    /// its folder, the folder goes and the mod's own folder takes its place.
    /// False when anything else is in the folder now.
    private static func unwrapGroup(_ group: String, mod index: Int, to from: String, state: inout ModSupportState,
        library: ContainedFileSystem) throws -> Bool {
        let mod = state.mods[index]
        guard state.hasGroup(group),
            !state.mods.contains(where: { $0.id != mod.id && $0.group.map(foldedName) == foldedName(group) }),
            !(state.ignoredFolders ?? []).contains(where: { modGroup($0).map(foldedName) == foldedName(group) })
        else { return false }
        let own = try SafeRelativePath(mod.folderPath)
        let others = try library.contentsOfDirectory(at: SafeRelativePath(group)).filter {
            $0 != own && ![ModSupportConstants.modFolderMarker, ".DS_Store"].contains($0.components.last!)
        }
        guard others.isEmpty else { return false }
        let temporary = try temporaryTopLevelPath()
        try library.moveItem(at: own, to: temporary)
        do {
            try removeEmptyGroup(group, library: library)
        } catch {
            try? library.moveItem(at: temporary, to: own)
            throw error
        }
        try library.moveItem(at: temporary, to: SafeRelativePath(from))
        state.folders = state.folders?.filter { foldedName($0) != foldedName(group) }
        if state.folders?.isEmpty == true { state.folders = nil }
        state.mods[index].folder = from == mod.id ? nil : from
        return true
    }

    static func replaceGroup(_ old: String, with new: String, in state: inout ModSupportState) {
        state.folders = state.folders?.map { foldedName($0) == foldedName(old) ? new : $0 }
        for index in state.mods.indices where state.mods[index].group.map(foldedName) == foldedName(old) {
            state.mods[index].folder = new + "/" + state.mods[index].folderName
        }
        state.ignoredFolders = state.ignoredFolders?.map { path in
            modGroup(path).map(foldedName) == foldedName(old) ? new + "/" + modFolderName(path) : path
        }
    }

    /// `leaf` in `folder` (or at the top), or "leaf 2"… when that is taken.
    static func freeModPath(_ leaf: String, in folder: String?, state: ModSupportState,
        library: ContainedFileSystem, except id: String) throws -> String {
        func taken(_ path: String) throws -> Bool {
            let folded = foldedName(path)
            if state.mods.contains(where: { $0.id != id && foldedName($0.folderPath) == folded }) { return true }
            if (state.ignoredFolders ?? []).contains(where: { foldedName($0) == folded }) { return true }
            if folder == nil, state.hasGroup(path) { return true }
            if let own = state.mods.first(where: { $0.id == id }), foldedName(own.folderPath) == folded {
                return false
            }
            return try library.itemType(at: SafeRelativePath(path)) != nil
        }
        var candidate = leaf
        var suffix = 2
        while try taken(folder.map { "\($0)/\(candidate)" } ?? candidate) {
            guard suffix < 1_000, let next = validateDisplayName("\(leaf) \(suffix)") else {
                throw LauncherError.io("No free folder name")
            }
            candidate = next
            suffix += 1
        }
        return folder.map { "\($0)/\(candidate)" } ?? candidate
    }

    /// A rename that also works when only the letter case changes.
    static func renameOnDisk(_ library: ContainedFileSystem, from: SafeRelativePath, to: SafeRelativePath) throws {
        guard from != to else { return }
        if foldedName(from.description) == foldedName(to.description) {
            let parent = Array(from.components.dropLast())
            let temporary = try SafeRelativePath((parent + [".macgacha-rename-\(UUID().uuidString)"])
                .joined(separator: "/"))
            try library.moveItem(at: from, to: temporary)
            do {
                try library.moveItem(at: temporary, to: to)
            } catch {
                try? library.moveItem(at: temporary, to: from)
                throw error
            }
            return
        }
        try library.moveItem(at: from, to: to)
    }

    static func describe(_ edit: ModLibraryEdit, state: ModSupportState) -> String {
        func name(_ id: String) -> String { state.mods.first { $0.id == id }?.name ?? id }
        switch edit {
        case .createFolder(let folder): return "create folder \(folder)"
        case .move(let id, let folder): return "move \(name(id)) to \(folder ?? "Unsorted")"
        case .rename(let id, let new): return "rename \(name(id)) to \(new)"
        case .editINI(let id, let file, _): return "edit \(file) in \(name(id))"
        case .setEnabled(let id, let enabled): return "turn \(name(id)) \(enabled ? "on" : "off")"
        case .addSortingRules(let rules): return "add rules: " + rules.joined(separator: "; ")
        case .addInfo(let id, _): return "describe \(name(id))"
        }
    }

    private static func describe(_ step: ModLibraryChange.Step) -> String {
        switch step {
        case .createdFolder(let name): return name
        case .deletedFolder(let name): return name
        case .renamedFolder(_, let to): return to
        case .movedMod(_, _, let to, _, let toName): return "\(toName) (\(to))"
        case .editedFile(let path, _, _): return path
        case .setEnabled(let id, _): return id
        case .changedInfo(let id, _, _): return id
        }
    }

    private static func launcherErrorText(_ error: any Error) -> String {
        if case .io(let message)? = error as? LauncherError { return message }
        return String(describing: error)
    }
}
