// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// The few d3dx.ini settings a user may change per game. Only these are ever
/// written into a session's d3dx.ini: anything else stays as the package
/// ships it, so a settings file can never redirect paths or load code.
public struct ModD3DXSettings: Codable, Sendable, Equatable {
    public enum LogLevel: String, Codable, Sendable, CaseIterable {
        /// No d3d11_log.txt at all.
        case disabled
        /// Only problems: the orange on-screen messages and INI errors.
        case warning
        /// Everything 3DMigoto does while loading. Slower; for bug reports.
        case info
        /// Every call. Much slower; only for a short test.
        case debug
    }

    public var schemaVersion = 1
    public var logLevel: LogLevel = .warning
    /// Keeps 3DMigoto's shader cache between launches (`cache_shaders`).
    public var shaderCache = true
    /// `hunting` 0 (off), 1 (on) or 2 (off until toggled by its key). Nil
    /// keeps the package's own value.
    public var hunting: Int?
    /// Hides 3DMigoto's orange on-screen warnings and their beep
    /// (`show_warnings = 0`, what the XXMI Launcher calls muting warnings).
    /// They are still written to d3d11_log.txt.
    public var muteWarnings = false
    /// Diagnostic only, with no switch in the app: set `"exportShaders": true`
    /// in d3dx-settings.json to have 3DMigoto write every game shader it sees
    /// into the session's ShaderCache, as assembly text (`export_shaders = 1`)
    /// and as the original bytecode, whose ISGN/OSGN chunks name each input
    /// and output (`export_binary = 1`). Thousands of files: copy them out
    /// while the game runs, because the session's dumps are deleted when it
    /// finishes.
    public var exportShaders = false

    public init(logLevel: LogLevel = .warning, shaderCache: Bool = true, hunting: Int? = nil,
        muteWarnings: Bool = false, exportShaders: Bool = false) {
        self.logLevel = logLevel
        self.shaderCache = shaderCache
        self.hunting = hunting
        self.muteWarnings = muteWarnings
        self.exportShaders = exportShaders
    }

    public init(from decoder: Decoder) throws {
        // Unknown or missing keys fall back to defaults; a newer app's extra
        // settings never make an older one fail to launch.
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? container.decode(Int.self, forKey: .schemaVersion)) ?? 1
        logLevel = (try? container.decode(LogLevel.self, forKey: .logLevel)) ?? .warning
        shaderCache = (try? container.decode(Bool.self, forKey: .shaderCache)) ?? true
        hunting = try? container.decodeIfPresent(Int.self, forKey: .hunting)
        if let value = hunting, !(0...2).contains(value) { hunting = nil }
        muteWarnings = (try? container.decode(Bool.self, forKey: .muteWarnings)) ?? false
        exportShaders = (try? container.decode(Bool.self, forKey: .exportShaders)) ?? false
    }

    func validate() throws {
        if let hunting, !(0...2).contains(hunting) {
            throw LauncherError.io("Invalid hunting setting")
        }
    }

    /// Writes the allowed settings into a session's d3dx.ini.
    func apply(to ini: inout D3DXIni, cacheDirectory: String?) throws {
        try ini.set(section: "Logging", key: "log_level", value: logLevel.rawValue)
        try ini.set(section: "Rendering", key: "cache_shaders", value: shaderCache ? "1" : "0")
        if let cacheDirectory, shaderCache {
            try ini.set(section: "Rendering", key: "cache_directory", value: cacheDirectory)
        }
        if let hunting {
            try ini.set(section: "Hunting", key: "hunting", value: String(hunting))
        }
        // Each session starts from the package's d3dx.ini, so only muting is written.
        if muteWarnings {
            try ini.set(section: "Logging", key: "show_warnings", value: "0")
        }
        if exportShaders {
            try ini.set(section: "Rendering", key: "export_shaders", value: "1")
            try ini.set(section: "Rendering", key: "export_binary", value: "1")
        }
    }
}

