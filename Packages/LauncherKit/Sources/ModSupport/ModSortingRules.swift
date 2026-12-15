// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// One rule in `_Sorting Rules.md`: a list line such as
/// `- [x] Put mods named "Lady" in Skirk.` (`- [ ]` when it is off). Lines
/// without a checkbox are on, so older files keep working.
public struct ModSortingRule: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var text: String
    public var enabled: Bool
    /// When the agent suggested it ("2026-12-15", or "" without a date);
    /// nil for the user's own rules.
    public var agentDate: String?

    public init(id: UUID = UUID(), text: String, enabled: Bool = true, agentDate: String? = nil) {
        self.id = id
        self.text = text
        self.enabled = enabled
        self.agentDate = agentDate
    }

    /// What the sorter does with the rule, or nil when only the agent can
    /// read it. A folder of "Unsorted" keeps matching mods where they are.
    public var sorterForm: (match: String, folder: String)? { ModSortingRules.sorterForm(of: text) }

    /// `Put mods named "<name>" in <folder>.`, the form the sorter reads.
    public static func putMods(named name: String, in folder: String) -> String {
        "Put mods named \"\(name)\" in \(folder)."
    }
}

/// `_Sorting Rules.md` as rules plus everything else in it. Headings,
/// paragraphs, fenced examples and comments are kept byte for byte when the
/// rules are rewritten; so is every rule line that didn't change.
public struct ModSortingRules: Sendable, Equatable {
    public private(set) var rules: [ModSortingRule]
    /// The file's text when it was read; saving checks the file still has it.
    public let text: String
    /// Lines split at "\n", each still ending in "\r" in a CRLF file.
    private let lines: [String]
    /// The line of each rule in `rules`.
    private let slots: [Int]
    private let original: [UUID: (rule: ModSortingRule, line: String)]

    public static func == (lhs: ModSortingRules, rhs: ModSortingRules) -> Bool {
        lhs.text == rhs.text && lhs.rules == rhs.rules
    }

    /// The longest rule MacGacha writes; longer lines are left as text.
    public static let maximumRuleLength = 300

    /// Reads the rules. `ids` (one per rule, in order) keeps the rules'
    /// identities across a save, so an editor's rows stay put.
    public static func parse(_ text: String, ids: [UUID]? = nil) -> ModSortingRules {
        let lines = text.components(separatedBy: "\n")
        let legacy = text.contains(ModLibraryNotes.legacyIntro)
        var rules: [ModSortingRule] = []
        var slots: [Int] = []
        var original: [UUID: (rule: ModSortingRule, line: String)] = [:]
        var inFence = false
        var inComment = false
        for (index, raw) in lines.enumerated() {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            if inComment {
                if trimmed.contains("-->") { inComment = false }
                continue
            }
            if trimmed.hasPrefix("<!--") {
                if !trimmed.contains("-->") { inComment = true }
                continue
            }
            // The examples under the first template's introduction.
            if legacy, ModLibraryNotes.legacyExamples.contains(trimmed) { continue }
            guard var rule = rule(fromLine: trimmed) else { continue }
            if let ids, rules.count < ids.count { rule.id = ids[rules.count] }
            rules.append(rule)
            slots.append(index)
            original[rule.id] = (rule, raw)
        }
        return ModSortingRules(rules: rules, text: text, lines: lines, slots: slots, original: original)
    }

