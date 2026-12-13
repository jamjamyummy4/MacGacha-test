// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// What MacGacha found and changed in one launch session's copies of the
/// enabled mods. Written beside the session's marker when the session is
/// prepared and kept as the game's last report when the session finishes.
public struct ModSessionReport: Codable, Sendable, Equatable {
    public var schemaVersion = 1
    public var mods: [Mod] = []
    /// The kept shader cache this session was seeded from and is harvested
    /// into; nil when the cache is off.
    public var shaderCacheKey: String?

    public struct Mod: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        /// Lowercased `namespace =` values of the mod's active INIs. Saved
        /// settings under these namespaces belong to this mod.
        public var namespaces: [String] = []
        /// `ib = null` lines bound to the empty index buffer instead.
        public var hiddenNullIndexBuffers = 0
        /// `ib = Resource…` lines whose file is missing, bound to the empty
        /// index buffer instead ("file.ini: [ResourceName]").
        public var hiddenMissingIndexBuffers: [String] = []
        /// Resource files an active INI names that do not exist ("file.ini: path").
        public var missingFiles: [String] = []
        /// Program files left out of the session copy (mod-relative paths).
        public var skippedFiles: [String] = []
        /// True when the session copy was an APFS clone, false when it was
        /// copied byte by byte; nil in older reports.
        public var cloned: Bool?
        /// Buffers an active INI declares with no data: no file and no
        /// `data =` line, or an empty file ("file.ini: [ResourceName]").
        /// 3DMigoto shows an orange warning for each one it uses; the part or
        /// message it describes is simply missing from the mod.
        public var emptyBuffers: [String] = []

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }

        public init(from decoder: Decoder) throws {
            // Lists added later are optional, so an older report still reads.
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            name = try container.decode(String.self, forKey: .name)
            namespaces = try container.decodeIfPresent([String].self, forKey: .namespaces) ?? []
            hiddenNullIndexBuffers = try container.decodeIfPresent(Int.self, forKey: .hiddenNullIndexBuffers) ?? 0
            hiddenMissingIndexBuffers = try container.decodeIfPresent([String].self,
                forKey: .hiddenMissingIndexBuffers) ?? []
            missingFiles = try container.decodeIfPresent([String].self, forKey: .missingFiles) ?? []
            skippedFiles = try container.decodeIfPresent([String].self, forKey: .skippedFiles) ?? []
            cloned = try container.decodeIfPresent(Bool.self, forKey: .cloned)
            emptyBuffers = try container.decodeIfPresent([String].self, forKey: .emptyBuffers) ?? []
        }
    }

    public init(mods: [Mod] = []) { self.mods = mods }
}

enum ModSupportSessionCompat {
    static let reportName = ".macgacha-session-report.json"
    static let maximumReportBytes = 4 << 20
    /// Report lists are capped so a mod with thousands of problems cannot grow
    /// the report without bound.
    static let maximumListedProblems = 200

    /// Rewrites the active INIs of one copied mod for D3DMetal and reports
    /// what it saw. INIs that 3DMigoto skips (a `DISABLED` file or folder name
    /// anywhere in the path) are neither changed nor reported.
    static func apply(fs: ContainedFileSystem, modDirectory: SafeRelativePath, id: String,
        name: String) throws -> ModSessionReport.Mod {
        try analyze(fs: fs, modDirectory: modDirectory, id: id, name: name, rewrite: true).mod
    }

