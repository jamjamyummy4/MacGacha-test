// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// Counts from rescanning the library for folders placed there outside the app.
public struct ModLibraryRefreshResult: Sendable, Equatable {
    public let added: Int
    public let removed: Int
    public let updated: Int
    /// Folder names that were left untouched because they are not safe mods.
    public let rejected: [String]
    public let changed: Bool
    /// "Folder/path" of program files in library folders. They stay on disk
    /// but are never copied into a launch.
    public let skippedFiles: [String]

    public init(added: Int, removed: Int, updated: Int, rejected: [String], changed: Bool,
        skippedFiles: [String] = []) {
        self.added = added; self.removed = removed; self.updated = updated
        self.rejected = rejected; self.changed = changed
        self.skippedFiles = skippedFiles
    }
}

/// A finished mod import.
public struct ModImportResult: Sendable, Equatable {
    public let name: String
    /// Program files (.exe, .dll and the like) that were left out. Mods can't
    /// contain programs, so these are never copied anywhere.
    public let skippedFiles: [String]

    public init(name: String, skippedFiles: [String] = []) {
        self.name = name
        self.skippedFiles = skippedFiles
    }
}

/// Result of copying SRMI's persistent user file out of a finished launch.
public enum ModUserSettingsOutcome: Sendable, Equatable {
    case stored
    case unchanged
    case superseded
    case notPrepared
    /// The session directory is already gone: an earlier finish harvested and
    /// reclaimed it, so repeating finish after a failed checkpoint is safe.
    case alreadyFinished
}

/// Result of reclaiming launch sessions no journal, live session or recovery
/// still references.
public struct ModSessionSweepReport: Sendable, Equatable {
    public let reclaimed: Int
    public let failed: Int
    public init(reclaimed: Int, failed: Int) { self.reclaimed = reclaimed; self.failed = failed }
}

/// Result of publishing the enabled library into a running launch session.
public struct ModLiveApplyResult: Sendable, Equatable {
    public let enabledMods: Int
    public init(enabledMods: Int) { self.enabledMods = enabledMods }
}

public struct ManagedMod: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let enabled: Bool
    public let fileCount: Int
    /// The library folder starts with "DISABLED", so 3DMigoto would skip it.
    /// Such a mod stays off until the folder is renamed.
    public var disabledByName: Bool { isDisabledByName(folderPath) }
    /// "Name", or "Folder/Name" inside one of the library's mod folders.
    public let folderPath: String
    /// The library mod folder the mod is in (a character's, say), or nil
    /// when it is unsorted, directly in the library.
    public var group: String? { modGroup(folderPath) }
    /// The mod's own folder name.
    public var folderName: String { modFolderName(folderPath) }
    /// When the mod's folder was added to the library (Finder's Date Added,
    /// falling back to its creation date), or nil when it cannot be read.
    public let addedAt: Date?
    /// The archive or folder it was imported from, with any wrapper folders
    /// (" / " between them); nil for mods found in the library.
    public let origin: String?

    public init(id: String, name: String, enabled: Bool, fileCount: Int, folderPath: String? = nil, addedAt: Date? = nil,
        origin: String? = nil) {
        self.origin = origin
        self.id = id
        self.name = name
        self.enabled = enabled
        self.fileCount = fileCount
        self.folderPath = folderPath ?? id
        self.addedAt = addedAt
    }
}

public struct ModSupportSnapshot: Sendable, Equatable {
    public let installedVersion: String?
    public let injectionEnabled: Bool
    public let riskAcknowledged: Bool
    public let mods: [ManagedMod]
    /// The library the store currently reads. It can be a custom location the
    /// user picked, including one whose volume is temporarily unavailable.
    public let modsDirectory: URL?
    /// Folders removed from MacGacha but kept on disk; refresh skips them.
    public let ignoredFolders: [String]
    /// The library's mod folders (usually one per character), sorted; empty
    /// ones included.
    public let folders: [String]
    /// The per-game d3dx.ini settings MacGacha may change.
    public var d3dxSettings = ModD3DXSettings()

    public var isInstalled: Bool { installedVersion != nil }

    public init(installedVersion: String?, injectionEnabled: Bool, riskAcknowledged: Bool, mods: [ManagedMod],
        modsDirectory: URL? = nil, ignoredFolders: [String] = [], folders: [String] = []) {
        self.ignoredFolders = ignoredFolders
        self.folders = folders
        self.installedVersion = installedVersion
        self.injectionEnabled = injectionEnabled
        self.riskAcknowledged = riskAcknowledged
        self.mods = mods
        self.modsDirectory = modsDirectory
    }
}

/// Immutable paths for one launch. Everything the hook needs is inside the
/// session directory, so package updates and mod edits cannot mutate it.
public struct PreparedModLaunch: Sendable, Equatable {
    public let runnerURL: URL
    public let injectorURL: URL
    public let payloadURL: URL
    public let sessionDirectory: URL
    /// The route the snapshot was configured for. Its `d3dx.ini` differs per mode.
    public let loadingMode: ModLoadingMode

    public init(runnerURL: URL, injectorURL: URL, payloadURL: URL, sessionDirectory: URL,
        loadingMode: ModLoadingMode = .hookRunner) {
        self.runnerURL = runnerURL
        self.injectorURL = injectorURL
        self.payloadURL = payloadURL
        self.sessionDirectory = sessionDirectory
        self.loadingMode = loadingMode
    }
}
