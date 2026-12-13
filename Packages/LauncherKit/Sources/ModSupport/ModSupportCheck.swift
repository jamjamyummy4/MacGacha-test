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
        /// "Failed to substantiate custom …": usually an empty buffer the mod shipped.
        case resourceFailed
        /// The mod refers to a variable or command list defined somewhere that isn't loaded.
        case missingReference
        /// Two sections match the same thing (duplicate hash / match_priority).
        case conflict
        case other
    }

    public var text: String
    public var count: Int
    /// The library mod the line names, when it names one.
    public var modName: String?
    public var kind: Kind
    public var id: String { text }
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

    /// The last part of the log (it can be large at higher log levels), one
    /// entry per distinct line, attributed to a mod when the line names one.
    static func readEngineLog(_ url: URL, modNames: [String: String]) -> ModEngineLog? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(maximumEngineLogBytes) ? size - UInt64(maximumEngineLogBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil,
            let data = try? handle.read(upToCount: maximumEngineLogBytes) else { return nil }
        let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        var log = ModEngineLog(url: url, date: date, warnings: [])
        var index: [String: Int] = [:]
        var lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        if start > 0, !lines.isEmpty { lines.removeFirst() } // a partial first line
        for raw in lines {
            let text = raw.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if let position = index[text] {
                log.warnings[position].count += 1
                continue
            }
            guard log.warnings.count < maximumEngineWarnings else { log.truncated = true; continue }
            index[text] = log.warnings.count
            log.warnings.append(ModEngineWarning(text: text, count: 1,
                modName: modFolder(in: text).flatMap { modNames[$0] }, kind: kind(of: text)))
        }
        return log
    }

    /// The mod folder after "mods\" in a 3DMigoto path, lowercased.
    static func modFolder(in line: String) -> String? {
        let lowered = line.lowercased()
        guard let range = lowered.range(of: "mods\\") else { return nil }
        let rest = lowered[range.upperBound...]
        let folder = rest.prefix { $0 != "\\" && $0 != "]" && $0 != " " }
        return folder.isEmpty ? nil : String(folder)
    }

    static func kind(of line: String) -> ModEngineWarning.Kind {
        let lowered = line.lowercased()
        if lowered.contains("failed to substantiate") { return .resourceFailed }
        if lowered.contains("match_priority") || lowered.contains("duplicate") { return .conflict }
        if lowered.contains("unknown global variable") || lowered.contains("unrecognised entry")
            || lowered.contains("unrecognized entry") || lowered.contains("not found") { return .missingReference }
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
