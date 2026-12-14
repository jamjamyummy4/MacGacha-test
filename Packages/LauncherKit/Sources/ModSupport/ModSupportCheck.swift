// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// A read-only check of the enabled mods in the library, plus the warnings
/// 3DMigoto wrote in the game's latest exported log.
public struct ModCheckReport: Sendable, Equatable {
    /// Enabled mods with something to report, in name order.
    public var mods: [ModSessionReport.Mod] = []
    /// Enabled mods that could not be read, with the reason.
    public var unreadable: [Unreadable] = []
    /// Groups of enabled mods that replace the same things.
    public var conflicts: [Conflict] = []
    public var checkedMods = 0
    public var engineLog: ModEngineLog?

    public struct Unreadable: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var reason: String
    }

    public struct Conflict: Sendable, Equatable, Identifiable {
        /// Names of the mods involved, sorted.
        public var mods: [String]
        /// How many texture-override matches they share.
        public var shared: Int
        public var id: String { mods.joined(separator: "\u{1F}") }
    }

    public init() {}
}

/// The warnings in one exported d3d11_log.txt, deduplicated.
public struct ModEngineLog: Sendable, Equatable {
    public var url: URL
    public var date: Date?
    public var warnings: [ModEngineWarning]
    /// More distinct lines than were kept.
    public var truncated = false
}

public struct ModEngineWarning: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// "Failed to substantiate custom …" (usually an empty buffer the mod
        /// shipped) or "Failed to load custom … resource" (a missing file).
        case resourceFailed
        /// The mod refers to a variable or command list defined somewhere that isn't loaded.
        case missingReference
        /// Two sections match the same thing (duplicate hash / match_priority).
        case conflict
        /// A line 3DMigoto could not read: an unrecognised entry, a syntax
        /// error or a section written twice in one file.
        case notUnderstood
        case other
    }

    /// The message itself (for a syntax error, the error after its `^` marker).
    public var text: String
    /// The lines 3DMigoto wrote with it: the sections involved, or the
    /// command a syntax error is in.
    public var details: [String]
    public var count: Int
    /// The library mods its lines name, in order.
    public var modNames: [String]
    public var kind: Kind
    /// The first mod named, if any.
    public var modName: String? { modNames.first }
    public var id: String { ([text] + details).joined(separator: "\n") }

    public init(text: String, details: [String] = [], count: Int = 1, modNames: [String] = [], kind: Kind) {
        self.text = text
        self.details = details
        self.count = count
        self.modNames = modNames
        self.kind = kind
    }
}

/// Space used by one game's XXMI data.
public struct ModStorageUsage: Sendable, Equatable {
    public var library: Int64?
    public var packages: Int64?
    public var shaderCache: Int64?
    /// Launch sessions still on disk (a running game's session, or leftovers)
    /// and reclaimable staging.
    public var sessions: Int64?
    public init() {}
}

extension ModSupportStore {
    static let maximumEngineLogBytes = 4 << 20
    static let maximumEngineWarnings = 400

    /// Folder of the saved mod settings and their history (d3dx-user.json,
    /// d3dx-settings.json, history/, last-session-report.json).
    public nonisolated var userSettingsDirectory: URL {
        layout.gameRoot.appendingPathComponent("User", isDirectory: true)
    }

    /// MacGacha's Logs folder, where session logs and 3DMigoto's exported logs go.
    public nonisolated var logsDirectory: URL {
        layout.root.appendingPathComponent("Logs", isDirectory: true)
    }

    /// The newest exported 3DMigoto log for this game, if any.
    public nonisolated func latestEngineLogURL() -> URL? {
        Self.latestLog(in: logsDirectory, gameID: layout.profile.gameID, suffix: ".d3d11_log.txt")
    }

    /// The newest MacGacha session log for this game, if any.
    public nonisolated func latestSessionLogURL() -> URL? {
        Self.latestLog(in: logsDirectory, gameID: layout.profile.gameID, suffix: ".log")
    }

