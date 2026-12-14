// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

enum ModSupportConstants {
    /// An empty file that makes a top-level library folder a folder of mods
    /// (a character's, say) instead of one mod.
    static let modFolderMarker = ".macgacha-folder"
    static let runtimeBundleID = "d3dmetal-wine11.20-gptk4.0b3"
    /// MacGacha's own Wine builds with DXMT, on which mods load experimentally:
    /// 3DMigoto is set up as on D3DMetal, with DXMT's d3d11.dll as its
    /// `proxy_d3d11` backend. DXMT is open source and follows Windows D3D11
    /// behaviour (other Mac launchers use it for every modded launch), so the
    /// D3DMetal-only fixes are harmless there; the launch copies of mods also
    /// get the DXMT-only edits in ModSupportDXMTCompat. Keep in step with
    /// `LaunchInjection.experimentalRuntimeBundleIDs`.
    static let experimentalRuntimeBundleIDs: Set<String> = [
        "dxmt-wine11.22mg1.1-dxmt0.80",
        "dxmt-wine11.22mg1.0-dxmt0.80",
        "dxmt-wine11.20mg1.0-dxmt0.80",
    ]

    /// The runtimes a launch may inject on.
    static func isSupportedRuntime(_ id: String) -> Bool {
        id == runtimeBundleID || experimentalRuntimeBundleIDs.contains(id)
    }

    /// Packages name the runtimes they were validated on. One validated on the
    /// verified D3DMetal bundle also runs on the experimental DXMT ones: the
    /// package's files are the same and only the backend behind 3DMigoto changes.
    static func package(supporting declared: [String], allows runtime: String) -> Bool {
        if declared.contains(runtime) { return true }
        return experimentalRuntimeBundleIDs.contains(runtime) && declared.contains(runtimeBundleID)
    }
    /// The running app's CFBundleVersion, compared with a package's minimumAppBuild.
    static let runningAppBuild: Int? = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap { Int($0) }
    static let maximumStateBytes = 1 << 20
    static let maximumSettingsTextBytes = 64 << 10
    static let maximumSRMIUserConfigBytes = 1 << 20
    static let maximumSRMIUserConfigEncodedBytes = 2 << 20
    static let maximumModFiles = 50_000
    static let maximumModBytes: Int64 = 2 << 30
    static let maximumModDepth = 64
}

struct ModSupportLayout: Sendable {
    let root: URL
    let profile: ModSupportProfile
    let xxmiRoot: URL
    let versions: URL
    let gameRoot: URL
    let modsDirectory: URL
    let packages: URL
    let sessions: URL
    let staging: URL
    private let versionsPath: String
    private let gamePath: String
    private let sessionsPath: String
    private let stagingRootPath: String

    init(paths: AppPaths, profile: ModSupportProfile = .starRail) {
        root = paths.root
        self.profile = profile
        xxmiRoot = paths.root.appendingPathComponent("XXMI", isDirectory: true)
        versionsPath = Self.versionsPath(for: profile)
        gamePath = "XXMI/Games/\(profile.gameID)"
        sessionsPath = Self.sessionsPath(for: profile)
        stagingRootPath = Self.stagingRootPath(for: profile)
        versions = paths.root.appendingPathComponent(versionsPath, isDirectory: true)
        gameRoot = paths.root.appendingPathComponent(gamePath, isDirectory: true)
        modsDirectory = gameRoot.appendingPathComponent("Mods", isDirectory: true)
        packages = gameRoot.appendingPathComponent("Packages", isDirectory: true)
        sessions = paths.root.appendingPathComponent(sessionsPath, isDirectory: true)
        staging = paths.root.appendingPathComponent(stagingRootPath, isDirectory: true)
    }

    private static func versionsPath(for profile: ModSupportProfile) -> String {
        profile == .starRail ? "XXMI/Versions" : "XXMI/Versions/\(profile.gameID)"
    }

    private static func sessionsPath(for profile: ModSupportProfile) -> String {
        profile == .starRail ? "XXMI/Sessions" : "XXMI/Sessions/\(profile.gameID)"
    }

    private static func stagingRootPath(for profile: ModSupportProfile) -> String {
        profile == .starRail ? "XXMI/.staging" : "XXMI/.staging/\(profile.gameID)"
    }

    func ensureDirectories(_ fs: ContainedFileSystem, includeMods: Bool = true) throws {
        var paths = ["XXMI", "XXMI/Versions", versionsPath, "\(gamePath)/Packages",
            "\(gamePath)/User", "XXMI/Sessions", sessionsPath, "XXMI/.staging", stagingRootPath]
        if includeMods { paths.append("\(gamePath)/Mods") }
        for path in paths {
            try fs.createDirectory(at: SafeRelativePath(path))
        }
    }

