// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Darwin
import Foundation
import LauncherCore

/// With `cache_shaders` on, 3DMigoto saves each shader it compiles next to
/// its source: a custom shader `Name.hlsl` as `Name.ps_5_0.<flags>.bin`, and a
/// ShaderFixes replacement `<hash>-ps_replace.txt` as `<hash>-ps_replace.bin`.
/// It reuses a saved file only when its modification time equals the
/// source's. Those files land in the launch copy, which is thrown away when
/// the game closes, so every launch compiled them all again.
///
/// When a session finishes, the compiled files are moved (not copied) out of
/// it into `ShaderCache/Compiled-<key>`, with the SHA-256 of each source and,
/// for a mod, a fingerprint of all its shader sources. At the next launch
/// with the same package version and runtime, each one whose source is
/// byte-identical (and whose mod's shader sources are unchanged) is cloned
/// back next to that source and given the source's modification time, so the
/// engine loads it instead of compiling. Anything that does not match is left
/// out and simply compiled again. Nothing here ever throws into a launch.
enum ModCompiledShaders {
    static let maximumFiles = 5_000
    static let maximumFileBytes = 8 << 20
    static let maximumTotalBytes: Int64 = 512 << 20
    static let maximumSourceBytes = 4 << 20
    static let maximumIndexBytes = 8 << 20
    static let indexName = "index.json"
    static let filesName = "files"
    /// Shader sources a mod's custom shaders may include. A change to any of
    /// them drops that mod's kept shaders.
    static let sourceExtensions: Set<String> = ["hlsl", "hlsli", "fx", "fxh", "h", "inc"]

    struct Index: Codable, Equatable {
        var schemaVersion = 1
        var entries: [Entry] = []
    }

    struct Entry: Codable, Equatable {
        /// Name in the store's `files` folder.
        var file: String
        /// "" for the package; otherwise the mod's ID (its folder in Mods).
        var scope: String
        /// Path of the compiled file under its scope's root.
        var path: String
        /// Path of its source under the same root.
        var source: String
        var sourceDigest: String
        /// The mod's shader-source fingerprint; "" for the package, whose
        /// files are fixed by the package version in the key.
        var fingerprint: String
        var size: Int64
    }

    static func storeName(_ key: String) -> String { "Compiled-" + key }

    static func storePath(_ layout: ModSupportLayout, key: String) throws -> SafeRelativePath {
        try SafeRelativePath(ModShaderCache.rootPath(layout).description + "/" + storeName(key))
    }

    // MARK: Names