extension ModSupportStore {
    static let maximumD3DXSettingsBytes = 64 << 10

    static func d3dxSettingsPath(_ layout: ModSupportLayout) -> SafeRelativePath {
        try! SafeRelativePath(layout.userDirectoryPath.description + "/d3dx-settings.json")
    }

    /// Defaults when the file is missing or unreadable: a damaged settings
    /// file never blocks a launch.
    static func loadD3DXSettings(layout: ModSupportLayout, fs: ContainedFileSystem) -> ModD3DXSettings {
        let path = d3dxSettingsPath(layout)
        guard (try? fs.itemType(at: path)) == .regularFile,
            let data = try? fs.readFile(at: path, maxBytes: maximumD3DXSettingsBytes),
            let settings = try? JSONDecoder().decode(ModD3DXSettings.self, from: data) else {
            return ModD3DXSettings()
        }
        return settings
    }

    static func saveD3DXSettings(_ settings: ModD3DXSettings, layout: ModSupportLayout,
        fs: ContainedFileSystem) throws {
        try settings.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try fs.createDirectory(at: layout.userDirectoryPath)
        try fs.writeAtomically(try encoder.encode(settings), to: d3dxSettingsPath(layout))
    }

    public func d3dxSettings() async throws -> ModD3DXSettings {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                return Self.loadD3DXSettings(layout: layout, fs: fs)
            }
        }
    }

    /// Takes effect at the next launch. Turning the shader cache off also
    /// deletes it.
    public func setD3DXSettings(_ settings: ModD3DXSettings) async throws {
        let layout = layout, fileOps = fileOps
        try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                try Self.saveD3DXSettings(settings, layout: layout, fs: fs)
                if !settings.shaderCache {
                    try? ModShaderCache.clear(layout: layout, fs: fs)
                }
            }
        }
    }

    /// Deletes the kept shader cache; the next launch builds it again.
    public func clearShaderCache() async throws {
        let layout = layout, fileOps = fileOps
        try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                try ModShaderCache.clear(layout: layout, fs: fs)
            }
        }
    }
}

/// 3DMigoto's ShaderRegex cache, kept between launches. The game only ever
/// sees the session's own `ShaderCache` folder: the kept files are copied in
/// when a session is prepared and the new ones copied back when it finishes,
/// so no new Windows path is exposed to the game.
///
/// The cache is keyed by package version and runtime. The engine also checks
/// every entry itself against a hash of all loaded ShaderRegex sections, so a
/// changed mod set makes old entries miss, never load wrongly.
enum ModShaderCache {
    static let maximumFileBytes = 16 << 20
    static let maximumFiles = 20_000
    static let maximumTotalBytes: Int64 = 1 << 30

    static func rootPath(_ layout: ModSupportLayout) -> SafeRelativePath { layout.shaderCachePath }

    /// A folder name made of the package version and runtime.
    static func key(packageVersion: String, runtimeBundleID: String) -> String {
        let raw = "\(packageVersion)_\(runtimeBundleID)"
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        let name = String(raw.map { allowed.contains($0) ? $0 : "_" }.prefix(120))
        return name.isEmpty || name.hasPrefix(".") ? "cache" : name
    }