    /// The managed default library, or the exact folder the user selected.
    func libraryDirectory(for state: ModSupportState) -> URL {
        guard let custom = state.modsDirectory else { return modsDirectory }
        return URL(fileURLWithPath: custom, isDirectory: true)
    }

    var statePath: SafeRelativePath { try! SafeRelativePath("\(gamePath)/state.json") }
    var userDirectoryPath: SafeRelativePath { try! SafeRelativePath("\(gamePath)/User") }
    /// Kept 3DMigoto shader cache; see ModShaderCache.
    var shaderCachePath: SafeRelativePath { try! SafeRelativePath("\(gamePath)/ShaderCache") }
    var userConfigPath: SafeRelativePath { try! SafeRelativePath("\(gamePath)/User/d3dx-user.json") }

    func packagePath(for version: String) -> SafeRelativePath {
        try! SafeRelativePath("\(versionsPath)/\(version)")
    }

    func manifestPath(for version: String) -> SafeRelativePath {
        try! SafeRelativePath("\(gamePath)/Packages/\(version).json")
    }

    func sessionPath(_ name: String) -> SafeRelativePath {
        try! SafeRelativePath("\(sessionsPath)/\(name)")
    }

    var sessionsRootPath: SafeRelativePath { try! SafeRelativePath(sessionsPath) }
    var versionsRootPath: SafeRelativePath { try! SafeRelativePath(versionsPath) }
    var stagingRootRelativePath: SafeRelativePath { try! SafeRelativePath(stagingRootPath) }

    func stagingPath(_ name: String) -> SafeRelativePath {
        try! SafeRelativePath("\(stagingRootPath)/\(name)")
    }

    func sessionMarkerPath(_ name: String) -> SafeRelativePath {
        try! SafeRelativePath("\(sessionsPath)/\(name)/.macgacha-session.json")
    }
}

struct ModSupportState: Codable, Sendable, Equatable {
    struct Mod: Codable, Sendable, Equatable {
        var id: String
        var name: String
        var enabled: Bool
        var fileCount: Int
        /// The folder inside the library: "Name", or "Folder/Name" for a mod
        /// inside one of the library's mod folders (`folders`). Imported mods
        /// use their stable ID; folders added in Finder keep their own name so
        /// a rescan does not rename or copy user data.
        var folder: String?

        /// What it was imported from: the archive or folder name and any
        /// folders that wrapped the mod (" / " between them). A hint for
        /// sorting only; nil for mods found in the library.
        var origin: String?

        var folderPath: String { folder ?? id }
        /// The mod's own folder name, without the mod folder it sits in.
        var folderName: String { modFolderName(folderPath) }
        /// The library mod folder the mod sits in, or nil at the top level.
        var group: String? { modGroup(folderPath) }
    }

    var schemaVersion = 1
    var activeVersion: String?
    var injectionEnabled = false
    var riskAcknowledged = false
    var mods: [Mod] = []
    /// An absolute custom library folder. Older state without this key keeps
    /// using the managed default under the app data root.
    var modsDirectory: String?
    /// Library folders the user removed from MacGacha but kept on disk. Refresh
    /// never adopts them again. nil decodes older state and is never written.
    var ignoredFolders: [String]?
    /// Top-level library folders that hold mods (one per character, say)
    /// rather than being one: each has a `ModSupportConstants.modFolderMarker`
    /// file. Mods directly in the library are "unsorted". nil when there are none.
    var folders: [String]?

    func isIgnored(_ folder: String) -> Bool {
        ignoredFolders?.contains { foldedName($0) == foldedName(folder) } ?? false
    }

    /// "Name" or "Folder/Name", each part a valid display name.
    static func isValidModPath(_ folder: String) -> Bool {
        guard let path = try? SafeRelativePath(folder), (1...2).contains(path.components.count),
            path.description == folder else { return false }
        return path.components.allSatisfy { validateDisplayName($0) == $0 }
    }

    /// The mod folder group a library path names, if any.
    func hasGroup(_ name: String) -> Bool {
        folders?.contains { foldedName($0) == foldedName(name) } ?? false
    }

