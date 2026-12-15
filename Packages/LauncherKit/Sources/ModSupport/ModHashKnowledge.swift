// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// Hashes MacGacha knows, for sorting and fixing mods. A texture override's
/// `hash =` names one part of one character, so a mod's hashes say whose it
/// is more reliably than its name. They come from two places: the user's own
/// character folders (every hash of a mod in "Sandrone" is Sandrone's) and
/// fix scripts or hash.json files the user adds, which also list the hashes a
/// game update replaced. Nothing is bundled or downloaded.
struct ModHashKnowledge: Codable, Sendable, Equatable {
    var schemaVersion = 1
    /// Lowercased hash → character; "" when sources disagree.
    var characters: [String: String] = [:]
    /// Old hash → the hash that replaced it.
    var updates: [String: String] = [:]

    static let maximumEntries = 400_000
    static let maximumStoredBytes = 32 << 20
    static let maximumImportBytes = 16 << 20

    /// Records a hash's character; one hash named for two characters is
    /// marked unknown rather than guessed.
    mutating func add(_ hash: String, character: String) {
        let hash = hash.lowercased()
        guard !character.isEmpty else { return }
        if let known = characters[hash] {
            if foldedName(known) != foldedName(character) { characters[hash] = "" }
        } else {
            characters[hash] = character
        }
    }

    /// The newest hash for an outdated one, following a chain (a → b → c).
    func latest(_ hash: String) -> String? {
        let start = hash.lowercased()
        var current = start
        var steps = 0
        while let next = updates[current], next != start, steps < 8 {
            current = next
            steps += 1
        }
        return current == start ? nil : current
    }

    // MARK: - Reading fix scripts and hash files

    private static let hex = "[0-9a-fA-F]{8}"
    /// Words for a part of a character, dropped from names like "VesnaWings".
    private static let partWords: Set<String> = ["hair", "helmet", "wings", "body", "head", "dress", "face",
        "extra", "weapon", "pos", "position", "global", "cn", "draw", "blend", "texcoord", "ib", "vb", "all",
        "but", "skin", "outfit", "cape", "mask", "glasses", "hat", "tail"]
    private static let notCharacters: Set<String> = ["characters", "character", "weapons", "enemies", "enemy",
        "npcs", "npc", "objects", "ui", "monsters", "remaps", "fixes", "hashes", "data"]

    private static func groups(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let string = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: string.length)).map { match in
            (0..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : string.substring(with: range)
            }
        }
    }

    /// A character name from a label in a fix file: the catalog's spelling
    /// when it names a known character; otherwise (`strict` off) the label
    /// without part words ("NewcomerWings" → "Newcomer").
    static func characterName(_ label: String, matcher: ModCharacterMatcher, strict: Bool) -> String? {
        if let index = matcher.mentions(in: label).first { return matcher.characters[index].name }
        guard !strict else { return nil }
        var words = ModCharacterCatalog.words(label)
        while words.count > 1, let last = words.last, partWords.contains(last) { words.removeLast() }
        guard !words.isEmpty, words.count <= 3, !notCharacters.contains(words.joined()),
            words.allSatisfy({ $0.first?.isLetter == true }) else { return nil }
        let name = words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        return validateDisplayName(name)
    }

    /// Reads what a fix script (such as the GIMI community's GIFix
    /// scripts) or a hash.json says. It understands, anywhere in the text:
    /// `"old": "new"` hash pairs (updates); objects naming a
    /// `PlayerCharacterData/<Name>/` folder (that character's hashes, and
    /// `old_x`/`new_x` pairs); `"Name": {"old": "new", …}` tables;
    /// `"hash": RemapData("Name", …)`; and `# Name` comments over pairs.
    /// A file named hash.json is the hashes of the character its folder names.
    static func parse(_ text: String, fileName: String, folder: String, matcher: ModCharacterMatcher,
        into found: inout ModHashKnowledge) {
        let pair = "\"(\(hex))\"\\s*:\\s*\"(\(hex))\""
        for match in groups(pair, in: text) where match[1].lowercased() != match[2].lowercased() {
            found.updates[match[1].lowercased()] = match[2].lowercased()
        }
        for object in groups("\\{[^{}]*\\}", in: text) {
            let body = object[0]
            guard let folder = groups("PlayerCharacterData/([A-Za-z0-9_ ]+)/", in: body).first,
                let name = characterName(folder[1], matcher: matcher, strict: false) else { continue }
            for value in groups("\"(\(hex))\"", in: body) { found.add(value[1], character: name) }
            var olds: [String: String] = [:]
            var news: [String: String] = [:]
            for field in groups("\"(old|new)_([A-Za-z0-9_]+)\"\\s*:\\s*\"(\(hex))\"", in: body) {
                if field[1] == "old" { olds[field[2]] = field[3].lowercased() } else { news[field[2]] = field[3].lowercased() }
            }
            for (key, old) in olds {
                if let new = news[key], new != old { found.updates[old] = new }
            }
        }
        for table in groups("\"([A-Za-z][A-Za-z0-9 _]*)\"\\s*:\\s*\\{([^{}]*)\\}", in: text) {
            let pairs = groups(pair, in: table[2])
            guard !pairs.isEmpty, let name = characterName(table[1], matcher: matcher, strict: false) else { continue }
            for match in pairs {
                found.add(match[1], character: name)
                found.add(match[2], character: name)
            }
        }
        for remap in groups("\"(\(hex))\"\\s*:\\s*RemapData\\(\\s*\"([^\"]+)\"", in: text) {
            if let name = characterName(remap[2], matcher: matcher, strict: true) {
                found.add(remap[1], character: name)
            }
        }
        var current: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                current = characterName(String(trimmed.dropFirst()), matcher: matcher, strict: true)
                continue
            }
            let pairs = groups(pair, in: trimmed)
            if pairs.isEmpty {
                if !trimmed.isEmpty { current = nil }
                continue
            }
            guard let current else { continue }
            for match in pairs {
                found.add(match[1], character: current)
                found.add(match[2], character: current)
            }
        }
        if fileName.lowercased() == "hash.json",
            let name = characterName(folder, matcher: matcher, strict: false) {
            for value in groups("\"(\(hex))\"", in: text) { found.add(value[1], character: name) }
        }
    }

    // MARK: - Updating INI text

    /// The INI text with each outdated `hash =` value replaced by its newest
    /// hash, or nil when nothing changes. A mod that already uses a new hash
    /// somewhere (one made for both game versions) keeps that line as it is.
    func updatingHashes(in text: String) -> String? {
        let lowered = text.lowercased()
        var changed = false
        let lines = text.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces).lowercased()
            guard trimmed.hasPrefix("hash"),
                trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces).hasPrefix("="),
                let equals = line.firstIndex(of: "=") else { return line }
            let rest = line[line.index(after: equals)...]
            let value = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.count == 8, value.allSatisfy(\.isHexDigit), let new = latest(value),
                !lowered.contains(new), let range = rest.range(of: value) else { return line }
            changed = true
            return line.replacingCharacters(in: range, with: new)
        }
        return changed ? lines.joined(separator: "\n") : nil
    }
}

