// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// What the mod agent is asked to do. The agent never touches files: it
/// reads a briefing MacGacha writes (names, INI section names, problems and,
/// for fixes, INI text) and answers with a plan of `ModLibraryEdit`s that
/// MacGacha checks, shows and applies as one undoable change.
public struct ModAgentRequest: Sendable, Equatable {
    public var modIDs: [String]
    /// Move mods into character folders.
    public var sort: Bool
    /// Give mods clear names.
    public var rename: Bool
    /// Fix problems Mod Check found, by editing INI files or turning off duplicates.
    public var fix: Bool
    /// Extra words from the user for this run.
    public var instructions: String
    /// Write each mod's description, tags and what its keys do.
    public var describe: Bool

    public init(modIDs: [String], sort: Bool = true, rename: Bool = false, fix: Bool = false,
        instructions: String = "", describe: Bool = false) {
        self.modIDs = modIDs
        self.sort = sort
        self.rename = rename
        self.fix = fix
        self.instructions = instructions
        self.describe = describe
    }
}

/// The text sent to the agent: fixed instructions, and the library facts.
public struct ModAgentBriefing: Sendable, Equatable {
    public let instructions: String
    public let library: String
    /// Mods described, for the UI ("12 mods").
    public let modCount: Int

    /// Both parts as one prompt, for an agent without a system prompt.
    public var combined: String { instructions + "\n\n" + library }
}

/// A proposed edit with the agent's reason, for review before applying.
public struct ModAgentProposal: Sendable, Equatable, Identifiable {
    public let id: Int
    public let edit: ModLibraryEdit
    public let reason: String
}

public struct ModAgentPlan: Sendable, Equatable {
    public let summary: String
    public let proposals: [ModAgentProposal]
    /// Things the agent couldn't or wouldn't do, for the user.
    public let notes: [String]
    /// Plan entries that were malformed and left out.
    public let rejected: [String]
    /// Lasting preferences the agent noticed, as rule lines for
    /// `_Sorting Rules.md`. Written only when the user keeps them.
    public let rules: [String]

    /// The most rules one plan may suggest.
    public static let maximumRules = 5

