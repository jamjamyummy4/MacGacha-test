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
    /// Compiled shaders put back from earlier launches (see
    /// ModCompiledShaders); nil when the cache is off or in older reports.
    public var compiledShaders: Int?
    /// The runtime bundle the session was prepared for; a live apply uses it
    /// to rewrite the new copies the same way. Nil in older reports.
    public var runtimeBundleID: String?
    /// How long preparing the mods took; nil in older reports.
    public var timing: Timing?

    public struct Timing: Codable, Sendable, Equatable {
        /// Cloning (or copying) the enabled mods into the session.
        public var copySeconds: Double = 0
        /// The compatibility pass over their INIs and shaders.
        public var checkSeconds: Double = 0
        /// The mods whose pass took longest, slowest first ("name: 0.123 s").
        public var slowestChecks: [String] = []

        public init() {}

        static func seconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
    }

    public struct Mod: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        /// Lowercased `namespace =` values of the mod's active INIs. Saved
        /// settings under these namespaces belong to this mod.
        public var namespaces: [String] = []
        /// `ib = null` lines bound to the empty index buffer instead.
        public var hiddenNullIndexBuffers = 0
        /// `ib = Resource…` lines whose file is missing or empty, or which has
        /// no file or data at all, bound to the empty index buffer instead
        /// ("file.ini: [ResourceName]"). 3DMigoto cannot create such a buffer,
        /// so on Windows nothing is bound and the part is not drawn.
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
        /// INIs MacGacha left out of the launch copy, as the XXMI Launcher's
        /// mod optimizer does: they are renamed `DISABLED_…` in the copy only.
        public var leftOut: [LeftOut] = []
        /// `checktextureoverride` lines that run for every shader (see
        /// `ModINIScan.globalTriggers`). Only reported: the mod still loads.
        public var globalTriggers = 0
        /// Custom shader sources fixed for D3DMetal in the launch copy (see
        /// ModSupportShaderPatches), as mod-relative paths.
        public var patchedShaders: [String] = []
        /// DXMT only: sections that got a copy of their compute shader's
        /// output into a vertex buffer ("file.ini: [Section]"; see
        /// ModSupportDXMTCompat).
        public var dxmtVertexBufferCopies: [String] = []
        /// DXMT only: short ShaderRegex source swizzles written out to four letters.
        public var dxmtSwizzles = 0
        /// `ContainedFileSystem.treeFingerprint` of the library folder this
        /// copy was made from, taken before copying. A live apply keeps the
        /// session's copy of a mod whose library folder still has it.
        public var source: String?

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
            leftOut = try container.decodeIfPresent([LeftOut].self, forKey: .leftOut) ?? []
            globalTriggers = try container.decodeIfPresent(Int.self, forKey: .globalTriggers) ?? 0
            patchedShaders = try container.decodeIfPresent([String].self, forKey: .patchedShaders) ?? []
            dxmtVertexBufferCopies = try container.decodeIfPresent([String].self,
                forKey: .dxmtVertexBufferCopies) ?? []
            dxmtSwizzles = try container.decodeIfPresent(Int.self, forKey: .dxmtSwizzles) ?? 0
            source = try container.decodeIfPresent(String.self, forKey: .source)
        }
    }

    public struct LeftOut: Codable, Sendable, Equatable {
        public enum Reason: String, Codable, Sendable {
            /// A copy of d3dx.ini shipped inside the mod.
            case d3dxCopy
            /// Its own copy of a library the installed package already includes.
            case duplicateLibrary
            /// A 3DMigoto ShaderFixes helper (help.ini, mouse.ini, upscale.ini,
            /// 3dvision2sbs.ini) the package already provides.
            case shaderFixesHelper
        }
        /// Mod-relative path of the INI.
        public var path: String
        public var reason: Reason
        /// The library's namespace, for `duplicateLibrary`.
        public var detail: String?
    }

    public init(mods: [Mod] = []) { self.mods = mods }
}

enum ModSupportSessionCompat {
    static let reportName = ".macgacha-session-report.json"
    static let maximumReportBytes = 4 << 20
    /// Report lists are capped so a mod with thousands of problems cannot grow
    /// the report without bound.
    static let maximumListedProblems = 200
    /// ShaderFixes helpers the package already has; the XXMI Launcher
    /// disables mods' own copies.
    static let shaderFixesHelpers: Set<String> = ["3dvision2sbs.ini", "help.ini", "mouse.ini", "upscale.ini"]

    /// Rewrites the active INIs of one copied mod for D3DMetal (and, with
    /// `dxmt`, for DXMT; see ModSupportDXMTCompat) and reports what it saw.
    /// INIs that 3DMigoto skips (a `DISABLED` file or folder name anywhere in
    /// the path) are neither changed nor reported.
    static func apply(fs: ContainedFileSystem, modDirectory: SafeRelativePath, id: String,
        name: String, libraryNamespaces: Set<String> = [], dxmt: Bool = false) throws -> ModSessionReport.Mod {
        try analyze(fs: fs, modDirectory: modDirectory, id: id, name: name, rewrite: true,
            libraryNamespaces: libraryNamespaces, dxmt: dxmt).mod
    }