/// What adding hash files found.
public struct ModHashImportResult: Sendable, Equatable {
    /// Hashes now known to belong to a character.
    public let characterHashes: Int
    /// Old hashes with a newer one.
    public let updates: Int
    /// Characters those hashes belong to.
    public let characters: Int
}

/// Whose hashes a mod uses: imported hashes first, then what the user's
/// own folders teach.
struct ModHashLookup: Sendable {
    var known: ModHashKnowledge
    /// Hash → folder → IDs of the mods in that folder that use it.
    var learned: [String: [String: Set<String>]]

    /// A mod's own hashes never count as evidence for itself.
    func character(of hash: String, excluding id: String) -> String? {
        if let name = known.characters[hash] { return name.isEmpty ? nil : name }
        guard let folders = learned[hash] else { return nil }
        let names = folders.filter { !$0.value.subtracting([id]).isEmpty }.map(\.key)
        return names.count == 1 ? names[0] : nil
    }

    /// Characters the hashes belong to, most hits first.
    func matches(_ hashes: [String], excluding id: String) -> [(name: String, hits: Int)] {
        var hits: [String: Int] = [:]
        var spelled: [String: String] = [:]
        for hash in Set(hashes) {
            guard let name = character(of: hash, excluding: id)
                ?? known.latest(hash).flatMap({ character(of: $0, excluding: id) }) else { continue }
            let key = foldedName(name)
            hits[key, default: 0] += 1
            if spelled[key] == nil { spelled[key] = name }
        }
        return hits.map { (name: spelled[$0.key] ?? $0.key, hits: $0.value) }
            .sorted { $0.hits != $1.hits ? $0.hits > $1.hits : $0.name < $1.name }
    }

    /// The one character the hashes clearly belong to: at least two hits,
    /// and three times as many as any other.
    func best(_ hashes: [String], excluding id: String) -> String? {
        let ranked = matches(hashes, excluding: id)
        guard let top = ranked.first, top.hits >= 2 else { return nil }
        if ranked.count > 1, ranked[1].hits * 3 > top.hits { return nil }
        return top.name
    }
}

extension ModSupportStore {
    static func hashKnowledgePath(_ layout: ModSupportLayout) -> SafeRelativePath {
        try! SafeRelativePath("\(layout.managerPath)/character-hashes.json")
    }