    /// The JSON schema the answer must follow (structured outputs).
    public static let schemaJSON = #"""
    {"type": "object", "additionalProperties": false, "required": ["summary", "edits", "notes"],
     "properties": {
      "summary": {"type": "string"},
      "notes": {"type": "array", "items": {"type": "string"}},
      "rules": {"type": "array", "items": {"type": "string"}},
      "edits": {"type": "array", "items": {
        "type": "object", "additionalProperties": false, "required": ["op", "reason"],
        "properties": {
          "op": {"type": "string", "enum": ["createFolder", "move", "rename", "editINI", "setEnabled", "describe"]},
          "mod": {"type": "string"}, "folder": {"type": "string"}, "name": {"type": "string"},
          "file": {"type": "string"}, "contents": {"type": "string"}, "enabled": {"type": "boolean"},
          "description": {"type": "string"}, "tags": {"type": "array", "items": {"type": "string"}},
          "keys": {"type": "array", "items": {"type": "object", "additionalProperties": false,
            "required": ["key", "does"], "properties": {"key": {"type": "string"}, "does": {"type": "string"}}}},
          "reason": {"type": "string"}}}}}}
    """#

    /// Reads the agent's answer: a JSON object, alone or inside other text
    /// (a code fence, a sentence before it). Malformed edits are left out
    /// and listed in `rejected`; edits for mods that aren't in `modIDs` too.
    public static func parse(_ text: String, allowedModIDs: Set<String>) throws -> ModAgentPlan {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
            let object = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
        else { throw LauncherError.io("The agent's answer wasn't a plan MacGacha can read") }
        let summary = object["summary"] as? String ?? ""
        let notes = (object["notes"] as? [Any] ?? []).compactMap { $0 as? String }
        var proposals: [ModAgentProposal] = []
        var rejected: [String] = []
        for (index, raw) in (object["edits"] as? [Any] ?? []).enumerated() {
            guard let item = raw as? [String: Any], let op = item["op"] as? String else {
                rejected.append("#\(index + 1): not an edit")
                continue
            }
            let reason = item["reason"] as? String ?? ""
            let mod = item["mod"] as? String
            if let mod, !allowedModIDs.contains(mod) {
                rejected.append("#\(index + 1): \(mod) wasn't one of the mods asked about")
                continue
            }
            var edit: ModLibraryEdit?
            switch op {
            case "createFolder":
                if let name = item["folder"] as? String ?? item["name"] as? String { edit = .createFolder(name) }
            case "move":
                if let mod {
                    let folder = (item["folder"] as? String).flatMap { $0.isEmpty || foldedName($0) == "unsorted" ? nil : $0 }
                    edit = .move(modID: mod, toFolder: folder)
                }
            case "rename":
                if let mod, let name = item["name"] as? String { edit = .rename(modID: mod, name: name) }
            case "editINI":
                if let mod, let file = item["file"] as? String, let contents = item["contents"] as? String {
                    edit = .editINI(modID: mod, file: file, contents: contents)
                }
            case "setEnabled":
                if let mod, let enabled = item["enabled"] as? Bool { edit = .setEnabled(modID: mod, enabled: enabled) }
            case "describe":
                if let mod {
                    var notes: [String: String] = [:]
                    for case let key as [String: Any] in item["keys"] as? [Any] ?? [] {
                        if let id = key["key"] as? String, let does = key["does"] as? String { notes[id.lowercased()] = does }
                    }
                    let info = ModInfo(summary: item["description"] as? String ?? "",
                        tags: (item["tags"] as? [Any] ?? []).compactMap { $0 as? String }, keyNotes: notes).cleaned()
                    if !info.isEmpty { edit = .addInfo(modID: mod, info: info) }
                }
            default:
                break
            }
            guard let edit else {
                rejected.append("#\(index + 1): \(op) is missing a field")
                continue
            }
            proposals.append(ModAgentProposal(id: proposals.count, edit: edit, reason: reason))
        }
        var rules: [String] = []
        for (index, raw) in (object["rules"] as? [Any] ?? []).enumerated() {
            guard let string = raw as? String, !string.contains(where: \.isNewline),
                let text = ModSortingRules.clean(string),
                !rules.contains(where: { foldedName($0) == foldedName(text) }) else {
                rejected.append("rule #\(index + 1): not one short line")
                continue
            }
            guard rules.count < maximumRules else {
                rejected.append("rule #\(index + 1): more than \(maximumRules) rules")
                continue
            }
            rules.append(text)
        }
        return ModAgentPlan(summary: summary, proposals: proposals, notes: notes, rejected: rejected, rules: rules)
    }
}

extension ModSupportStore {
    /// Writes the briefing for an agent run. `check` adds Mod Check's
    /// findings, and with `request.fix` the text of the INI files of mods
    /// that have problems.
    public func agentBriefing(_ request: ModAgentRequest, check: ModCheckReport? = nil) async throws
        -> ModAgentBriefing {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                return Self.agentBriefing(request, state: state, library: library, profile: layout.profile,
                    check: check, hashes: Self.hashLookup(state: state, library: library, layout: layout, fs: fs),
                    declined: Self.declinedSuggestions(layout: layout, fs: fs),
                    info: Self.loadModInfo(layout: layout, fs: fs))
            }
        }
    }

    static let maximumAgentINIBytesPerMod = 60_000
    static let maximumAgentBriefingBytes = 600_000

    static func agentBriefing(_ request: ModAgentRequest, state: ModSupportState, library: ContainedFileSystem,
        profile: ModSupportProfile, check: ModCheckReport?, hashes: ModHashLookup? = nil,
        declined: [String] = [], info: [String: ModInfo] = [:]) -> ModAgentBriefing {
        let wanted = Set(request.modIDs)
        let mods = state.mods.filter { wanted.contains($0.id) }
        let characters = ModCharacterCatalog.characters(forCoreName: profile.coreName).map(\.name)
        let problems = Dictionary(uniqueKeysWithValues: (check?.mods ?? []).map { ($0.id, $0) })
        var conflicts: [String: [String]] = [:]
        for conflict in check?.conflicts ?? [] {
            for name in conflict.mods {
                conflicts[name, default: []].append(contentsOf: conflict.mods.filter { $0 != name })
            }
        }

        var jobs: [String] = []
        if request.sort {
            jobs.append("Sort: move each mod for one playable character into that character's folder (op \"move\"). Use an existing folder when one is that character, however it is spelled; otherwise use the character's English name from the list below (the folder is created for you). The list can miss characters added to the game after this version of MacGacha: when a mod's INI sections or origin clearly name one character that isn't in the list, sort it into a folder with that name like any other, and don't tell the user the name isn't a character of the game. Mods that aren't one character's (UI, effects, weapons, libraries) go in \"Shared\". A mod already in a folder stays there unless the folder is clearly wrong for it (a character's mod in \"Shared\" or in another character's folder). If you aren't sure, leave the mod where it is and say why in notes.")
        }
        if request.rename {
            jobs.append("Name: give mods clear names (op \"rename\"): \"<Character> <Outfit or change>\", keeping the author's name in brackets if the original name had it, for example \"Raiden Kimono (by Author)\". Keep names short and unique; don't rename a mod whose name is already clear.")
        }
        if request.fix {
            jobs.append("Fix: for each problem listed, change the mod's INI text (op \"editINI\" with the whole new file text) only when the fix is certain: for example a file name the INI points to that exists under a slightly different name in the file list. To turn off a duplicate part, comment its lines out with \";\". When two mods change the same parts and both are on, you may turn one off (op \"setEnabled\" false) and say why. If a fix isn't certain, describe it in notes instead.")
        }
        if request.describe {
            jobs.append("Describe: for each mod, one op \"describe\" with \"description\" (one short factual sentence the user sees beside the mod: what it changes, for which character and which of their outfits, for example \"Summer outfit for Vodyanitsa's default look\"; for a mod that isn't one character's, what it does), \"tags\" (up to 5 short words that help find and sort it, such as Outfit, Hair, Weapon, Effect, UI, NSFW; MacGacha adds Toggles and Static itself; not the character's name, which the folder already shows) and \"keys\": for each of the mod's keys, its \"id\" from \"keys\" as \"key\" and what pressing it does as \"does\" (for example \"Jacket on and off\" or \"Cycles 3 hair colours\"), and for each of its settings, its \"id\" from \"settings\" as \"key\" and what it changes and what each value means as \"does\" (for example \"Hair: 0 default, 1 ponytail, 2 short\"); the user changes settings from MacGacha, which matters most for mods with an in-game menu and no keys. Work out what a key or setting does from its variables, its comment, the mod's readme and where the INI text uses those variables; a key with a \"condition\" only works while the condition holds, so say when. Skip what you can't tell rather than guess. Don't repeat a description or tags the mod already has.")
        }
        if jobs.isEmpty { jobs.append("Describe these mods in notes; propose no edits.") }
        jobs.append("Remember: when you notice a lasting preference in how the user organizes this library (their folders, their rules, the suggestions they turned down), suggest it in \"rules\": one short line each, at most \(ModAgentPlan.maximumRules), only ones the user doesn't have yet. Write `Put mods named \"<text>\" in <folder>.` when part of a mod's name decides its folder, since MacGacha's Sort button understands that form; the user and you read any other rule. The user decides which rules to keep.")

        let rules = ModLibraryNotes.userRules(library)
        var instructions = """
        You organize a 3DMigoto mod library for \(profile.gameID) (\(profile.coreName)) in MacGacha, a Mac game launcher. You don't run tools or touch files: you answer with one JSON object, and MacGacha checks every edit, shows it to the user, backs up what it changes and applies it as one change the user can undo.

