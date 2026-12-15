// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// What the user or the agent wrote about a mod, kept in
/// `ModManager/mod-info.json` by mod ID (never inside the mod's folder).
public struct ModInfo: Codable, Sendable, Equatable {
    /// A short description, such as "Summer outfit for her default skin".
    public var summary: String
    /// Words that help sorting and finding mods, such as "Outfit" or "NSFW".
    public var tags: [String]
    /// The mod's name before it was first renamed in MacGacha.
    public var originalName: String?
    /// What each key does, by `ModKeyBinding.id`.
    public var keyNotes: [String: String]
    /// The `global persist` values the mod came with, by "file|$name"
    /// (lowercased), kept the first time MacGacha changes them.
    public var originalDefaults: [String: String]

    public static let maximumTags = 12
    public static let maximumTagLength = 40
    public static let maximumTextLength = 1_000

    public init(summary: String = "", tags: [String] = [], originalName: String? = nil,
        keyNotes: [String: String] = [:], originalDefaults: [String: String] = [:]) {
        self.summary = summary
        self.tags = tags
        self.originalName = originalName
        self.keyNotes = keyNotes
        self.originalDefaults = originalDefaults
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        originalName = try container.decodeIfPresent(String.self, forKey: .originalName)
        keyNotes = try container.decodeIfPresent([String: String].self, forKey: .keyNotes) ?? [:]
        originalDefaults = try container.decodeIfPresent([String: String].self, forKey: .originalDefaults) ?? [:]
    }

    public var isEmpty: Bool { self == ModInfo() }

    /// The info with its text trimmed to one line where it must be, tags
    /// without duplicates, and lengths kept in bounds.
    public func cleaned() -> ModInfo {
        func text(_ value: String) -> String {
            String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumTextLength))
        }
        var seen = Set<String>()
        let tags = tags.compactMap { raw -> String? in
            let tag = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            guard !tag.isEmpty, tag.count <= Self.maximumTagLength, seen.insert(foldedName(tag)).inserted else {
                return nil
            }
            return tag
        }
        return ModInfo(summary: text(summary), tags: Array(tags.prefix(Self.maximumTags)),
            originalName: originalName.map(text).flatMap { $0.isEmpty ? nil : $0 },
            keyNotes: keyNotes.mapValues(text).filter { !$0.value.isEmpty }, originalDefaults: originalDefaults)
    }
}

private struct StoredModInfo: Codable {
    var schemaVersion = 1
    var mods: [String: ModInfo] = [:]
}

extension ModSupportLayout {
    var modInfoPath: SafeRelativePath { try! SafeRelativePath("\(managerPath)/mod-info.json") }
}

extension ModSupportStore {
    static let maximumModInfoBytes = 4 << 20

    /// Every mod's info. A damaged file reads as empty: info never blocks the library.
    static func loadModInfo(layout: ModSupportLayout, fs: ContainedFileSystem) -> [String: ModInfo] {
        guard (try? fs.itemType(at: layout.modInfoPath)) == .regularFile,
            let data = try? fs.readFile(at: layout.modInfoPath, maxBytes: maximumModInfoBytes),
            let stored = try? JSONDecoder().decode(StoredModInfo.self, from: data) else { return [:] }
        return stored.mods
    }

    static func saveModInfo(_ info: [String: ModInfo], layout: ModSupportLayout, fs: ContainedFileSystem) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let data = try encoder.encode(StoredModInfo(mods: info.filter { !$0.value.isEmpty }))
        guard data.count <= maximumModInfoBytes else { throw LauncherError.io("Mod info is too large") }
        try fs.createDirectory(at: SafeRelativePath(layout.managerPath))
        try fs.writeAtomically(data, to: layout.modInfoPath)
    }

    /// Keeps the name a mod had before its first rename.
    static func rememberOriginalName(_ name: String, of id: String, layout: ModSupportLayout,
        fs: ContainedFileSystem) {
        var all = loadModInfo(layout: layout, fs: fs)
        guard all[id]?.originalName == nil else { return }
        all[id, default: ModInfo()].originalName = name
        try? saveModInfo(all, layout: layout, fs: fs)
    }

    /// Replaces a mod's info; the step to record, or nil when nothing changed.
    static func setInfo(_ info: ModInfo, of id: String, layout: ModSupportLayout,
        fs: ContainedFileSystem) throws -> ModLibraryChange.Step? {
        var all = loadModInfo(layout: layout, fs: fs)
        let before = all[id]
        var after = info.cleaned()
        // MacGacha's own records stay, whoever writes the rest.
        if after.originalName == nil { after.originalName = before?.originalName }
        // The first value seen is the original; a stale copy never replaces it.
        after.originalDefaults = (before?.originalDefaults ?? [:]).merging(after.originalDefaults) { first, _ in first }
        let new: ModInfo? = after.isEmpty ? nil : after
        guard new != before else { return nil }
        all[id] = new
        try saveModInfo(all, layout: layout, fs: fs)
        return .changedInfo(id: id, from: before, to: new)
    }

    /// Puts back a mod's earlier info, unless it changed again since.
    static func undoInfo(id: String, from: ModInfo?, to: ModInfo?, layout: ModSupportLayout,
        fs: ContainedFileSystem) throws -> Bool {
        var all = loadModInfo(layout: layout, fs: fs)
        guard all[id] == to else { return false }
        all[id] = from
        try saveModInfo(all, layout: layout, fs: fs)
        return true
    }

    // MARK: - Public operations

    /// Every mod's info, by mod ID. A mod renamed before MacGacha kept
    /// original names gets the oldest name History remembers.
    public func modInfo() async -> [String: ModInfo] {
        let layout = layout, fileOps = fileOps
        return (try? await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                var all = Self.loadModInfo(layout: layout, fs: fs)
                for change in (try? Self.loadHistory(layout: layout, fs: fs)) ?? [] {
                    for case .movedMod(let id, _, _, let fromName, let toName) in change.steps
                    where fromName != toName && all[id]?.originalName == nil {
                        all[id, default: ModInfo()].originalName = fromName
                    }
                }
                return all
            }
        }) ?? [:]
    }

    /// Saves what the user wrote about a mod. Typing isn't recorded in
    /// History; the agent's info is, through `ModLibraryEdit.addInfo`.
    public func saveModInfo(_ info: ModInfo, for modID: String) async throws {
        let layout = layout, fileOps = fileOps
        try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                _ = try Self.modIndex(modID, in: state)
                _ = try Self.setInfo(info, of: modID, layout: layout, fs: fs)
            }
        }
    }
}