    /// `0123456789abcdef-ps_regex.bin` or `.dat`, as 3DMigoto names them.
    static func isCacheFileName(_ name: String) -> Bool {
        let parts = name.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 16,
            parts[0].allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return false }
        let rest = parts[1]
        guard rest.hasSuffix("_regex.bin") || rest.hasSuffix("_regex.dat") else { return false }
        let type = rest.dropLast("_regex.bin".count)
        return (1...4).contains(type.count) && type.allSatisfy { $0.isASCII && $0.isLetter }
    }

    /// Copies the kept cache for `key` into a session's ShaderCache folder and
    /// removes caches of other package versions.
    static func seed(key: String, into sessionCache: SafeRelativePath, layout: ModSupportLayout,
        fs: ContainedFileSystem) throws {
        let root = rootPath(layout)
        guard try fs.itemType(at: root) == .directory else { try fs.createDirectory(at: sessionCache); return }
        // Other package versions' caches are dropped; this key's compiled
        // shaders (ModCompiledShaders) stay beside its ShaderRegex cache.
        let keep: Set<String> = [key, ModCompiledShaders.storeName(key)]
        for entry in try fs.contentsOfDirectory(at: root) where !keep.contains(entry.components.last ?? "") {
            try? fs.removeItem(at: entry)
        }
        let kept = try SafeRelativePath(root.description + "/" + key)
        guard try fs.itemType(at: kept) == .directory else { try fs.createDirectory(at: sessionCache); return }
        // One clone instead of a copy per file; the engine's later rewrites
        // get their own blocks, so the kept cache never changes.
        if try fs.itemType(at: sessionCache) == nil,
            try ModSupportTreeClone.clone(from: fs, sourceDirectory: kept, to: fs, destinationDirectory: sessionCache,
                limit: .init(entries: maximumFiles, bytes: maximumTotalBytes), executables: .skip) != nil {
            for entry in try fs.contentsOfDirectory(at: sessionCache) {
                var size: Int64?
                if (try? fs.itemType(at: entry)) == .regularFile { size = try? fs.size(at: entry) }
                guard let size, isCacheFileName(entry.components.last ?? ""), size <= Int64(maximumFileBytes) else {
                    try fs.removeItem(at: entry)
                    continue
                }
            }
            return
        }
        try fs.createDirectory(at: sessionCache)
        var total: Int64 = 0
        var count = 0
        for entry in try fs.contentsOfDirectory(at: kept) {
            guard let name = entry.components.last, isCacheFileName(name),
                (try? fs.itemType(at: entry)) == .regularFile,
                let size = try fs.size(at: entry), size <= Int64(maximumFileBytes) else { continue }
            count += 1
            total += size
            guard count <= maximumFiles, total <= maximumTotalBytes else { break }
            let target = try SafeRelativePath(sessionCache.description + "/" + name)
            guard try fs.itemType(at: target) == nil else { continue }
            try ModSupportFileCopy.copy(fs, entry, fs, target, size: size, preferClone: false, afterCopy: nil)
        }
    }

    /// Takes a finished session's ShaderCache folder as the new kept cache. It
    /// started as a copy of the kept one, so it holds every entry still valid
    /// and none the engine deleted. Never throws: a lost cache only costs the
    /// next launch some time.
    static func harvest(key: String, from sessionCache: SafeRelativePath, layout: ModSupportLayout,
        fs: ContainedFileSystem) {
        let root = rootPath(layout)
        guard !key.isEmpty, !key.hasPrefix("."), !key.contains("/"),
            (try? fs.itemType(at: sessionCache)) == .directory,
            let kept = try? SafeRelativePath(root.description + "/" + key),
            let incoming = try? SafeRelativePath(root.description + "/.incoming-" + UUID().uuidString) else { return }
        do {
            try fs.createDirectory(at: root)
            try fs.moveItem(at: sessionCache, to: incoming)
            // Keep only 3DMigoto's own cache files (hunting can leave dumps).
            var count = 0
            var total: Int64 = 0
            for entry in try fs.contentsOfDirectory(at: incoming) {
                let name = entry.components.last ?? ""
                let type = try? fs.itemType(at: entry)
                let size: Int64? = type == .regularFile ? (try? fs.size(at: entry)) : nil
                if isCacheFileName(name), let size, size <= Int64(maximumFileBytes) {
                    count += 1
                    total += size
                    if count <= maximumFiles, total <= maximumTotalBytes { continue }
                }
                try fs.removeItem(at: entry)
            }
            try fs.removeItem(at: kept)
            try fs.moveItem(at: incoming, to: kept)
        } catch {
            try? fs.removeItem(at: incoming)
        }
    }

    static func clear(layout: ModSupportLayout, fs: ContainedFileSystem) throws {
        try fs.removeItem(at: rootPath(layout))
    }
}