    /// The source name a compiled file was made from, as 3DMigoto names
    /// them, given the names in the same folder. Nil when the file is not one
    /// of 3DMigoto's or its source is missing or ambiguous.
    static func sourceName(forCompiled name: String, siblings: [String], inShaderFixes: Bool) -> String? {
        let lowered = name.lowercased()
        guard lowered.hasSuffix(".bin") else { return nil }
        let base = String(name.dropLast(4))
        if inShaderFixes, isShaderFixName(lowered) {
            return unique(siblings.filter { $0.lowercased() == base.lowercased() + ".txt" })
        }
        // <stem>.<x>s_5_0.<flags>.bin, where <stem> is the source without its extension.
        let parts = base.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }
        let flags = parts[parts.count - 1], model = parts[parts.count - 2].lowercased()
        guard (1...8).contains(flags.count), flags.allSatisfy({ $0.isHexDigit && $0.isASCII }),
            model.count == 6, model.hasSuffix("s_5_0"), "vhdgpc".contains(model.first!) else { return nil }
        let stem = parts.dropLast(2).joined(separator: ".")
        guard !stem.isEmpty else { return nil }
        let lowerStem = stem.lowercased()
        return unique(siblings.filter { sibling in
            let candidate = sibling.lowercased()
            if candidate == lowerStem { return true }
            guard candidate.hasPrefix(lowerStem + ".") else { return false }
            let ext = candidate.dropFirst(lowerStem.count + 1)
            return !ext.isEmpty && !ext.contains(".") && ext != "bin"
        })
    }

    /// `<16 hex>-<xx>.bin` or `<16 hex>-<xx>_replace.bin`, lowercased.
    static func isShaderFixName(_ lowered: String) -> Bool {
        let parts = lowered.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 16, parts[0].allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
            return false
        }
        var rest = parts[1].dropLast(4)
        if rest.hasSuffix("_replace") { rest = rest.dropLast(8) }
        return rest.count == 2 && rest.allSatisfy { $0.isASCII && $0.isLetter }
    }

    private static func unique(_ names: [String]) -> String? { names.count == 1 ? names[0] : nil }

    // MARK: Files

    /// A file's modification time, read through a descriptor.
    static func modificationTime(_ fs: ContainedFileSystem, _ path: SafeRelativePath) -> timespec? {
        guard let handle = try? fs.openForReading(at: path) else { return nil }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return info.st_mtimespec
    }

    /// Windows keeps file times in 100 ns steps, so the engine's copy of a
    /// time can differ from the volume's below that.
    static func sameTime(_ lhs: timespec, _ rhs: timespec) -> Bool {
        lhs.tv_sec == rhs.tv_sec && lhs.tv_nsec / 100 == rhs.tv_nsec / 100
    }

    private static func setModificationTime(_ fs: ContainedFileSystem, _ path: SafeRelativePath,
        to time: timespec) -> Bool {
        guard let handle = try? fs.openForReading(at: path) else { return false }
        defer { try? handle.close() }
        let times = [time, time]
        return futimens(handle.fileDescriptor, times) == 0
    }

    private static func digest(_ fs: ContainedFileSystem, _ path: SafeRelativePath, size: Int64) -> String? {
        guard size >= 0, size <= Int64(maximumSourceBytes) else { return nil }
        return try? ModSupportFileSystem.digest(fs, at: path).hex
    }

    /// One scope's files, by folder: the folder's relative path ("" for the
    /// root) to its regular files' names and sizes.
    private struct Listing {
        var folders: [String: [String: Int64]] = [:]

        init(_ entries: [ContainedFileSystem.TreeEntry], prefix: String = "") {
            for entry in entries where entry.type == .regularFile {
                let components = entry.path.components
                let folder = (prefix.isEmpty ? [] : [prefix]) + components.dropLast()
                folders[folder.joined(separator: "/"), default: [:]][components.last!] = entry.size
            }
        }

        mutating func merge(_ other: Listing) {
            for (folder, files) in other.folders { folders[folder, default: [:]].merge(files) { first, _ in first } }
        }
    }

    private static func join(_ folder: String, _ name: String) -> String {
        folder.isEmpty ? name : folder + "/" + name
    }

    /// Fingerprint of a mod's shader sources: their paths and digests.
    private static func fingerprint(_ fs: ContainedFileSystem, root: SafeRelativePath, listing: Listing) -> String? {
        var lines: [String] = []
        for (folder, files) in listing.folders {
            for (name, size) in files {
                guard let dot = name.lastIndex(of: "."),
                    sourceExtensions.contains(name[name.index(after: dot)...].lowercased()) else { continue }
                let relative = join(folder, name)
                guard let path = try? SafeRelativePath(root.description + "/" + relative),
                    let hex = digest(fs, path, size: size) else { return nil }
                lines.append(relative.lowercased() + "\u{0}" + hex)
            }
        }
        var hasher = StreamingHasher(.sha256)
        for line in lines.sorted() { hasher.update(Data((line + "\n").utf8)) }
        return hasher.finalize().hex
    }

    /// The package scope: everything in the payload root except Mods and
    /// ShaderCache.
    private static func packageListing(_ fs: ContainedFileSystem, payloadRoot: SafeRelativePath) -> Listing? {
        guard let children = try? fs.contentsOfDirectory(at: payloadRoot) else { return nil }
        var listing = Listing([])
        for child in children {
            guard let name = child.components.last else { continue }
            switch try? fs.itemType(at: child) {
            case .directory:
                guard !["mods", "shadercache"].contains(name.lowercased()),
                    let entries = try? fs.inspectTree(at: child) else { continue }
                listing.merge(Listing(entries, prefix: name))
            case .regularFile:
                listing.folders["", default: [:]][name] = (try? fs.size(at: child)) ?? -1
            default:
                continue
            }
        }
        return listing
    }

    private static func scopeRoot(_ payloadRoot: SafeRelativePath, scope: String) throws -> SafeRelativePath {
        scope.isEmpty ? payloadRoot : try SafeRelativePath(payloadRoot.description + "/Mods/" + scope)
    }

    private static func readIndex(_ fs: ContainedFileSystem, store: SafeRelativePath) -> Index? {
        guard let path = try? SafeRelativePath(store.description + "/" + indexName),
            (try? fs.itemType(at: path)) == .regularFile,
            let data = try? fs.readFile(at: path, maxBytes: maximumIndexBytes),
            let index = try? JSONDecoder().decode(Index.self, from: data), index.schemaVersion == 1 else { return nil }
        return index
    }

    // MARK: Seed

    /// Puts kept compiled shaders back next to identical sources in a
    /// prepared session. Returns how many were put back.
    static func seed(key: String, sessionPath: SafeRelativePath, payloadRoot: SafeRelativePath, modIDs: [String],
        layout: ModSupportLayout, fs: ContainedFileSystem) -> Int {
        guard let store = try? storePath(layout, key: key), let index = readIndex(fs, store: store),
            !index.entries.isEmpty, let files = try? SafeRelativePath(store.description + "/" + filesName) else { return 0 }
        let scopes = Set([""] + modIDs)
        var fingerprints: [String: String] = ["": ""]
        var listings: [String: Listing] = [:]
        var digests: [String: String] = [:]
        var wanted: [(entry: Entry, target: SafeRelativePath, source: SafeRelativePath)] = []
        for entry in index.entries where scopes.contains(entry.scope) {
            guard !Task.isCancelled, let root = try? scopeRoot(payloadRoot, scope: entry.scope) else { continue }
            if listings[entry.scope] == nil {
                let listing = entry.scope.isEmpty ? packageListing(fs, payloadRoot: root)
                    : (try? fs.inspectTree(at: root)).map { Listing($0) }
                listings[entry.scope] = listing ?? Listing([])
                if !entry.scope.isEmpty, let listing {
                    fingerprints[entry.scope] = fingerprint(fs, root: root, listing: listing)
                }
            }
            guard fingerprints[entry.scope] == entry.fingerprint,
                let target = try? SafeRelativePath(root.description + "/" + entry.path),
                let source = try? SafeRelativePath(root.description + "/" + entry.source),
                (try? fs.itemType(at: target)) == nil else { continue }
            let sourceKey = source.description
            if digests[sourceKey] == nil {
                guard let size = try? fs.size(at: source) else { continue }
                digests[sourceKey] = digest(fs, source, size: size) ?? ""
            }
            guard digests[sourceKey] == entry.sourceDigest else { continue }
            wanted.append((entry, target, source))
        }
        guard !wanted.isEmpty else { return 0 }
        // One clone of the whole store, then a rename per file: no data is
        // written. Without clone support each wanted file is copied instead.
        let staging = try? SafeRelativePath(sessionPath.description + "/.macgacha-compiled-" + UUID().uuidString)
        var cloned = false
        if let staging, (try? ModSupportTreeClone.clone(from: fs, sourceDirectory: files, to: fs,
            destinationDirectory: staging, limit: .init(entries: maximumFiles + 1, bytes: maximumTotalBytes),
            executables: .skip)) != nil {
            cloned = true
        }
        defer { if cloned, let staging { try? fs.removeItem(at: staging) } }
        var placed = 0
        for item in wanted {
            guard !Task.isCancelled else { break }
            do {
                if cloned, let staging {
                    // A cache needs no durable rename; nothing waits on a sync.
                    try fs.rename(from: SafeRelativePath(staging.description + "/" + item.entry.file), to: item.target,
                        synchronizingParents: false)
                } else {
                    let stored = try SafeRelativePath(files.description + "/" + item.entry.file)
                    guard try fs.size(at: stored) == item.entry.size else { continue }
                    try ModSupportFileCopy.copy(fs, stored, fs, item.target, size: item.entry.size,
                        preferClone: false, afterCopy: nil)
                }
            } catch {
                continue
            }
            // The engine only trusts a compiled file whose time matches its
            // source; a file that cannot be given it is removed again.
            if let time = modificationTime(fs, item.source), setModificationTime(fs, item.target, to: time) {
                placed += 1
            } else {
                try? fs.removeItem(at: item.target)
            }
        }
        return placed
    }

    // MARK: Harvest

    /// Moves the compiled shaders out of a finished session into the store,
    /// keeping stored ones this session did not replace. Never throws: a lost
    /// cache only means compiling again.
    static func harvest(key: String, payloadRoot: SafeRelativePath, modIDs: [String], layout: ModSupportLayout,
        fs: ContainedFileSystem) {
        guard let store = try? storePath(layout, key: key),
            let incoming = try? SafeRelativePath(ModShaderCache.rootPath(layout).description + "/.incoming-"
                + UUID().uuidString),
            let incomingFiles = try? SafeRelativePath(incoming.description + "/" + filesName) else { return }
        let previous = readIndex(fs, store: store) ?? Index()
        var next = Index()
        var total: Int64 = 0
        var replaced: Set<String> = []
        var fingerprints: [String: String] = ["": ""]
        do {
            try fs.createDirectory(at: incomingFiles)
            for scope in [""] + modIDs {
                guard !Task.isCancelled, let root = try? scopeRoot(payloadRoot, scope: scope) else { continue }
                let listing: Listing?
                if scope.isEmpty {
                    listing = packageListing(fs, payloadRoot: root)
                } else {
                    listing = (try? fs.inspectTree(at: root)).map { Listing($0) }
                }
                guard let listing else { continue }
                if !scope.isEmpty {
                    guard let value = fingerprint(fs, root: root, listing: listing) else { continue }
                    fingerprints[scope] = value
                }
                for (folder, names) in listing.folders {
                    let siblings = Array(names.keys)
                    let inShaderFixes = scope.isEmpty && folder.lowercased() == "shaderfixes"
                    for (name, size) in names {
                        guard size > 0, size <= Int64(maximumFileBytes),
                            next.entries.count < maximumFiles, total + size <= maximumTotalBytes,
                            let sourceFile = Self.sourceName(forCompiled: name, siblings: siblings,
                                inShaderFixes: inShaderFixes),
                            let compiled = try? SafeRelativePath(root.description + "/" + join(folder, name)),
                            let source = try? SafeRelativePath(root.description + "/" + join(folder, sourceFile)),
                            let compiledTime = modificationTime(fs, compiled),
                            let sourceTime = modificationTime(fs, source), sameTime(compiledTime, sourceTime),
                            let sourceDigest = digest(fs, source, size: names[sourceFile] ?? -1) else { continue }
                        let file = "\(next.entries.count).bin"
                        guard (try? fs.rename(from: compiled, to: SafeRelativePath(incomingFiles.description + "/" + file),
                            synchronizingParents: false)) != nil else { continue }
                        let path = join(folder, name)
                        next.entries.append(Entry(file: file, scope: scope, path: path, source: join(folder, sourceFile),
                            sourceDigest: sourceDigest, fingerprint: fingerprints[scope] ?? "", size: size))
                        replaced.insert(scope + "\u{0}" + path.lowercased())
                        total += size
                    }
                }
            }
            // Stored shaders this session did not produce stay, unless their
            // mod's shader sources changed since.
            if let oldFiles = try? SafeRelativePath(store.description + "/" + filesName) {
                for entry in previous.entries {
                    guard !Task.isCancelled, next.entries.count < maximumFiles, total + entry.size <= maximumTotalBytes,
                        !replaced.contains(entry.scope + "\u{0}" + entry.path.lowercased()),
                        fingerprints[entry.scope].map({ $0 == entry.fingerprint }) ?? true,
                        let from = try? SafeRelativePath(oldFiles.description + "/" + entry.file),
                        (try? fs.size(at: from)) == entry.size else { continue }
                    var kept = entry
                    kept.file = "\(next.entries.count).bin"
                    guard (try? fs.rename(from: from, to: SafeRelativePath(incomingFiles.description + "/" + kept.file),
                        synchronizingParents: false)) != nil else { continue }
                    replaced.insert(entry.scope + "\u{0}" + entry.path.lowercased())
                    next.entries.append(kept)
                    total += entry.size
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try fs.writeAtomically(try encoder.encode(next), to: SafeRelativePath(incoming.description + "/" + indexName))
            try? fs.removeItem(at: store)
            try fs.moveItem(at: incoming, to: store)
        } catch {
            try? fs.removeItem(at: incoming)
        }
    }
}