    private static func rule(fromLine trimmed: String) -> ModSortingRule? {
        var body: Substring
        if let first = trimmed.first, "-*+".contains(first), trimmed.dropFirst().first == " " {
            body = trimmed.dropFirst(2)
        } else if sorterForm(of: trimmed) != nil {
            // A bare "Put mods named …" line, as older versions read them.
            body = Substring(trimmed)
        } else {
            return nil
        }
        body = body.drop { $0 == " " }
        var enabled = true
        if body.hasPrefix("[ ]") {
            enabled = false
            body = body.dropFirst(3)
        } else if body.hasPrefix("[x]") || body.hasPrefix("[X]") {
            body = body.dropFirst(3)
        }
        var agentDate: String?
        let rest = body.trimmingCharacters(in: .whitespaces)
        var text = rest
        if rest.hasSuffix("-->"), let open = rest.range(of: "<!--", options: .backwards),
            open.upperBound <= rest.index(rest.endIndex, offsetBy: -3) {
            let tag = rest[open.upperBound..<rest.index(rest.endIndex, offsetBy: -3)]
                .trimmingCharacters(in: .whitespaces)
            if tag.lowercased().hasPrefix("from agent") {
                agentDate = tag.dropFirst("from agent".count).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
                text = rest[..<open.lowerBound].trimmingCharacters(in: .whitespaces)
            }
        }
        guard !text.isEmpty, text.count <= maximumRuleLength else { return nil }
        return ModSortingRule(text: text, enabled: enabled, agentDate: agentDate)
    }

    /// A rule's text as one clean line, or nil when it can't be a rule.
    public static func clean(_ raw: String) -> String? {
        let text = raw.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= maximumRuleLength, !text.contains("<!--"), !text.contains("-->"),
            !text.hasPrefix("[ ]"), !text.lowercased().hasPrefix("[x]") else { return nil }
        return text
    }

    static func render(_ rule: ModSortingRule) -> String {
        var line = "- [\(rule.enabled ? "x" : " ")] \(clean(rule.text) ?? rule.text)"
        if let date = rule.agentDate {
            line += date.isEmpty ? " <!-- from agent -->" : " <!-- from agent, \(date) -->"
        }
        return line
    }

    /// The file with `rules` in place of the ones it has: in their order, in
    /// the lines rules had, extra ones after the last rule (or at the end).
    /// Rules without text are left out.
    public func rewritten(with rules: [ModSortingRule]) -> String {
        let rules = rules.filter { Self.clean($0.text) != nil }
        let carriageReturn = lines.contains { $0.hasSuffix("\r") } ? "\r" : ""
        func line(_ rule: ModSortingRule) -> String {
            if let kept = original[rule.id], kept.rule == rule { return kept.line }
            return Self.render(rule) + carriageReturn
        }
        let extras = rules.dropFirst(slots.count).map(line)
        var output: [String] = []
        for (index, raw) in lines.enumerated() {
            if let slot = slots.firstIndex(of: index) {
                if slot < rules.count { output.append(line(rules[slot])) }
                if index == slots.last { output += extras }
                continue
            }
            output.append(raw)
        }
        if slots.isEmpty, !extras.isEmpty {
            if output.last == "" || output.last == "\r" {
                let last = output.removeLast()
                output += extras
                output.append(last)
            } else {
                output += extras
                output.append("")
            }
        }
        return output.joined(separator: "\n")
    }

    /// `put (mods|everything|anything) (named|called|with|containing|by) "X" (in|into|under) Y`.
    static func sorterForm(of text: String) -> (match: String, folder: String)? {
        guard let pattern = try? NSRegularExpression(
            pattern: #"^[-*\s]*put (?:mods|everything|anything) (?:named|called|with|containing|by) ["“'](.+?)["”'] (?:in|into|under) ["“']?(.+?)["”']?\s*\.?$"#,
            options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, range: range),
            let name = Range(match.range(at: 1), in: text), let folder = Range(match.range(at: 2), in: text) else {
            return nil
        }
        return (String(text[name]), String(text[folder]).trimmingCharacters(in: .whitespaces))
    }
}

/// The rules file changed on disk (in Finder or a text editor) since it was
/// read, so a save was refused. Read it again.
public struct ModSortingRulesChanged: Error, Sendable {}

extension ModSupportStore {
    static let maximumRulesBytes = 256 << 10

