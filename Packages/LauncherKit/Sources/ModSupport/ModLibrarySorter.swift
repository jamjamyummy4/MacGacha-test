// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// Rule-based sorting: offline, free and instant. It reads each mod's names,
/// the archive it came from, its INI file names, section names and
/// namespaces, and proposes a character folder only when one character
/// clearly stands out. Anything unclear stays unsorted for the user or the
/// agent. Nothing moves until the user applies the suggestions.
extension ModSupportStore {
    /// Suggestions for the given mods, or for every unsorted mod.
    public func suggestSorting(modIDs: [String]? = nil) async throws -> [ModSortSuggestion] {
        let layout = layout, fileOps = fileOps, profile = layout.profile
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                return Self.sortSuggestions(state: state, library: library, coreName: profile.coreName,
                    modIDs: modIDs)
            }
        }
    }

    static func sortSuggestions(state: ModSupportState, library: ContainedFileSystem, coreName: String,
        modIDs: [String]?) -> [ModSortSuggestion] {
        let matcher = ModCharacterMatcher(characters: ModCharacterCatalog.characters(forCoreName: coreName))
        let rules = userSortRules(ModLibraryNotes.userRules(library))
        let wanted = modIDs.map(Set.init)
        var result: [ModSortSuggestion] = []
        for mod in state.mods {
            guard !Task.isCancelled else { break }
            if let wanted { guard wanted.contains(mod.id) else { continue } } else if mod.group != nil { continue }
            var target: String?
            var reason = ModSortSuggestion.Reason.userRule
            if let rule = rules.first(where: { mod.name.localizedCaseInsensitiveContains($0.match) }) {
                target = rule.folder
            } else if let found = matcher.best(evidence(for: mod, library: library)) {
                reason = found.reason
                // An existing folder that names the same character, however spelled.
                target = state.folders?.first { matcher.mentions(in: $0) == [found.character] }
                    ?? matcher.characters[found.character].name
            }
            guard let target, let folder = validateDisplayName(target), !folder.hasPrefix("."),
                mod.group.map(foldedName) != foldedName(folder) else { continue }
            let existing = state.folders?.first { foldedName($0) == foldedName(folder) }
            result.append(ModSortSuggestion(modID: mod.id, modName: mod.name, folder: existing ?? folder,
                reason: reason, createsFolder: existing == nil))
        }
        return result
    }

    /// "Put mods named "Lady" in Skirk." style lines from `_Sorting Rules.md`.
    static func userSortRules(_ text: String) -> [(match: String, folder: String)] {
        guard let pattern = try? NSRegularExpression(
            pattern: #"^[-*\s]*put (?:mods|everything|anything) (?:named|called|with|containing|by) ["“'](.+?)["”'] (?:in|into|under) ["“']?(.+?)["”']?\s*\.?$"#,
            options: [.caseInsensitive]) else { return [] }
        var rules: [(match: String, folder: String)] = []
        for line in text.split(separator: "\n") {
            let line = String(line)
            let range = NSRange(line.startIndex..., in: line)
            guard let match = pattern.firstMatch(in: line, range: range),
                let name = Range(match.range(at: 1), in: line), let folder = Range(match.range(at: 2), in: line) else {
                continue
            }
            let target = String(line[folder]).trimmingCharacters(in: .whitespaces)
            // "Unsorted" keeps a mod where it is.
            guard foldedName(target) != foldedName("Unsorted") else { continue }
            rules.append((String(line[name]), target))
        }
        return rules
    }

    /// What a mod says about itself. Reads at most 20 INI files of 2 MB.
    static func evidence(for mod: ModSupportState.Mod, library: ContainedFileSystem) -> ModCharacterMatcher.Evidence {
        var evidence = ModCharacterMatcher.Evidence()
        evidence.names = [mod.name, mod.folderName]
        evidence.origin = mod.origin
        guard let root = try? SafeRelativePath(mod.folderPath),
            let scan = try? ModSupportFileSystem.scanTree(library, root: root, validateModContent: false, limit: .mod)
        else { return evidence }
        let inis = scan.files.keys.filter { $0.lowercased().hasSuffix(".ini") }.sorted().prefix(20)
        for relative in inis {
            evidence.iniFiles.append(modFolderName(relative))
            guard let path = try? SafeRelativePath(mod.folderPath + "/" + relative),
                let data = try? library.readFile(at: path, maxBytes: 2 << 20) else { continue }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("["), let end = trimmed.firstIndex(of: "]") {
                    evidence.sections.append(String(trimmed[trimmed.index(after: trimmed.startIndex)..<end]))
                } else if trimmed.lowercased().hasPrefix("namespace"), let equals = trimmed.firstIndex(of: "=") {
                    evidence.namespaces.append(String(trimmed[trimmed.index(after: equals)...]))
                }
            }
        }
        return evidence
    }
}