    func validate() throws {
        guard schemaVersion == 1 else { throw LauncherError.journalCorrupt("unsupported mod support schema") }
        if let activeVersion { _ = try SafeIdentifier(activeVersion) }
        if let modsDirectory {
            guard modsDirectory.hasPrefix("/"), !modsDirectory.utf8.contains(0),
                !modsDirectory.isEmpty else {
                throw LauncherError.journalCorrupt("mod support library path is invalid")
            }
        }
        guard mods.count <= 10_000, (ignoredFolders?.count ?? 0) <= 10_000 else {
            throw LauncherError.journalCorrupt("mod support state is too large")
        }
        var groups: Set<String> = []
        for folder in folders ?? [] {
            guard let path = try? SafeRelativePath(folder), path.components.count == 1, path.description == folder,
                validateDisplayName(folder) == folder, !folder.hasPrefix("."),
                groups.insert(foldedName(folder)).inserted else {
                throw LauncherError.journalCorrupt("mod support state has an invalid mod folder group")
            }
        }
        guard groups.count <= 1_000 else { throw LauncherError.journalCorrupt("mod support state is too large") }
        var ignored: Set<String> = []
        for folder in ignoredFolders ?? [] {
            guard Self.isValidModPath(folder), ignored.insert(foldedName(folder)).inserted else {
                throw LauncherError.journalCorrupt("mod support state has an invalid ignored folder")
            }
        }
        var ids: Set<String> = []
        var names: Set<String> = []
        var folders: Set<String> = []
        for mod in mods {
            _ = try SafeIdentifier(mod.id)
            let folder = mod.folderPath
            guard Self.isValidModPath(folder), mod.group.map({ groups.contains(foldedName($0)) }) ?? true,
                !groups.contains(foldedName(folder)) else {
                throw LauncherError.journalCorrupt("mod support state has an invalid mod folder")
            }
            guard mod.fileCount > 0, mod.fileCount <= ModSupportConstants.maximumModFiles,
                validateDisplayName(mod.name) != nil,
                ids.insert(mod.id).inserted,
                names.insert(foldedName(mod.name)).inserted,
                folders.insert(foldedName(folder)).inserted, !ignored.contains(foldedName(folder)) else {
                throw LauncherError.journalCorrupt("mod support state has an invalid mod")
            }
        }
    }

    func snapshot(installedVersion: String?, modsDirectory: URL? = nil, addedDates: [String: Date] = [:]) -> ModSupportSnapshot {
        ModSupportSnapshot(installedVersion: installedVersion, injectionEnabled: injectionEnabled,
            riskAcknowledged: riskAcknowledged,
            mods: mods.map { ManagedMod(id: $0.id, name: $0.name, enabled: $0.enabled, fileCount: $0.fileCount,
                folderPath: $0.folderPath, addedAt: addedDates[$0.id], origin: $0.origin) }
                .sorted {
                    let left = $0.name.lowercased(), right = $1.name.lowercased()
                    return left == right ? $0.id < $1.id : left < right
                },
            modsDirectory: modsDirectory, ignoredFolders: (ignoredFolders ?? []).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending },
            folders: (folders ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }
}

func validateDisplayName(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 200, trimmed != ".", trimmed != "..",
        !trimmed.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 || $0.value == 47 || $0.value == 92 }) else {
        return nil
    }
    return trimmed
}

/// 3DMigoto skips files and folders whose names start with "DISABLED"
/// (`exclude_recursive = DISABLED*`, case-insensitive).
/// For a library path ("Folder/Name"), its last part decides.
func isDisabledByName(_ name: String) -> Bool {
    modFolderName(name).lowercased().hasPrefix("disabled")
}

/// The last part of a library path: the mod's own folder name.
func modFolderName(_ path: String) -> String {
    path.split(separator: "/").last.map(String.init) ?? path
}

/// The first part of a two-part library path: the mod folder group.
func modGroup(_ path: String) -> String? {
    let parts = path.split(separator: "/")
    return parts.count == 2 ? String(parts[0]) : nil
}

/// A folder name without a leading "DISABLED" and the separators after it,
/// so "DISABLED_Lynette" and "Lynette" are the same mod.
func nameWithoutDisabledPrefix(_ name: String) -> String {
    guard isDisabledByName(name) else { return name }
    let rest = name.dropFirst("disabled".count).drop { " _-.".contains($0) }
    return rest.isEmpty ? name : String(rest)
}

func foldedName(_ value: String) -> String {
    value.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
}

func stableModID(for name: String) -> String {
    var slug = ""
    var separatorPending = false
    for scalar in name.lowercased().unicodeScalars {
        let value = scalar.value
        let allowed = (48...57).contains(value) || (97...122).contains(value)
        if allowed {
            if separatorPending && !slug.isEmpty { slug.append("-") }
            separatorPending = false
            slug.unicodeScalars.append(scalar)
        } else if value == 95 || value == 45 {
            separatorPending = !slug.isEmpty
        } else {
            separatorPending = !slug.isEmpty
        }
    }
    if slug.isEmpty { slug = "mod" }
    if slug.utf8.count > 48 { slug = String(slug.prefix(48)) }
    var hasher = StreamingHasher(.sha256)
    hasher.update(Data(name.utf8))
    return "\(slug)-\(hasher.finalize().hex.prefix(12))"
}