    /// The same reading as `apply`. With `rewrite` false nothing is written,
    /// so it can check a mod in the library. Also returns the mod's
    /// texture-override keys (see `ModINIScan.overrideKeys`).
    static func analyze(fs: ContainedFileSystem, modDirectory: SafeRelativePath, id: String,
        name: String, rewrite: Bool) throws -> (mod: ModSessionReport.Mod, overrideKeys: Set<String>) {
        var mod = ModSessionReport.Mod(id: id, name: name)
        var overrideKeys: Set<String> = []
        let entries = try fs.inspectTree(at: modDirectory)
        // One listing answers every "does this file exist" question; a lookup
        // per resource used to reopen each folder from the top of the session.
        // Case- and form-insensitive, as both the volume and Wine look files up.
        let existing = Set(entries.map { lookupKey($0.path.description) })
        var sizes: [String: Int64] = [:]
        for entry in entries where entry.type == .regularFile { sizes[lookupKey(entry.path.description)] = entry.size }
        for entry in entries where entry.type == .regularFile {
            let components = entry.path.components
            guard components.last?.lowercased().hasSuffix(".ini") == true,
                !components.contains(where: { $0.lowercased().hasPrefix("disabled") }),
                entry.size <= Int64(ModSupportNullIndexBuffer.maximumINIBytes) else { continue }
            let path = try SafeRelativePath(modDirectory.description + "/" + entry.path.description)
            let data = try fs.readFile(at: path, maxBytes: ModSupportNullIndexBuffer.maximumINIBytes)
            let scan = ModINIScan(data)
            for namespace in scan.namespaces where !mod.namespaces.contains(namespace) {
                mod.namespaces.append(namespace)
            }
            overrideKeys.formUnion(scan.overrideKeys)
            for section in scan.emptyBufferSections {
                append("\(entry.path.description): [\(section)]", to: &mod.emptyBuffers)
            }
            var missing: Set<String> = []
            for resource in scan.resources {
                guard let relative = resolve(resource.filename, iniDirectory: Array(components.dropLast())),
                    (try? SafeRelativePath(modDirectory.description + "/" + relative)) != nil else { continue }
                let key = lookupKey(relative)
                if !existing.contains(key) {
                    missing.insert(resource.section)
                    append("\(entry.path.description): \(resource.filename)", to: &mod.missingFiles)
                } else if sizes[key] == 0 {
                    append("\(entry.path.description): [\(resource.displaySection)]", to: &mod.emptyBuffers)
                }
            }
            let changes = ModSupportNullIndexBuffer.rewrite(data, hiding: missing)
            mod.hiddenNullIndexBuffers += changes.nullLines
            if changes.missingLines > 0 {
                for section in scan.indexBufferTargets where missing.contains(section) {
                    append("\(entry.path.description): [\(section)]", to: &mod.hiddenMissingIndexBuffers)
                }
            }
            if rewrite, let updated = changes.data { try fs.writeAtomically(updated, to: path) }
        }
        return (mod, overrideKeys)
    }

    static func lookupKey(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
    }

    /// A mod-relative path for a resource `filename`, or nil when it is
    /// absolute, empty or leaves the mod folder (those are not checked).
    static func resolve(_ filename: String, iniDirectory: [String]) -> String? {
        let trimmed = filename.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard !trimmed.isEmpty, !trimmed.contains(":"), !trimmed.hasPrefix("\\"), !trimmed.hasPrefix("/") else {
            return nil
        }
        var components = iniDirectory
        for part in trimmed.replacingOccurrences(of: "\\", with: "/").split(separator: "/") {
            switch part {
            case ".", "": continue
            case "..":
                guard !components.isEmpty else { return nil }
                components.removeLast()
            default: components.append(String(part))
            }
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }

    static func write(_ report: ModSessionReport, sessionPath: SafeRelativePath, fs: ContainedFileSystem) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(report)
        guard data.count <= maximumReportBytes else { throw LauncherError.io("Mod session report is too large") }
        try fs.writeAtomically(data, to: SafeRelativePath(sessionPath.description + "/" + reportName))
    }

