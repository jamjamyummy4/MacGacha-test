// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// SRMI writes persistent variables (including mod toggle state and hunting
/// settings) beside `d3dx.ini` — `payload/d3dx_user.ini` in our snapshot. The
/// snapshot must stay immutable, so the app seeds it from this durable store and
/// harvests it back only after LaunchManager has verified the session ended.
private struct StoredUserConfig: Codable, Equatable {
    var schemaVersion = 1
    var revision = 0
    var data: Data?

    func validate() throws {
        guard schemaVersion == 1, revision >= 0 else {
            throw LauncherError.journalCorrupt("mod support user settings are invalid")
        }
        guard (data?.count ?? 0) <= ModSupportConstants.maximumSRMIUserConfigBytes else {
            throw LauncherError.journalCorrupt("mod support user settings are too large")
        }
    }
}

/// What importing a d3dx_user.ini did.
public struct ModUserSettingsImportResult: Sendable, Equatable {
    /// Saved variables in the imported file.
    public let variables: Int
    /// Mod folder names in the file that match no mod in the library. Their
    /// settings are kept and apply if a mod with that folder name is added.
    public let unmatchedFolders: [String]
}

/// One backed-up version of a game's saved mod settings.
public struct ModUserSettingsBackup: Sendable, Equatable, Identifiable {
    public var id: Int { revision }
    public let revision: Int
    /// Size of the saved `d3dx_user.ini` in bytes.
    public let size: Int
    /// When this version was put aside (replaced by a newer one); nil if unknown.
    public var date: Date?
}

private struct SessionUserConfigMarker: Codable, Equatable {
    var schemaVersion = 1
    var baselineRevision = 0
    var payloadDirectory: String?

    func validate() throws {
        guard schemaVersion == 1, baselineRevision >= 0 else {
            throw LauncherError.journalCorrupt("mod support session marker is invalid")
        }
        if let payloadDirectory {
            let path = try SafeRelativePath(payloadDirectory)
            guard path.description == payloadDirectory else {
                throw LauncherError.journalCorrupt("mod support session marker is invalid")
            }
        }
    }
}

extension ModSupportStore {
    private static let userConfigName = "d3dx_user.ini"

    private static func loadStoredUserConfig(layout: ModSupportLayout,
        fs: ContainedFileSystem) throws -> StoredUserConfig {
        guard let type = try fs.itemType(at: layout.userConfigPath) else { return StoredUserConfig() }
        guard type == .regularFile else { throw LauncherError.unsafePath(layout.userConfigPath.description) }
        do {
            let data = try fs.readFile(at: layout.userConfigPath,
                maxBytes: ModSupportConstants.maximumSRMIUserConfigEncodedBytes)
            let stored = try JSONDecoder().decode(StoredUserConfig.self, from: data)
            try stored.validate()
            return stored
        } catch LauncherError.cancelled {
            throw LauncherError.cancelled
        } catch let error as LauncherError {
            throw error
        } catch {
            throw LauncherError.journalCorrupt("mod support user settings are invalid")
        }
    }

    private static func saveStoredUserConfig(_ stored: StoredUserConfig, layout: ModSupportLayout,
        fs: ContainedFileSystem) throws {
        try stored.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(stored)
        guard data.count <= ModSupportConstants.maximumSRMIUserConfigEncodedBytes else {
            throw LauncherError.io("mod support user settings exceed their size limit")
        }
        try fs.createDirectory(at: layout.userDirectoryPath)
        // Keep the version being replaced so a bad session can be undone.
        if let previous = try? loadStoredUserConfig(layout: layout, fs: fs), previous.data != nil,
            previous.revision != stored.revision {
            try? saveUserConfigBackup(previous, layout: layout, fs: fs)
        }
        try writeAtomicallyReconciled(data, to: layout.userConfigPath, fs: fs)
    }

    static let maximumUserConfigBackups = 10
    private static let backupPrefix = "d3dx-user."
    private static let backupSuffix = ".json"

    private static func userConfigBackupPath(_ revision: Int, layout: ModSupportLayout) -> SafeRelativePath {
        try! SafeRelativePath("\(layout.userDirectoryPath.description)/history/\(backupPrefix)\(revision)\(backupSuffix)")
    }