    /// The same reading as `apply`. With `rewrite` false nothing is written,
    /// so it can check a mod in the library. Also returns the mod's
    /// texture-override keys (see `ModINIScan.overrideKeys`).
    /// `libraryNamespaces` are the lowercased namespaces of the installed
    /// package's own libraries.
    static func analyze(fs: ContainedFileSystem, modDirectory: SafeRelativePath, id: String,
        name: String, rewrite: Bool, libraryNamespaces: Set<String> = [], dxmt: Bool = false)
        throws -> (mod: ModSessionReport.Mod, overrideKeys: Set<String>) {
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
            if let leftOut = leftOutReason(scan, components: components, libraryNamespaces: libraryNamespaces) {
                if mod.leftOut.count < maximumListedProblems {
                    mod.leftOut.append(.init(path: entry.path.description, reason: leftOut.reason, detail: leftOut.detail))
                }
                if rewrite { try disable(fs: fs, path: path) }
                continue
            }
            mod.globalTriggers += scan.globalTriggers
            for namespace in scan.namespaces where !mod.namespaces.contains(namespace) {
                mod.namespaces.append(namespace)
            }
            overrideKeys.formUnion(scan.overrideKeys)
            // Buffers 3DMigoto cannot create. Only `ib =` lines naming them are
            // rewritten; other uses are left as they are.
            var missing: Set<String> = []
            for section in scan.emptyBufferSections {
                missing.insert(section.lowercased())
                append("\(entry.path.description): [\(section)]", to: &mod.emptyBuffers)
            }
            for resource in scan.resources {
                guard let relative = resolve(resource.filename, iniDirectory: Array(components.dropLast())),
                    (try? SafeRelativePath(modDirectory.description + "/" + relative)) != nil else { continue }
                let key = lookupKey(relative)
                if !existing.contains(key) {
                    missing.insert(resource.section)
                    append("\(entry.path.description): \(resource.filename)", to: &mod.missingFiles)
                } else if sizes[key] == 0 {
                    missing.insert(resource.section)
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
            var updated = changes.data
            if dxmt {
                let dxmtChanges = ModSupportDXMTCompat.rewrite(updated ?? data)
                for section in dxmtChanges.vertexBufferCopies {
                    append("\(entry.path.description): [\(section)]", to: &mod.dxmtVertexBufferCopies)
                }
                mod.dxmtSwizzles += dxmtChanges.swizzles
                if let data = dxmtChanges.data { updated = data }
            }
            if rewrite, let updated { try fs.writeAtomically(updated, to: path) }
        }
        mod.patchedShaders = try ModSupportShaderPatches.apply(fs: fs, modDirectory: modDirectory,
            entries: entries, rewrite: rewrite)
        return (mod, overrideKeys)
    }

    /// Why an INI is left out of the launch copy, if it is.
    static func leftOutReason(_ scan: ModINIScan, components: [String], libraryNamespaces: Set<String>)
        -> (reason: ModSessionReport.LeftOut.Reason, detail: String?)? {
        if scan.looksLikeD3DXIni { return (.d3dxCopy, nil) }
        if let namespace = scan.namespaces.first(where: { libraryNamespaces.contains($0) }) {
            return (.duplicateLibrary, namespace)
        }
        if components.count >= 2, components[components.count - 2].lowercased() == "shaderfixes",
            shaderFixesHelpers.contains(components[components.count - 1].lowercased()) {
            return (.shaderFixesHelper, nil)
        }
        return nil
    }

    /// Renames an INI in a launch copy to `DISABLED_<name>`, which 3DMigoto skips.
    private static func disable(fs: ContainedFileSystem, path: SafeRelativePath) throws {
        let parent = path.components.dropLast().joined(separator: "/")
        let name = path.components.last ?? ""
        for attempt in 0..<100 {
            let candidate = attempt == 0 ? "DISABLED_\(name)" : "DISABLED_\(attempt)_\(name)"
            let target = try SafeRelativePath(parent.isEmpty ? candidate : parent + "/" + candidate)
            guard try fs.itemType(at: target) == nil else { continue }
            try fs.moveItem(at: path, to: target)
            return
        }
        throw LauncherError.io("Cannot leave out a mod INI")
    }

    /// Lowercased namespaces of the INIs below a package's
    /// `Core/<core>/Libraries` folder (empty when it has none).
    static func libraryNamespaces(fs: ContainedFileSystem, libraries: SafeRelativePath) -> Set<String> {
        guard (try? fs.itemType(at: libraries)) == .directory,
            let entries = try? fs.inspectTree(at: libraries) else { return [] }
        var result: Set<String> = []
        for entry in entries where entry.type == .regularFile {
            guard entry.path.components.last?.lowercased().hasSuffix(".ini") == true,
                !entry.path.components.contains(where: { $0.lowercased().hasPrefix("disabled") }),
                entry.size <= Int64(ModSupportNullIndexBuffer.maximumINIBytes),
                let path = try? SafeRelativePath(libraries.description + "/" + entry.path.description),
                let data = try? fs.readFile(at: path, maxBytes: ModSupportNullIndexBuffer.maximumINIBytes) else { continue }
            result.formUnion(ModINIScan(data).namespaces)
        }
        return result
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
        /// `checktextureoverride` lines in the section.
        var triggers = 0
        /// Lowercased `run =` targets.
        var runs: [String] = []
        /// `match_priority` is set: 3DMigoto runs every override on the hash
        /// in that order and doesn't call it a conflict.
        var matchPriority = false
        /// It replaces, hides or draws something rather than only setting
        /// variables (as a mod that only detects a character does).
        var replaces = false
    }

    /// Whether a line with this key changes what the game draws.
    static func replaces(_ line: String) -> Bool {
        var trimmed = Substring(line)
        for prefix in ["pre ", "post "] where trimmed.hasPrefix(prefix) {
            trimmed = trimmed.dropFirst(prefix.count).drop { $0 == " " }
        }
        let key = String(trimmed)
        if ["ib", "this", "handling", "run", "od"].contains(key) || key.hasPrefix("draw") { return true }
        func digits(after count: Int) -> Bool { key.count > count && key.dropFirst(count).allSatisfy(\.isNumber) }
        if key.hasPrefix("vb") && digits(after: 2) || key.hasPrefix("o") && digits(after: 1) { return true }
        // Shader slots: vs-t0, ps-t3, ps-cb1 and so on.
        guard let first = key.first, "vhdgpc".contains(first) else { return false }
        let rest = key.dropFirst()
        return rest.hasPrefix("s-t") && rest.count > 3 || rest.hasPrefix("s-cb") && rest.count > 4
    }

    var namespaces: [String] = []
    var resources: [Resource] = []
    /// Lowercased values of every `ib = <name>` line other than `null`.
    var indexBufferTargets: [String] = []
    /// What each [TextureOverride…] section that replaces something matches:
    /// its hash, plus `match_first_index` when set. Two mods with the same key
    /// replace the same thing. Sections with `match_priority` and sections that
    /// only set variables are left out, as 3DMigoto's own duplicate-hash
    /// warning leaves out the first.
    var overrideKeys: Set<String> = []
    /// [Resource…] buffer sections with neither `filename` nor `data` (as written).
    var emptyBufferSections: [String] = []
    /// A copy of d3dx.ini rather than a mod INI: it has a [Loader] section or
    /// includes the Mods folder itself. Loading one as a mod makes 3DMigoto
    /// read the whole Mods folder again (the XXMI Launcher refuses to start
    /// with one).
    var looksLikeD3DXIni = false
    /// `checktextureoverride` lines that run for every shader the game draws
    /// with: in a [ShaderRegex…] section without a pattern, or in a command
    /// list such a section runs. The XXMI Launcher calls these FPS killers.
    var globalTriggers = 0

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
            } else if let section, key == "match_priority" {
                sections[section]?.matchPriority = true
            } else if let section, key == "checktextureoverride", !value.isEmpty {
                sections[section]?.triggers += 1
            } else if let section, key == "run", !value.isEmpty {
                sections[section]?.runs.append(value.lowercased())
            }
            if let section, Self.replaces(key) { sections[section]?.replaces = true }
            if section == "include" {
                let lowered = value.lowercased()
                if key == "include_recursive" && lowered == "mods"
                    || key == "exclude_recursive" && lowered == "disabled*" { looksLikeD3DXIni = true }
            }
            if key == "ib" {
                let target = value.lowercased()
                if target != "null", !indexBufferTargets.contains(target) { indexBufferTargets.append(target) }
            }
        }
        if sections["loader"] != nil { looksLikeD3DXIni = true }
        for name in order {
            guard let info = sections[name] else { continue }
            if name.hasPrefix("shaderregex"), !name.contains("."), sections[name + ".pattern"] == nil {
                globalTriggers += info.triggers
                for target in info.runs { globalTriggers += sections[target]?.triggers ?? 0 }
            }
            if name.hasPrefix("textureoverride"), let hash = info.hash, info.replaces, !info.matchPriority {
                overrideKeys.insert(info.firstIndex.map { "\(hash)/\($0)" } ?? hash)
            }
            if name.hasPrefix("resource"), info.type?.hasSuffix("buffer") == true, !info.hasFile, !info.hasData {
                emptyBufferSections.append(info.name)
            }
        }
    }
}