    /// The session's report, or nil when it has none (an older session) or
    /// it cannot be read. A report only informs; it never blocks a finish.
    static func read(sessionPath: SafeRelativePath, fs: ContainedFileSystem) -> ModSessionReport? {
        guard let path = try? SafeRelativePath(sessionPath.description + "/" + reportName),
            (try? fs.itemType(at: path)) == .regularFile,
            let data = try? fs.readFile(at: path, maxBytes: maximumReportBytes) else { return nil }
        return try? JSONDecoder().decode(ModSessionReport.self, from: data)
    }

    private static func append(_ item: String, to list: inout [String]) {
        if list.count < maximumListedProblems { list.append(item) }
    }
}

/// A light, line-based reading of one mod INI: enough to find its namespace,
/// its resource files and the resources it binds as index buffers. Comment
/// lines (`;`) are ignored, as 3DMigoto does.
struct ModINIScan {
    struct Resource: Equatable {
        /// Lowercased section name, e.g. `resourcekirarabodyib`.
        var section: String
        var filename: String
        /// The section name as written, for messages.
        var displaySection: String = ""

        static func == (lhs: Resource, rhs: Resource) -> Bool {
            lhs.section == rhs.section && lhs.filename == rhs.filename
        }
    }

    private struct SectionInfo {
        var name: String
        var type: String?
        var hasFile = false
        var hasData = false
        var hash: String?
        var firstIndex: String?
    }

    var namespaces: [String] = []
    var resources: [Resource] = []
    /// Lowercased values of every `ib = <name>` line other than `null`.
    var indexBufferTargets: [String] = []
    /// What each [TextureOverride…] section matches: its hash, plus
    /// `match_first_index` when set. Two mods with the same key replace the
    /// same thing, and 3DMigoto uses only one of them.
    var overrideKeys: Set<String> = []
    /// [Resource…] buffer sections with neither `filename` nor `data` (as written).
    var emptyBufferSections: [String] = []

    init(_ data: Data) {
        var section: String?
        var order: [String] = []
        var sections: [String: SectionInfo] = [:]
        let bytes = [UInt8](data)
        var start = 0
        while start <= bytes.count {
            var end = start
            while end < bytes.count && bytes[end] != 0x0A { end += 1 }
            let line = String(decoding: bytes[start..<end], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            start = end + 1
            if line.isEmpty || line.hasPrefix(";") { continue }
            if line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                let name = line[line.index(after: line.startIndex)..<close].trimmingCharacters(in: .whitespaces)
                let lowered = name.lowercased()
                section = lowered
                if sections[lowered] == nil {
                    order.append(lowered)
                    sections[lowered] = SectionInfo(name: name)
                }
                continue
            }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if section == nil, key == "namespace", !value.isEmpty {
                let namespace = value.lowercased()
                if !namespaces.contains(namespace) { namespaces.append(namespace) }
            } else if let section, section.hasPrefix("resource"), key == "filename", !value.isEmpty {
                resources.append(Resource(section: section, filename: value,
                    displaySection: sections[section]?.name ?? section))
                sections[section]?.hasFile = true
            } else if let section, key == "type" {
                sections[section]?.type = value.lowercased()
            } else if let section, key == "data" {
                sections[section]?.hasData = true
            } else if let section, key == "hash" {
                var hash = value.lowercased()
                if hash.hasPrefix("0x") { hash.removeFirst(2) }
                if !hash.isEmpty { sections[section]?.hash = hash }
            } else if let section, key == "match_first_index" {
                sections[section]?.firstIndex = value
            }
            if key == "ib" {
                let target = value.lowercased()
                if target != "null", !indexBufferTargets.contains(target) { indexBufferTargets.append(target) }
            }
        }
        for name in order {
            guard let info = sections[name] else { continue }
            if name.hasPrefix("textureoverride"), let hash = info.hash {
                overrideKeys.insert(info.firstIndex.map { "\(hash)/\($0)" } ?? hash)
            }
            if name.hasPrefix("resource"), info.type?.hasSuffix("buffer") == true, !info.hasFile, !info.hasData {
                emptyBufferSections.append(info.name)
            }
        }
    }
}