    private static func saveUserConfigBackup(_ stored: StoredUserConfig, layout: ModSupportLayout,
        fs: ContainedFileSystem) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try fs.createDirectory(at: SafeRelativePath(layout.userDirectoryPath.description + "/history"))
        try fs.writeAtomically(try encoder.encode(stored), to: userConfigBackupPath(stored.revision, layout: layout))
        let revisions = try userConfigBackupRevisions(layout: layout, fs: fs)
        for revision in revisions.dropLast(maximumUserConfigBackups) {
            try? fs.removeFile(at: userConfigBackupPath(revision, layout: layout))
        }
    }

    /// Backed-up revisions, oldest first.
    static func userConfigBackupRevisions(layout: ModSupportLayout, fs: ContainedFileSystem) throws -> [Int] {
        let history = try SafeRelativePath(layout.userDirectoryPath.description + "/history")
        guard try fs.itemType(at: history) == .directory else { return [] }
        return try fs.contentsOfDirectory(at: history).compactMap { path -> Int? in
            guard let name = path.components.last, name.hasPrefix(backupPrefix), name.hasSuffix(backupSuffix) else {
                return nil
            }
            return Int(name.dropFirst(backupPrefix.count).dropLast(backupSuffix.count))
        }.sorted()
    }

    /// Makes a backed-up revision current again, as a new revision. The
    /// version it replaces is backed up in turn, so a restore can be undone.
    static func restoreUserConfig(revision: Int, layout: ModSupportLayout, fs: ContainedFileSystem) throws {
        let path = userConfigBackupPath(revision, layout: layout)
        guard try fs.itemType(at: path) == .regularFile else {
            throw LauncherError.io("That saved mod settings version no longer exists")
        }
        let data = try fs.readFile(at: path, maxBytes: ModSupportConstants.maximumSRMIUserConfigEncodedBytes)
        let backup: StoredUserConfig
        do {
            backup = try JSONDecoder().decode(StoredUserConfig.self, from: data)
            try backup.validate()
        } catch {
            throw LauncherError.journalCorrupt("the saved mod settings backup is invalid")
        }
        let current = try loadStoredUserConfig(layout: layout, fs: fs)
        try saveStoredUserConfig(StoredUserConfig(revision: current.revision + 1, data: backup.data),
            layout: layout, fs: fs)
    }

    /// Size in bytes of each backed-up revision's settings, newest first.
    static func userConfigBackups(layout: ModSupportLayout, fs: ContainedFileSystem) throws -> [ModUserSettingsBackup] {
        try userConfigBackupRevisions(layout: layout, fs: fs).reversed().compactMap { revision in
            let path = userConfigBackupPath(revision, layout: layout)
            guard let data = try? fs.readFile(at: path, maxBytes: ModSupportConstants.maximumSRMIUserConfigEncodedBytes),
                let stored = try? JSONDecoder().decode(StoredUserConfig.self, from: data) else { return nil }
            let stamp = (try? fs.entryStamp(at: path)) ?? nil
            return ModUserSettingsBackup(revision: revision, size: stored.data?.count ?? 0,
                date: stamp.map { Date(timeIntervalSince1970: TimeInterval($0.mtimeSeconds)) })
        }
    }

    /// Lays a d3dx_user.ini from elsewhere (for example the Windows XXMI
    /// Launcher) over the saved settings, as a new revision: its values win,
    /// saved values it does not mention stay, and the previous version is
    /// backed up so the import can be undone.
    static func importUserConfig(from url: URL, layout: ModSupportLayout,
        fs: ContainedFileSystem) throws -> ModUserSettingsImportResult {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.lastPathComponent.isEmpty else {
            throw LauncherError.io("Choose a d3dx_user.ini file")
        }
        let sourceFS = try ContainedFileSystem(root: url.deletingLastPathComponent())
        let name = try SafeRelativePath(url.lastPathComponent)
        guard try sourceFS.itemType(at: name) == .regularFile else {
            throw LauncherError.io("Choose a d3dx_user.ini file")
        }
        let data = try sourceFS.readFile(at: name, maxBytes: ModSupportConstants.maximumSRMIUserConfigBytes)
        guard !data.contains(0) else { throw LauncherError.io("This is not a d3dx_user.ini file") }
        let state = try loadState(layout: layout, fs: fs)
        var ids: [String: String] = [:]
        for mod in state.mods {
            for alias in [mod.id, mod.folderPath, nameWithoutDisabledPrefix(mod.folderPath), mod.name] {
                let key = foldedName(alias)
                if ids[key] == nil { ids[key] = mod.id.lowercased() }
            }
        }
        let translated = ModUserConfigMerge.translatingModFolders(data) { ids[foldedName($0)] }
        guard translated.variables > 0 else { throw LauncherError.io("This is not a d3dx_user.ini file") }
        let stored = try loadStoredUserConfig(layout: layout, fs: fs)
        let merged = ModUserConfigMerge.overlay(base: stored.data, top: translated.data)
        guard merged.count <= ModSupportConstants.maximumSRMIUserConfigBytes else {
            throw LauncherError.fileTooLarge(path: "d3dx_user.ini",
                limit: ModSupportConstants.maximumSRMIUserConfigBytes)
        }
        if merged != stored.data {
            try saveStoredUserConfig(StoredUserConfig(revision: stored.revision + 1, data: merged),
                layout: layout, fs: fs)
        }
        return ModUserSettingsImportResult(variables: translated.variables,
            unmatchedFolders: translated.unmatched)
    }

    /// The saved d3dx_user.ini, or nil before the first session.
    static func savedUserConfig(layout: ModSupportLayout, fs: ContainedFileSystem) throws -> Data? {
        try loadStoredUserConfig(layout: layout, fs: fs).data
    }

    /// Replaces the saved settings as a new revision; the version it
    /// replaces is backed up, so Saved Settings history can bring it back.
    static func replaceUserConfig(_ data: Data, layout: ModSupportLayout, fs: ContainedFileSystem) throws {
        let stored = try loadStoredUserConfig(layout: layout, fs: fs)
        guard data != stored.data else { return }
        guard data.count <= ModSupportConstants.maximumSRMIUserConfigBytes else {
            throw LauncherError.fileTooLarge(path: "d3dx_user.ini",
                limit: ModSupportConstants.maximumSRMIUserConfigBytes)
        }
        try saveStoredUserConfig(StoredUserConfig(revision: stored.revision + 1, data: data), layout: layout, fs: fs)
    }

    static let maximumKnownNamespaces = 20_000

    static func namespaceOwnersPath(_ layout: ModSupportLayout) -> SafeRelativePath {
        try! SafeRelativePath(layout.userDirectoryPath.description + "/mod-namespaces.json")
    }

    /// Namespace → mod ID of every mod a session has loaded, so the saved
    /// settings of a namespaced mod stay attributed while it is switched off.
    /// The current report wins over what was recorded before.
    static func namespaceOwners(report: ModSessionReport?, layout: ModSupportLayout,
        fs: ContainedFileSystem) -> [String: String] {
        let path = namespaceOwnersPath(layout)
        var owners: [String: String] = [:]
        if (try? fs.itemType(at: path)) == .regularFile,
            let data = try? fs.readFile(at: path, maxBytes: ModSupportConstants.maximumSRMIUserConfigEncodedBytes),
            let known = try? JSONDecoder().decode([String: String].self, from: data) {
            owners = known
        }
        return owners.merging(ModUserConfigMerge.namespaceOwners(report)) { _, current in current }
    }

    /// Adds the report's namespaces to the recorded ones. Best effort.
    static func recordNamespaceOwners(_ report: ModSessionReport, layout: ModSupportLayout,
        fs: ContainedFileSystem) {
        let current = ModUserConfigMerge.namespaceOwners(report)
        guard !current.isEmpty else { return }
        let owners = namespaceOwners(report: report, layout: layout, fs: fs)
        guard owners.count <= maximumKnownNamespaces else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(owners),
            data.count <= ModSupportConstants.maximumSRMIUserConfigEncodedBytes else { return }
        try? fs.createDirectory(at: layout.userDirectoryPath)
        try? fs.writeAtomically(data, to: namespaceOwnersPath(layout))
    }

    static func lastSessionReportPath(_ layout: ModSupportLayout) -> SafeRelativePath {
        try! SafeRelativePath(layout.userDirectoryPath.description + "/last-session-report.json")
    }

    private static func sessionUserConfigPath(_ sessionName: String, layout: ModSupportLayout,
        payloadDirectory: SafeRelativePath?) -> SafeRelativePath {
        let prefix = payloadDirectory.map { $0.description + "/" } ?? ""
        return try! SafeRelativePath("\(layout.sessionPath(sessionName).description)/\(prefix)\(userConfigName)")
    }

    /// Adds the durable user file and a baseline marker to a fresh session.
    /// Failing to seed is a launch failure, not a silent loss of preferences.
    /// Only the saved variables of mods this session loads are seeded; see
    /// ModUserConfigMerge.
    static func seedUserConfig(fs: ContainedFileSystem, layout: ModSupportLayout, sessionName: String,
        payloadDirectory: SafeRelativePath?, report: ModSessionReport? = nil) throws {
        let stored = try loadStoredUserConfig(layout: layout, fs: fs)
        if let report { recordNamespaceOwners(report, layout: layout, fs: fs) }
        if var data = stored.data {
            if let report {
                data = ModUserConfigMerge.seed(data, loaded: Set(report.mods.map { $0.id.lowercased() }),
                    namespaceOwners: namespaceOwners(report: report, layout: layout, fs: fs))
            }
            let path = sessionUserConfigPath(sessionName, layout: layout, payloadDirectory: payloadDirectory)
            try fs.writeAtomically(data, to: path)
        }
        let marker = SessionUserConfigMarker(baselineRevision: stored.revision,
            payloadDirectory: payloadDirectory?.description)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(marker)
        guard data.count <= ModSupportConstants.maximumSRMIUserConfigEncodedBytes else {
            throw LauncherError.io("mod support session marker exceeds its size limit")
        }
        try fs.writeAtomically(data, to: layout.sessionMarkerPath(sessionName))
    }

    private static func sessionName(for url: URL, layout: ModSupportLayout) throws -> String {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0),
            url.host == nil || url.host == "" || url.host == "localhost" else {
            throw LauncherError.unsafePath(url.absoluteString)
        }
        let base = layout.sessions.standardizedFileURL.path
        let directory = url.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard directory.hasPrefix(prefix) else { throw LauncherError.unsafePath(directory) }
        let name = String(directory.dropFirst(prefix.count))
        guard !name.isEmpty, !name.contains("/") else { throw LauncherError.unsafePath(directory) }
        _ = try SafeIdentifier(name)
        // Sessions are always canonical UUIDs. This also keeps the Star Rail
        // store away from `Sessions/zzz`, which belongs to another profile.
        guard isCanonicalSessionName(name) else { throw LauncherError.unsafePath(directory) }
        return name
    }

    static func isCanonicalSessionName(_ name: String) -> Bool {
        UUID(uuidString: name)?.uuidString == name
    }

    static func canonicalSessionName(for url: URL, layout: ModSupportLayout) throws -> String {
        try sessionName(for: url, layout: layout)
    }

    private static func loadSessionMarker(_ name: String, layout: ModSupportLayout,
        fs: ContainedFileSystem) throws -> SessionUserConfigMarker? {
        let markerPath = layout.sessionMarkerPath(name)
        guard let markerType = try fs.itemType(at: markerPath) else { return nil }
        guard markerType == .regularFile else { throw LauncherError.unsafePath(markerPath.description) }
        do {
            let data = try fs.readFile(at: markerPath, maxBytes: ModSupportConstants.maximumSRMIUserConfigEncodedBytes)
            let marker = try JSONDecoder().decode(SessionUserConfigMarker.self, from: data)
            try marker.validate()
            return marker
        } catch LauncherError.cancelled {
            throw LauncherError.cancelled
        } catch let error as LauncherError {
            throw error
        } catch {
            throw LauncherError.journalCorrupt("mod support session marker is invalid")
        }
    }

    /// The payload directory recorded by an active, not yet finished session.
    /// A missing marker means the session was finished or never prepared.
    static func activeSessionPayload(_ name: String, layout: ModSupportLayout,
        fs: ContainedFileSystem) throws -> SafeRelativePath?? {
        guard let marker = try loadSessionMarker(name, layout: layout, fs: fs) else { return nil }
        return .some(try marker.payloadDirectory.map { value -> SafeRelativePath in
            let path = try SafeRelativePath(value)
            guard path.description == value else {
                throw LauncherError.journalCorrupt("mod support session marker is invalid")
            }
            return path
        })
    }

    /// Harvests the user file; the caller reclaims the directory afterwards
    /// unless the result is `.alreadyFinished`. A failed save throws and keeps
    /// the session and its marker for a later retry.
    static func finishLaunch(sessionDirectory: URL, layout: ModSupportLayout,
        fileOps: any FileOps) throws -> ModUserSettingsOutcome {
        let name = try sessionName(for: sessionDirectory, layout: layout)
        let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
        let sessionPath = layout.sessionPath(name)
        guard let sessionType = try fs.itemType(at: sessionPath) else { return .alreadyFinished }
        guard sessionType == .directory else {
            throw LauncherError.unsafePath(sessionDirectory.path)
        }
        let markerPath = layout.sessionMarkerPath(name)
        guard let marker = try loadSessionMarker(name, layout: layout, fs: fs) else { return .notPrepared }
        let report = ModSupportSessionCompat.read(sessionPath: sessionPath, fs: fs)
        if let key = report?.shaderCacheKey, loadD3DXSettings(layout: layout, fs: fs).shaderCache,
            let cache = try? SafeRelativePath(sessionPath.description + "/"
                + (marker.payloadDirectory.map { $0 + "/" } ?? "") + "ShaderCache") {
            ModShaderCache.harvest(key: key, from: cache, layout: layout, fs: fs)
            if let payloadRoot = try? SafeRelativePath(sessionPath.description
                + (marker.payloadDirectory.map { "/" + $0 } ?? "")) {
                ModCompiledShaders.harvest(key: key, payloadRoot: payloadRoot,
                    modIDs: report?.mods.map(\.id) ?? [], layout: layout, fs: fs)
            }
        }
        let stored = try loadStoredUserConfig(layout: layout, fs: fs)
        guard stored.revision == marker.baselineRevision else { return .superseded }
        let payload = try marker.payloadDirectory.map { value -> SafeRelativePath in
            let path = try SafeRelativePath(value)
            guard path.description == value else {
                throw LauncherError.journalCorrupt("mod support session marker is invalid")
            }
            return path
        }
        let configPath = sessionUserConfigPath(name, layout: layout, payloadDirectory: payload)
        let data: Data?
        if let type = try fs.itemType(at: configPath) {
            guard type == .regularFile else { throw LauncherError.unsafePath(configPath.description) }
            data = try fs.readFile(at: configPath,
                maxBytes: ModSupportConstants.maximumSRMIUserConfigBytes)
        } else {
            data = nil
        }
        // Mods in the session's Mods folder were loaded (live-applied ones
        // included); the stored settings of every other mod are kept.
        if let report {
            try? fs.createDirectory(at: layout.userDirectoryPath)
            if let encoded = try? JSONEncoder().encode(report) {
                try? fs.writeAtomically(encoded, to: lastSessionReportPath(layout))
            }
        }
        let modsPath = try SafeRelativePath(sessionPath.description + "/"
            + (payload.map { $0.description + "/" } ?? "") + "Mods")
        var loaded = Set(report?.mods.map { $0.id.lowercased() } ?? [])
        if (try? fs.itemType(at: modsPath)) == .directory,
            let names = try? fs.contentsOfDirectory(at: modsPath) {
            loaded = Set(names.compactMap { $0.components.last?.lowercased() })
        }
        var merged = ModUserConfigMerge.merged(stored: stored.data, harvested: data, loaded: loaded,
            namespaceOwners: namespaceOwners(report: report, layout: layout, fs: fs))
        // Never fail a finish over the kept extras: fall back to the saved file.
        if (merged?.count ?? 0) > ModSupportConstants.maximumSRMIUserConfigBytes { merged = data ?? stored.data }
        if merged == stored.data {
            try? fs.removeFile(at: markerPath)
            return .unchanged
        }
        try saveStoredUserConfig(StoredUserConfig(revision: stored.revision + 1, data: merged),
            layout: layout, fs: fs)
        try? fs.removeFile(at: markerPath)
        return .stored
    }
}