    /// Hashes the user added; empty when there are none or the file is damaged.
    static func loadHashKnowledge(layout: ModSupportLayout, fs: ContainedFileSystem) -> ModHashKnowledge {
        let path = hashKnowledgePath(layout)
        guard (try? fs.itemType(at: path)) == .regularFile,
            let data = try? fs.readFile(at: path, maxBytes: ModHashKnowledge.maximumStoredBytes),
            let known = try? JSONDecoder().decode(ModHashKnowledge.self, from: data), known.schemaVersion == 1
        else { return ModHashKnowledge() }
        return known
    }

    /// Imported hashes plus the hashes of mods in each folder (but "Shared").
    static func hashLookup(state: ModSupportState, library: ContainedFileSystem, layout: ModSupportLayout,
        fs: ContainedFileSystem) -> ModHashLookup {
        var learned: [String: [String: Set<String>]] = [:]
        for mod in state.mods {
            guard !Task.isCancelled else { break }
            guard let group = mod.group, foldedName(group) != foldedName("Shared") else { continue }
            for hash in Set(evidence(for: mod, library: library).hashes) {
                learned[hash, default: [:]][group, default: []].insert(mod.id)
            }
        }
        return ModHashLookup(known: loadHashKnowledge(layout: layout, fs: fs), learned: learned)
    }

    /// Adds the hashes in fix scripts or hash.json files. A later file wins
    /// over what an earlier one said about the same hash.
    public func importHashes(from urls: [URL]) async throws -> ModHashImportResult {
        let layout = layout, fileOps = fileOps
        let matcher = ModCharacterMatcher(characters: ModCharacterCatalog.characters(forCoreName: layout.profile.coreName))
        return try await gate.run {
            try await BlockingIO.run {
                var found = ModHashKnowledge()
                for url in urls {
                    try Task.checkCancellation()
                    guard url.isFileURL, url.path.hasPrefix("/"), !url.lastPathComponent.isEmpty else { continue }
                    let source = try ContainedFileSystem(root: url.deletingLastPathComponent())
                    let name = try SafeRelativePath(url.lastPathComponent)
                    guard try source.itemType(at: name) == .regularFile else { continue }
                    let data = try source.readFile(at: name, maxBytes: ModHashKnowledge.maximumImportBytes)
                    guard !data.contains(0) else { continue }
                    ModHashKnowledge.parse(String(decoding: data, as: UTF8.self), fileName: url.lastPathComponent,
                        folder: url.deletingLastPathComponent().lastPathComponent, matcher: matcher, into: &found)
                }
                let named = found.characters.filter { !$0.value.isEmpty }
                let result = ModHashImportResult(characterHashes: named.count, updates: found.updates.count,
                    characters: Set(named.values.map(foldedName)).count)
                guard !found.characters.isEmpty || !found.updates.isEmpty else { return result }
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                var known = Self.loadHashKnowledge(layout: layout, fs: fs)
                known.characters.merge(found.characters) { _, new in new }
                known.updates.merge(found.updates) { _, new in new }
                guard known.characters.count + known.updates.count <= ModHashKnowledge.maximumEntries else {
                    throw LauncherError.io("Too many hashes")
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let encoded = try encoder.encode(known)
                guard encoded.count <= ModHashKnowledge.maximumStoredBytes else { throw LauncherError.io("Too many hashes") }
                try fs.createDirectory(at: SafeRelativePath(layout.managerPath))
                try fs.writeAtomically(encoded, to: Self.hashKnowledgePath(layout))
                return result
            }
        }
    }

    /// INI edits that replace outdated hashes (ones an added fix file says
    /// a game update replaced) with their new ones, for the given mods or
    /// every mod that is on. Apply them as one change that History can undo.
    public func outdatedHashEdits(modIDs: [String]? = nil) async throws -> [ModLibraryEdit] {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let known = Self.loadHashKnowledge(layout: layout, fs: fs)
                guard !known.updates.isEmpty else { return [] }
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                let wanted = modIDs.map(Set.init)
                var edits: [ModLibraryEdit] = []
                for mod in state.mods {
                    try Task.checkCancellation()
                    if let wanted { guard wanted.contains(mod.id) else { continue } } else if !mod.enabled { continue }
                    guard let root = try? SafeRelativePath(mod.folderPath),
                        let scan = try? ModSupportFileSystem.scanTree(library, root: root, validateModContent: false,
                            limit: .mod) else { continue }
                    for relative in scan.files.keys.sorted() where relative.lowercased().hasSuffix(".ini") {
                        guard let path = try? SafeRelativePath(mod.folderPath + "/" + relative),
                            let data = try? library.readFile(at: path, maxBytes: Self.maximumEditedINIBytes),
                            !data.contains(0), let text = String(data: data, encoding: .utf8),
                            let updated = known.updatingHashes(in: text)
                        else { continue }
                        edits.append(.editINI(modID: mod.id, file: relative, contents: updated))
                    }
                }
                return edits
            }
        }
    }
}