    static func latestLog(in directory: URL, gameID: String, suffix: String) -> URL? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let names = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        let prefix = gameID + "-"
        return names.filter { url in
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
            // "<stem>.log" only, not "<stem>.d3d11_log.txt" or other exports.
            if suffix == ".log", name.dropLast(suffix.count).contains(".") { return false }
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.max { lhs, rhs in
            let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return left == right ? lhs.lastPathComponent < rhs.lastPathComponent : left < right
        }
    }

    /// Reads every enabled mod in the library without changing anything:
    /// missing files, empty buffers, `ib = null` lines, and mods that replace
    /// the same things. Also reads the latest exported 3DMigoto log.
    public func checkMods() async throws -> ModCheckReport {
        let layout = layout, fileOps = fileOps
        let logURL = latestEngineLogURL()
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                let namespaces = Self.installedLibraryNamespaces(layout: layout, state: state, fs: fs)
                var report = ModCheckReport()
                var owners: [String: Set<String>] = [:]
                var namespaceOwners: [String: [String]] = [:]
                let enabled = state.mods.filter { $0.enabled && !isDisabledByName($0.folderPath) }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                for mod in enabled {
                    try Task.checkCancellation()
                    report.checkedMods += 1
                    do {
                        let result = try ModSupportSessionCompat.analyze(fs: library,
                            modDirectory: SafeRelativePath(mod.folderPath), id: mod.id, name: mod.name, rewrite: false,
                            libraryNamespaces: namespaces)
                        for key in result.overrideKeys { owners[key, default: []].insert(mod.name) }
                        for namespace in result.mod.namespaces
                            where namespaceOwners[namespace.lowercased()]?.contains(mod.name) != true {
                            namespaceOwners[namespace.lowercased(), default: []].append(mod.name)
                        }
                        let found = result.mod
                        if !found.missingFiles.isEmpty || !found.emptyBuffers.isEmpty
                            || !found.hiddenMissingIndexBuffers.isEmpty || found.hiddenNullIndexBuffers > 0
                            || !found.leftOut.isEmpty || found.globalTriggers > 0 {
                            report.mods.append(found)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        report.unreadable.append(.init(id: mod.id, name: mod.name,
                            reason: String(describing: error)))
                    }
                }
                report.conflicts = Self.conflicts(owners)
                let names = Dictionary(state.mods.map { ($0.id.lowercased(), $0.name) }, uniquingKeysWith: { first, _ in first })
                report.engineLog = logURL.flatMap { Self.readEngineLog($0, modNames: names) }
                if var log = report.engineLog {
                    Self.attributeMissingFiles(in: &log, mods: report.mods)
                    Self.attributeNamespaces(in: &log, owners: namespaceOwners)
                    report.engineLog = log
                }
                return report
            }
        }
    }

    /// Namespaces of the installed package's own libraries; empty when the
    /// package is missing or unreadable.
    static func installedLibraryNamespaces(layout: ModSupportLayout, state: ModSupportState,
        fs: ContainedFileSystem) -> Set<String> {
        do {
            guard let version = state.activeVersion,
                let manifest = try installedManifest(layout: layout, profile: layout.profile, fs: fs,
                    state: state, strict: false) else { return [] }
            let payload = try payloadDirectory(for: manifest)
            let root = try SafeRelativePath(layout.packagePath(for: version).description
                + (payload.map { "/" + $0.description } ?? ""))
            return ModSupportSessionCompat.libraryNamespaces(fs: fs,
                libraries: try librariesPath(payloadRoot: root, coreName: layout.profile.coreName))
        } catch {
            return []
        }
    }

    /// Groups shared texture-override matches by the set of mods sharing them.
    static func conflicts(_ owners: [String: Set<String>]) -> [ModCheckReport.Conflict] {
        var groups: [[String]: Int] = [:]
        for names in owners.values where names.count > 1 {
            groups[names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, default: 0] += 1
        }
        return groups.map { ModCheckReport.Conflict(mods: $0.key, shared: $0.value) }
            .sorted { $0.shared != $1.shared ? $0.shared > $1.shared : $0.id < $1.id }
    }

    /// The log's messages, one entry per distinct message, attributed to the
    /// mods its lines name. A log too large to read whole (higher log levels)
    /// is read at its start, where the first load's warnings are, and its end,
    /// where a later reload's are. At `log_level=info` or `debug` (Detailed,
    /// Everything) 3DMigoto also logs routine lines, unmarked; there only
    /// messages that read like warnings are kept (`readsLikeWarning`). Such a
    /// log says so in a `log_level=` line early in each load, and echoes each
    /// INI setting it parses as an indented `key=value` line, which it never
    /// writes at `warning`: either one marks the log, and a reload keeps the
    /// mark, as its own level line may fall in the part that is not read.
    /// 3DMigoto writes some messages over several lines (a duplicate hash
    /// with both sections, a syntax error with a `^` marker line); those are
    /// kept together as one message. A reload (F10) re-reads every INI and
    /// logs its warnings again, so only the latest load is counted.
    static func readEngineLog(_ url: URL, modNames: [String: String]) -> ModEngineLog? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let part = UInt64(maximumEngineLogBytes)
        let whole = size <= 2 * part
        guard (try? handle.seek(toOffset: 0)) != nil,
            let head = try? handle.read(upToCount: Int(whole ? size : part)) else { return nil }
        var parts = [String(decoding: head, as: UTF8.self).split(whereSeparator: \.isNewline)]
        if !whole {
            guard (try? handle.seek(toOffset: size - part)) != nil,
                let tail = try? handle.read(upToCount: Int(part)) else { return nil }
            var end = String(decoding: tail, as: UTF8.self).split(whereSeparator: \.isNewline)
            // Each part may be cut inside a line.
            if !parts[0].isEmpty { parts[0].removeLast() }
            if !end.isEmpty { end.removeFirst() }
            parts.append(end)
        }
        let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        var log = ModEngineLog(url: url, date: date, warnings: [])
        var index: [String: Int] = [:]
        // Other lines have their own cap, so they never crowd out warnings.
        var otherCount = 0
        var verbose = false
        // For each kept warning: whether it would be kept in a verbose load.
        var warningLike: [Bool] = []
        var message: [String] = []
        var indented = false
        var remaining = 0
        func add(_ message: [String]) {
            let warning = engineWarning(message, modNames: modNames)
            let like = readsLikeWarning(message, indented: indented, kind: warning.kind)
            if verbose && !like { return }
            if let position = index[warning.id] {
                log.warnings[position].count += 1
                return
            }
            let isOther = warning.kind == .other
            guard (isOther ? otherCount : log.warnings.count - otherCount) < maximumEngineWarnings else {
                log.truncated = true
                return
            }
            if isOther { otherCount += 1 }
            index[warning.id] = log.warnings.count
            log.warnings.append(warning)
            warningLike.append(like)
        }
        // The load turns out to be verbose: drop what was kept before it said so.
        func becomeVerbose() {
            verbose = true
            log.warnings = log.warnings.indices.filter { warningLike[$0] }.map { log.warnings[$0] }
            warningLike = Array(repeating: true, count: log.warnings.count)
            otherCount = log.warnings.filter { $0.kind == .other }.count
            index = [:]
            for (position, warning) in log.warnings.enumerated() { index[warning.id] = position }
        }
        for lines in parts {
            // A message never continues across the part that was not read.
            if !message.isEmpty { add(message) }
            message = []
            remaining = 0
            for raw in lines {
                let text = raw.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                if text.hasPrefix("log_level=") {
                    // 3DMigoto names its level only from `info` up, early in each load.
                    if !message.isEmpty { add(message) }
                    message = []
                    remaining = 0
                    if !verbose, text == "log_level=info" || text == "log_level=debug" { becomeVerbose() }
                    continue
                }
                if !verbose, raw.first?.isWhitespace == true, isSettingEcho(text) {
                    if !message.isEmpty { add(message) }
                    message = []
                    remaining = 0
                    becomeVerbose()
                    continue
                }
                if let banner = loadBanner(text) {
                    // Banner lines end the open message and aren't messages themselves.
                    if !message.isEmpty { add(message) }
                    message = []
                    remaining = 0
                    if banner == .newLoad {
                        log.warnings = []
                        log.truncated = false
                        index = [:]
                        otherCount = 0
                        warningLike = []
                    }
                    continue
                }
                if remaining > 0, let first = message.first, continues(first, with: text) {
                    message.append(text)
                    remaining -= 1
                    continue
                }
                if !message.isEmpty { add(message) }
                message = [text]
                indented = raw.first?.isWhitespace ?? false
                remaining = continuationLines(after: text)
            }
        }
        if !message.isEmpty { add(message) }
        return log
    }

    enum LoadBanner { case separator, newLoad }

    /// Warnings whose start is not a fixed format: a command's syntax error
    /// (built at run time), and those with a value first, found by later text
    /// (an expression or bind notice, a lock notice, the HLSL compiler's errors).
    static let engineWarningFragments = ["Syntax Error in `", " cannot be statically evaluated: ", " bound as input ",
        ": Potential deadlock scenario detected", ": error X", ": warning X"]

    /// Whether a message reads like one 3DMigoto writes as a warning: at the
    /// start of its line, with a kind Check Mods knows, or starting like one of
    /// its warning formats (`engineWarningPrefixes`). Its routine `info` and
    /// `debug` lines are mostly indented, and the rest start differently.
    static func readsLikeWarning(_ message: [String], indented: Bool, kind: ModEngineWarning.Kind) -> Bool {
        guard !indented, let first = message.first else { return false }
        if kind != .other { return true }
        return engineWarningPrefixes.contains { first.hasPrefix($0) }
            || engineWarningFragments.contains { first.contains($0) }
    }

    /// 3DMigoto's start and reload banners: a rule of dashes, " Reloading
    /// d3dx.ini...", "D3D11 DLL starting init - …" and status lines such as
    /// "> Reloaded config in 1.805s", the game and 3DMigoto paths after the
    /// start banner; also MacGacha's notes in a shortened export
    /// ("[MacGacha left out N bytes here]").
    static func loadBanner(_ line: String) -> LoadBanner? {
        if line.count >= 10, line.allSatisfy({ $0 == "-" || $0 == "=" }) { return .separator }
        if line.hasPrefix(">") || line.hasPrefix("[MacGacha ") || line.hasPrefix("Game path: ")
            || line.hasPrefix("3DMigoto path: ") { return .separator }
        let lowered = line.lowercased()
        if lowered.hasPrefix("reloading d3dx.ini") || lowered.contains("dll starting init") { return .newLoad }
        return nil
    }

    /// How many lines may follow a message's first line as part of it.
    static func continuationLines(after first: String) -> Int {
        let lowered = first.lowercased()
        if lowered.hasPrefix("possible mod conflict") { return 3 }
        if lowered.hasPrefix("syntax error in") { return 2 }
        if lowered.hasPrefix("duplicate section found") || lowered.hasPrefix("unrecognised entry")
            || lowered.hasPrefix("unrecognized entry") { return 1 }
        // Most other warnings name their section on one " - [section] @ [file]" line.
        return 1
    }

    /// Whether `line` is one of the lines 3DMigoto writes after `first`.
    static func continues(_ first: String, with line: String) -> Bool {
        let lowered = first.lowercased()
        if lowered.hasPrefix("possible mod conflict") {
            return line.hasPrefix("[") || line.lowercased().hasPrefix("if this is intentional")
        }
        if lowered.hasPrefix("syntax error in") {
            return line.hasPrefix("^") || line.hasPrefix("[") && line.contains("] @ [")
        }
        return line.hasPrefix("- [") || line.hasPrefix("-[") || line.hasPrefix("- \"")
    }

    /// One message from its lines: the text to show, its detail lines and
    /// the mods they name.
    static func engineWarning(_ lines: [String], modNames: [String: String]) -> ModEngineWarning {
        var text = lines[0]
        var details = Array(lines.dropFirst())
        if let caret = details.firstIndex(where: { $0.hasPrefix("^") }) {
            // "Syntax Error in `post` command: `$x = $y`" / "^ Unknown global variable: $y"
            text = details[caret].dropFirst().trimmingCharacters(in: .whitespaces)
            details.remove(at: caret)
            details.insert(lines[0], at: 0)
        }
        // The advice is replaced by MacGacha's own explanation of the group.
        details.removeAll { $0.lowercased().hasPrefix("if this is intentional") }
        details = details.map { withoutGarbledNamespace($0.hasPrefix("- ") ? String($0.dropFirst(2)) : $0) }
        var names: [String] = []
        for line in lines {
            if let name = modFolder(in: line).flatMap({ modNames[$0] }), !names.contains(name) { names.append(name) }
        }
        return ModEngineWarning(text: text, details: details, modNames: names, kind: kind(of: text))
    }

    /// 3DMigoto names the file of a global section such as `[Present]` from
    /// memory it no longer owns (`[Present] @ [嚰梟]`, `[Present] @ [淌p]`).
    /// A "file" of one to three characters, with no path separator or dot, at
    /// least one of them not printable ASCII, is that garbage, and is left out.
    static func withoutGarbledNamespace(_ line: String) -> String {
        guard line.hasSuffix("]"), let at = line.range(of: " @ [", options: .backwards) else { return line }
        let name = line[at.upperBound..<line.index(before: line.endIndex)]
        guard (1...3).contains(name.count), !name.contains(where: { "\\/.".contains($0) }),
              name.contains(where: { character in
                  guard let value = character.asciiValue else { return true }
                  return value < 0x20 || value == 0x7F
              })
        else { return line }
        return String(line[..<at.lowerBound])
    }

    /// 3DMigoto names only the file of a resource it could not load, and when
    /// the INI's folder doesn't have it, the path it tried last is beside its
    /// own DLL (`C:\windows\system32\.\Hat\a.buf`). Such a line goes to the
    /// mods whose INIs name a missing file that path ends with.
    static func attributeMissingFiles(in log: inout ModEngineLog, mods: [ModSessionReport.Mod]) {
        let missing = mods.map { mod in
            (name: mod.name, files: mod.missingFiles.compactMap { entry -> String? in
                guard let separator = entry.range(of: ": ") else { return nil }
                let file = normalizedResourcePath(String(entry[separator.upperBound...])
                    .trimmingCharacters(in: .whitespaces))
                return file.isEmpty || file.hasPrefix("..") ? nil : file
            })
        }
        for index in log.warnings.indices where log.warnings[index].modNames.isEmpty {
            guard let failedPath = failedResourcePath(log.warnings[index].text) else { continue }
            var names: [String] = []
            for mod in missing where !names.contains(mod.name)
                && mod.files.contains(where: { file in failedPath == file || failedPath.hasSuffix("\\" + file) }) {
                names.append(mod.name)
            }
            log.warnings[index].modNames = names
        }
    }

    /// 3DMigoto writes a section's namespace where it would write its file
    /// when the INI declares one (`[Present] @ [SwapLock]`). A message naming
    /// no mod goes to the mods whose INIs declare a namespace it names so.
    static func attributeNamespaces(in log: inout ModEngineLog, owners: [String: [String]]) {
        guard !owners.isEmpty else { return }
        for index in log.warnings.indices where log.warnings[index].modNames.isEmpty {
            let warning = log.warnings[index]
            var names: [String] = []
            for line in [warning.text] + warning.details {
                guard line.hasSuffix("]"), let at = line.range(of: " @ [", options: .backwards) else { continue }
                let namespace = line[at.upperBound..<line.index(before: line.endIndex)]
                    .trimmingCharacters(in: .whitespaces).lowercased()
                for name in owners[namespace] ?? [] where !names.contains(name) { names.append(name) }
            }
            log.warnings[index].modNames = names
        }
    }

    /// The path in "Failed to load custom texture resource <path>: <code>",
    /// normalised as `normalizedResourcePath` does.
    static func failedResourcePath(_ text: String) -> String? {
        guard text.lowercased().hasPrefix("failed to load custom"),
              let start = text.range(of: " resource "),
              let end = text.range(of: ": ", options: .backwards),
              start.upperBound < end.lowerBound
        else { return nil }
        return normalizedResourcePath(String(text[start.upperBound..<end.lowerBound]))
    }

    /// Lowercased, with backslashes, no `.\` steps and no leading `.\`.
    static func normalizedResourcePath(_ path: String) -> String {
        var normalized = path.lowercased().replacingOccurrences(of: "/", with: "\\")
        while normalized.contains("\\.\\") {
            normalized = normalized.replacingOccurrences(of: "\\.\\", with: "\\")
        }
        while normalized.hasPrefix(".\\") { normalized.removeFirst(2) }
        return normalized
    }

    /// The mod folder after "mods\" in a 3DMigoto path, lowercased.
    static func modFolder(in line: String) -> String? {
        let lowered = line.lowercased()
        guard let range = lowered.range(of: "mods\\") else { return nil }
        let rest = lowered[range.upperBound...]
        let folder = rest.prefix { $0 != "\\" && $0 != "]" && $0 != " " }
        return folder.isEmpty ? nil : String(folder)
    }

    /// A bare `key=value` line: how 3DMigoto echoes each INI setting it parses
    /// at `log_level=info`. A message names its problem before any `=`
    /// ("Unrecognised entry: a=b") or has spaces in what comes before it.
    static func isSettingEcho(_ line: String) -> Bool {
        guard let equals = line.firstIndex(of: "=") else { return false }
        let key = line[..<equals].trimmingCharacters(in: .whitespaces)
        return !key.isEmpty && key.allSatisfy { $0.isLetter || $0.isNumber || "_-$\\.[]".contains($0) }
    }

    static func kind(of line: String) -> ModEngineWarning.Kind {
        // An INI setting echoed at Detailed (`match_priority=11`) names no problem.
        if isSettingEcho(line) { return .other }
        let lowered = line.lowercased()
        if lowered.contains("failed to substantiate") || lowered.hasPrefix("failed to load custom") { return .resourceFailed }
        if lowered.contains("duplicate section") || lowered.contains("unrecognised entry")
            || lowered.contains("unrecognized entry") || lowered.contains("syntax error")
            || lowered.contains("missing \"if\"") || lowered.contains("missing \"endif\"")
            || lowered.contains("command not terminated") || lowered.hasPrefix("scope unbalanced") { return .notUnderstood }
        if lowered.contains("match_priority") || lowered.contains("duplicate") { return .conflict }
        if lowered.contains("unknown global variable") || lowered.contains("unknown variable")
            || lowered.contains("not found") { return .missingReference }
        return .other
    }

    /// Sizes for the XXMI part of the Storage view. A size that cannot be
    /// read is nil; nothing is changed.
    public func storageUsage() async throws -> ModStorageUsage {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                var usage = ModStorageUsage()
                if let state = try? Self.loadState(layout: layout, fs: fs),
                    let library = try? Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps) {
                    usage.library = try? library.allocatedBytes()
                }
                // Star Rail's folders also hold the other games' folders.
                let others = ModSupportProfile.all.filter { $0 != layout.profile }.map(\.gameID)
                func measure(_ path: SafeRelativePath) -> Int64? {
                    guard (try? fs.itemType(at: path)) == .directory else { return 0 }
                    let excluded = layout.profile == .starRail
                        ? Set(others.compactMap { try? SafeRelativePath(path.description + "/" + $0) }) : []
                    return try? fs.allocatedBytes(at: path, excluding: excluded)
                }
                usage.packages = measure(layout.versionsRootPath)
                usage.shaderCache = measure(layout.shaderCachePath)
                if let sessions = measure(layout.sessionsRootPath), let staging = measure(layout.stagingRootRelativePath) {
                    usage.sessions = sessions + staging
                }
                return usage
            }
        }
    }
}