        Your jobs:
        \(jobs.map { "- " + $0 }.joined(separator: "\n"))

        How the library works:
        - A top-level folder is either one mod or a mod folder (usually one per character) holding mods. Only two levels: "Mod folder/Mod".
        - Mods are named by their "id" in your edits. Moving or renaming never affects the game: each enabled mod is copied in by id, and its saved settings follow it.
        - Mods arrive as folders or ZIP/RAR/7z archives. Some archives hold the mod's files directly; others wrap them in one or more folders, often named after the character. MacGacha imports from the level with the mod's own INI, and "origin" keeps the archive and wrapper names: treat a character name there as strong evidence.
        - INI section names such as [TextureOverrideRaidenShogunBody] and "namespace" lines usually name the character.
        - "hashMatches" names the characters whose known hashes a mod's texture overrides use (learned from the user's sorted folders and from character fix files the user added): the strongest evidence of whose mod it is, stronger than its name.
        - An "outdated hash" is one a game update replaced, so that part of the mod stops showing. Don't edit those yourself: say in notes that More Actions > Update Outdated Hashes fixes them. If parts still don't show after that, say which character and part, so the user can look for the new hash in game (3DMigoto's hunting mode).
        - Several mods for one character can be on together when they change different things: an outfit for the default look and one for an alternate outfit use different hashes and don't clash. Only mods listed as replacing the same parts clash.
        - "keys" lists the keys a mod's INI files listen for in game ([Key…] sections): "key" is the key in 3DMigoto's names, "type" cycle, toggle, hold or activate, "states" how many settings it switches between, "sets" the variables and values it sets. A mod with keys is a toggle mod; one without is static. "settings" lists what the mod keeps between launches (its global persist variables): "id", the value it "starts" at and the "values" its files set or test. Mods with an in-game menu instead of keys keep their options here, so a mod with settings is a toggle mod too. "readme" holds the mod author's own notes, which often say what each key does. "description" and "tags" are what the user or an earlier run wrote about the mod.
        - Never propose changes to textures, models or buffers (.dds, .buf, .ib), never add programs, and never edit a file that isn't one of the mod's INI files.

        Answer with only this JSON object, no other text:
        {"summary": "one or two sentences for the user", "edits": [{"op": "createFolder"|"move"|"rename"|"editINI"|"setEnabled"|"describe", "mod": "<id>", "folder": "<mod folder, or Unsorted for the top level>", "name": "<new name>", "file": "<INI path inside the mod>", "contents": "<whole new INI text>", "enabled": true|false, "description": "<short description>", "tags": ["<tag>"], "keys": [{"key": "<key id or setting id>", "does": "<what it does; for a setting, what each value means, such as 0 default, 1 swimsuit>"}], "reason": "short reason the user sees"}], "notes": ["anything the user should know"], "rules": ["a lasting preference, as one rule line"]}
        Only include the fields an op needs. Propose nothing you aren't confident about.
        """
        if !rules.isEmpty {
            instructions += "\n\nThe user's own sorting rules come first, in order (the first that fits a mod wins):\n" + rules
        }
        if !declined.isEmpty {
            instructions += "\n\nThe user reviews every suggestion. They turned these down in earlier reviews, so don't suggest them again unless asked:\n"
                + declined.map { "- " + $0 }.joined(separator: "\n")
        }
        if !request.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            instructions += "\n\nThe user asked for this run: " + request.instructions
        }

        var lines: [String] = []
        lines.append("Game characters: " + characters.joined(separator: ", "))
        lines.append("Existing mod folders: " + ((state.folders ?? []).isEmpty ? "none"
            : (state.folders ?? []).joined(separator: ", ")))
        lines.append("Mods:")
        var budget = maximumAgentBriefingBytes
        for mod in mods {
            var entry: [String: Any] = [
                "id": mod.id, "name": mod.name, "folder": mod.group ?? "Unsorted", "enabled": mod.enabled,
                "files": mod.fileCount,
            ]
            if let origin = mod.origin { entry["origin"] = origin }
            let evidence = evidence(for: mod, library: library)
            entry["iniFiles"] = evidence.iniFiles
            var seen = Set<String>()
            entry["sections"] = Array(evidence.sections.filter { seen.insert($0.lowercased()).inserted }.prefix(40))
            if !evidence.namespaces.isEmpty { entry["namespaces"] = Array(evidence.namespaces.prefix(5)) }
            var found: [String] = []
            if let hashes {
                let total = Set(evidence.hashes).count
                let matched = hashes.matches(evidence.hashes, excluding: mod.id).prefix(3)
                if !matched.isEmpty {
                    entry["hashMatches"] = matched.map { "\($0.name): \($0.hits) of \(total) hashes" }
                }
                let outdated = Set(evidence.hashes).compactMap { hash in hashes.known.latest(hash).map { "\(hash) → \($0)" } }
                found += outdated.sorted().prefix(10).map { "outdated hash: " + $0 }
            }
            if let report = problems[mod.id] {
                found += report.missingFiles.map { "missing file: " + $0 }
                found += report.hiddenMissingIndexBuffers.map { "missing index buffer: " + $0 }
                found += report.emptyBuffers.map { "empty buffer: " + $0 }
            }
            if let others = conflicts[mod.name], !others.isEmpty {
                found.append("changes the same parts as: " + Set(others).sorted().joined(separator: ", "))
            }
            if !found.isEmpty { entry["problems"] = Array(found.prefix(30)) }
            let modControls = Self.controls(for: mod, library: library)
            let modKeys = modControls.keys
            if !modControls.persistent.isEmpty {
                entry["settings"] = modControls.persistent.prefix(30).map { variable -> [String: Any] in
                    ["id": ModControls.id(file: variable.file, variable: variable.name), "starts": variable.value,
                     "values": modControls.options(for: variable)]
                }
            }
            if !modKeys.isEmpty {
                entry["keys"] = modKeys.prefix(30).map { key -> [String: Any] in
                    var item: [String: Any] = ["id": key.id, "key": key.key, "type": key.type, "states": key.states,
                        "sets": key.variables.map { "\($0.name) = \($0.values.joined(separator: ","))" }]
                    if let condition = key.condition { item["condition"] = condition }
                    if let comment = key.comment { item["comment"] = comment }
                    return item
                }
            }
            if let known = info[mod.id] {
                if !known.summary.isEmpty { entry["description"] = known.summary }
                if !known.tags.isEmpty { entry["tags"] = known.tags }
            }
            if request.fix, !found.isEmpty {
                entry["fileList"] = modFileList(mod, library: library)
                entry["iniText"] = iniTexts(mod, library: library)
            } else if request.describe, !modKeys.isEmpty || !modControls.persistent.isEmpty {
                // Where the key variables are used tells what they switch.
                entry["iniText"] = iniTexts(mod, library: library)
            }
            if request.describe {
                let readmes = readmeTexts(mod, library: library)
                if !readmes.isEmpty { entry["readme"] = readmes }
            }
            guard let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { continue }
            guard data.count <= budget else {
                lines.append("(more mods left out: the briefing is full)")
                break
            }
            budget -= data.count
            lines.append(String(decoding: data, as: UTF8.self))
        }
        return ModAgentBriefing(instructions: instructions, library: lines.joined(separator: "\n"), modCount: mods.count)
    }

    private static func modFileList(_ mod: ModSupportState.Mod, library: ContainedFileSystem) -> [String] {
        guard let root = try? SafeRelativePath(mod.folderPath),
            let scan = try? ModSupportFileSystem.scanTree(library, root: root, validateModContent: false, limit: .mod)
        else { return [] }
        return Array(scan.files.keys.sorted().prefix(300))
    }

    private static func iniTexts(_ mod: ModSupportState.Mod, library: ContainedFileSystem) -> [String: String] {
        guard let root = try? SafeRelativePath(mod.folderPath),
            let scan = try? ModSupportFileSystem.scanTree(library, root: root, validateModContent: false, limit: .mod)
        else { return [:] }
        var texts: [String: String] = [:]
        var budget = maximumAgentINIBytesPerMod
        for relative in scan.files.keys.sorted() where relative.lowercased().hasSuffix(".ini") {
            guard let size = scan.files[relative], size <= Int64(budget),
                let path = try? SafeRelativePath(mod.folderPath + "/" + relative),
                let data = try? library.readFile(at: path, maxBytes: budget) else { continue }
            budget -= data.count
            texts[relative] = String(decoding: data, as: UTF8.self)
        }
        return texts
    }

    /// The mod's own notes (readme and toggle .txt/.md files), which often
    /// list its keys and what they do: at most 3 files, 4 KB each.
    static func readmeTexts(_ mod: ModSupportState.Mod, library: ContainedFileSystem) -> [String: String] {
        guard let root = try? SafeRelativePath(mod.folderPath),
            let scan = try? ModSupportFileSystem.scanTree(library, root: root, validateModContent: false, limit: .mod)
        else { return [:] }
        var texts: [String: String] = [:]
        let notes = scan.files.keys.filter { name in
            let lowered = name.lowercased()
            return (lowered.hasSuffix(".txt") || lowered.hasSuffix(".md")) && !lowered.hasSuffix("d3dx_user.ini")
        }
        // Readmes and anything about keys or toggles first, then the rest.
        let ranked = notes.sorted { first, second in
            func rank(_ name: String) -> Int {
                let lowered = name.lowercased()
                return ["readme", "toggle", "key", "control", "how"].contains { lowered.contains($0) } ? 0 : 1
            }
            return (rank(first), first) < (rank(second), second)
        }
        for relative in ranked.prefix(3) {
            guard let path = try? SafeRelativePath(mod.folderPath + "/" + relative),
                let data = try? library.readFile(at: path, maxBytes: 64 * 1024), !data.contains(0) else { continue }
            texts[relative] = String(String(decoding: data, as: UTF8.self).prefix(4096))
        }
        return texts
    }
}