    /// Dates the user reads in the rules file and the notes log: local time,
    /// "2026-12-15 18:04:00".
    static var localStamp: Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(dateTimeSeparator: .space, timeZone: .current)
    }

    /// The rules file's text, creating it from the template when missing.
    static func readRulesText(_ library: ContainedFileSystem) throws -> String {
        let path = try SafeRelativePath(ModLibraryNotes.rulesName)
        if try library.itemType(at: path) == nil { try writeLibraryNotes(library) }
        guard try library.itemType(at: path) == .regularFile else { return "" }
        return String(decoding: try library.readFile(at: path, maxBytes: maximumRulesBytes), as: UTF8.self)
    }

    /// Writes the rules file and backs up what it had, as an undoable step.
    static func writeRulesFile(_ text: String, replacing current: String, library: ContainedFileSystem,
        fs: ContainedFileSystem, layout: ModSupportLayout, changeID: String, backupName: String) throws
        -> ModLibraryChange.Step {
        let data = Data(text.utf8)
        guard data.count <= maximumRulesBytes else { throw LauncherError.io("Sorting rules are too long") }
        let backup = try SafeRelativePath(layout.backupPath(changeID).description + "/" + backupName)
        try fs.createDirectory(at: layout.backupPath(changeID))
        try fs.writeAtomically(Data(current.utf8), to: backup)
        let path = try SafeRelativePath(ModLibraryNotes.rulesName)
        try library.writeAtomically(data, to: path)
        let digest = try ModSupportFileSystem.digest(library, at: path)
        return .editedFile(path: path.description, backup: backupName, sha256: digest.hex)
    }

    /// Adds the agent's rules (ticked in review) after the user's, tagged
    /// with today's date. Rules already there are skipped.
    static func addAgentRules(_ texts: [String], library: ContainedFileSystem, fs: ContainedFileSystem,
        layout: ModSupportLayout, changeID: String, backupName: String) throws -> [ModLibraryChange.Step] {
        let current = try readRulesText(library)
        let document = ModSortingRules.parse(current)
        var known = Set(document.rules.map { foldedName($0.text) })
        let date = Date().formatted(Self.localStamp.year().month().day())
        var added: [ModSortingRule] = []
        for raw in texts {
            guard let text = ModSortingRules.clean(raw), known.insert(foldedName(text)).inserted else { continue }
            added.append(ModSortingRule(text: text, agentDate: date))
        }
        guard !added.isEmpty else { return [] }
        return [try writeRulesFile(document.rewritten(with: document.rules + added), replacing: current,
            library: library, fs: fs, layout: layout, changeID: changeID, backupName: backupName)]
    }

    /// The rules file, read now.
    public func sortingRules() async throws -> ModSortingRules {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                try layout.ensureDirectories(fs, includeMods: state.modsDirectory == nil)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                return ModSortingRules.parse(try Self.readRulesText(library))
            }
        }
    }

    /// Writes `rules` in place of the ones in `base`, keeping the rest of
    /// the file, as a change History can undo. Throws
    /// `ModSortingRulesChanged` when the file changed since `base` was read.
    public func saveSortingRules(_ rules: [ModSortingRule], over base: ModSortingRules) async throws
        -> ModSortingRules {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                let current = try Self.readRulesText(library)
                guard current == base.text else { throw ModSortingRulesChanged() }
                let kept = rules.filter { ModSortingRules.clean($0.text) != nil }
                let text = base.rewritten(with: kept)
                guard text != current else { return base }
                let changeID = UUID().uuidString
                let step = try Self.writeRulesFile(text, replacing: current, library: library, fs: fs, layout: layout,
                    changeID: changeID, backupName: "1.md")
                var change = ModLibraryChange(id: changeID, date: Date(), kind: .rules,
                    subject: Self.changedRule(from: base.rules, to: kept), steps: [step], undone: false)
                try Self.record(&change, layout: layout, fs: fs)
                return ModSortingRules.parse(text, ids: kept.map(\.id))
            }
        }
    }

    /// The text of the first rule added, removed, edited or switched, so
    /// History can say which rule changed ("" when only the order did).
    static func changedRule(from old: [ModSortingRule], to new: [ModSortingRule]) -> String {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Set(new.map(\.id))
        let changed = new.first { rule in before[rule.id].map { $0.text != rule.text || $0.enabled != rule.enabled } ?? true }
            ?? old.first { !after.contains($0.id) }
        guard let text = changed.flatMap({ ModSortingRules.clean($0.text) }) else { return "" }
        return text.count > 80 ? String(text.prefix(79)) + "…" : text
    }

    /// Where the rules file is, created from the template when missing.
    public func sortingRulesURL() async throws -> URL {
        _ = try await sortingRules()
        return try await modsDirectoryURL().appendingPathComponent(ModLibraryNotes.rulesName)
    }

    // MARK: - Agent notes

    static func agentNotesPath(_ layout: ModSupportLayout) -> SafeRelativePath {
        try! SafeRelativePath("\(layout.managerPath)/agent-notes.md")
    }

    static let maximumAgentNotesBytes = 256 << 10

    /// Adds a reviewed plan's summary and notes, and the suggestions the
    /// user turned down, to `ModManager/agent-notes.md`. The next run reads
    /// the turned-down ones, so the agent doesn't suggest them again.
    public func recordAgentReview(_ plan: ModAgentPlan, declined: [ModLibraryEdit]) async throws {
        let layout = layout, fileOps = fileOps
        try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                func line(_ text: String) -> String {
                    text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
                }
                let stamp = Date().formatted(Self.localStamp.year().month().day().time(includingFractionalSeconds: false))
                var entry = "## \(stamp)\n\n"
                if !plan.summary.isEmpty { entry += line(plan.summary) + "\n\n" }
                for note in plan.notes { entry += "- " + line(note) + "\n" }
                if !declined.isEmpty {
                    entry += "\nDeclined:\n"
                    for edit in declined { entry += "- " + line(Self.describe(edit, state: state)) + "\n" }
                }
                guard entry.count > stamp.count + 6 else { return }
                let path = Self.agentNotesPath(layout)
                var text = ""
                if try fs.itemType(at: path) == .regularFile {
                    text = String(decoding: try fs.readFile(at: path, maxBytes: Self.maximumAgentNotesBytes * 2),
                        as: UTF8.self)
                } else {
                    text = "# Mod agent notes\n\nWhat the mod agent said after each run, newest last. MacGacha also reads the declined suggestions so the agent doesn't repeat them.\n\n"
                }
                text += entry + "\n"
                // Keep the newest entries when the log grows too long.
                while text.utf8.count > Self.maximumAgentNotesBytes,
                    let first = text.range(of: "\n## "),
                    let next = text.range(of: "\n## ", range: first.upperBound..<text.endIndex) {
                    text.removeSubrange(first.lowerBound..<next.lowerBound)
                }
                try fs.createDirectory(at: SafeRelativePath(layout.managerPath))
                try fs.writeAtomically(Data(text.utf8), to: path)
            }
        }
    }

    /// The agent notes log, or "" when there is none.
    public func agentNotes() async -> String {
        let layout = layout, fileOps = fileOps
        return (try? await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let path = Self.agentNotesPath(layout)
                guard try fs.itemType(at: path) == .regularFile else { return "" }
                return String(decoding: try fs.readFile(at: path, maxBytes: Self.maximumAgentNotesBytes * 2),
                    as: UTF8.self)
            }
        }) ?? ""
    }

    /// Where the agent notes log is, or nil before the first run.
    public func agentNotesURL() -> URL? {
        let url = layout.root.appendingPathComponent(Self.agentNotesPath(layout).description)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The suggestions turned down in the latest reviews, newest last.
    static func declinedSuggestions(layout: ModSupportLayout, fs: ContainedFileSystem, limit: Int = 40) -> [String] {
        let path = agentNotesPath(layout)
        guard (try? fs.itemType(at: path)) == .regularFile,
            let data = try? fs.readFile(at: path, maxBytes: maximumAgentNotesBytes * 2) else { return [] }
        var found: [String] = []
        var inDeclined = false
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false) {
            if line == "Declined:" {
                inDeclined = true
            } else if inDeclined, line.hasPrefix("- ") {
                found.append(String(line.dropFirst(2)))
            } else {
                inDeclined = false
            }
        }
        return Array(found.suffix(limit))
    }
}
