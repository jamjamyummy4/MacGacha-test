// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
import RuntimeManager
import Synchronization

extension ModSupportStore {
    /// Copies an external archive into the private staging tree and validates the
    /// retained copy. Extraction and digest checks never reopen the mutable source.
    static func stageArchiveCopy(source: URL, to destination: SafeRelativePath,
        fs: ContainedFileSystem, expectedSize: Int64?, limit: Int64) throws {
        guard source.isFileURL, source.path.hasPrefix("/"), !source.lastPathComponent.isEmpty else {
            throw LauncherError.io("Mod archive must be a local file")
        }
        let name = source.lastPathComponent
        let sourceFS = try ContainedFileSystem(root: source.deletingLastPathComponent())
        let sourcePath = try SafeRelativePath(name)
        guard try sourceFS.itemType(at: sourcePath) == .regularFile,
            let sourceSize = try sourceFS.size(at: sourcePath) else {
            throw LauncherError.io("Mod archive is missing")
        }
        if let expectedSize, sourceSize != expectedSize {
            throw LauncherError.sizeMismatch(path: name, expected: expectedSize, actual: sourceSize)
        }
        guard sourceSize <= limit else {
            throw LauncherError.fileTooLarge(path: name, limit: Int(clamping: limit))
        }
        let input = try sourceFS.openForReading(at: sourcePath)
        defer { try? input.close() }
        let output = try fs.openForWriting(at: destination, truncate: true)
        var copied: Int64 = 0
        do {
            while true {
                guard !Task.isCancelled else { throw LauncherError.cancelled }
                let data = try autoreleasepool { try input.read(upToCount: 65_536) ?? Data() }
                if data.isEmpty { break }
                let (sum, overflow) = copied.addingReportingOverflow(Int64(data.count))
                let bound = expectedSize ?? sourceSize
                guard !overflow, sum <= limit, sum <= bound else {
                    throw LauncherError.sizeMismatch(path: name, expected: bound, actual: sum)
                }
                try output.write(contentsOf: data)
                copied = sum
            }
        } catch {
            try? output.close()
            throw error
        }
        try output.close()
        let expected = expectedSize ?? sourceSize
        guard copied == expected else {
            throw LauncherError.sizeMismatch(path: name, expected: expected, actual: copied)
        }
        try fs.fullSync(at: destination)
    }

    static func verifyArchive(manifest: ModPackageManifest, archive: SafeRelativePath,
        fs: ContainedFileSystem) throws {
        let name = archive.components.last!
        guard try fs.itemType(at: archive) == .regularFile, let size = try fs.size(at: archive) else {
            throw LauncherError.io("Mod package archive is missing")
        }
        guard size == manifest.archiveSize else {
            throw LauncherError.sizeMismatch(path: name,
                expected: manifest.archiveSize, actual: size)
        }
        let digest = try ModSupportFileSystem.digest(fs, at: archive)
        let expected = try Digest(algorithm: .sha256, hex: manifest.archiveSHA256)
        guard digest == expected else {
            throw LauncherError.digestMismatch(path: name,
                expected: manifest.archiveSHA256, actual: digest.hex)
        }
    }

    static func verifyExtractedPackage(manifest: ModPackageManifest, layout: ModSupportLayout,
        stagedName: String) throws {
        let fs = try ContainedFileSystem(root: layout.staging)
        let root = try SafeRelativePath(stagedName)
        let scan = try ModSupportFileSystem.scanTree(fs, root: root, validateModContent: false,
            limit: .package)
        let declared = Set(manifest.files.map(\.path))
        guard declared == Set(scan.files.keys) else {
            throw LauncherError.io(scan.files.count < declared.count
                ? "Mod package is missing declared files" : "Mod package contains undeclared files")
        }
        guard impliedDirectories(declared) == scan.directories else {
            throw LauncherError.io("Mod package contains undeclared directories")
        }
        for file in manifest.files {
            let path = try SafeRelativePath(root.description + "/" + file.path)
            guard scan.files[file.path] == file.size else {
                throw LauncherError.sizeMismatch(path: file.path, expected: file.size,
                    actual: scan.files[file.path] ?? -1)
            }
            let digest = try ModSupportFileSystem.digest(fs, at: path)
            let expected = try Digest(algorithm: .sha256, hex: file.sha256)
            guard digest == expected else {
                throw LauncherError.digestMismatch(path: file.path, expected: file.sha256, actual: digest.hex)
            }
        }
    }

    /// Archive types a mod can be imported from.
    static let modArchiveExtensions: Set<String> = ["zip", "rar", "7z"]

    /// Where the mod starts inside an extracted archive or folder. Archives
    /// either hold the mod's files directly or wrap them in one or more
    /// folders (often named after the character): while a level has no INI
    /// file of its own and exactly one folder, the mod is inside that folder.
    /// macOS's `__MACOSX` and `.DS_Store` entries don't count.
    static func modRoot(in fs: ContainedFileSystem, at root: SafeRelativePath) throws
        -> (path: SafeRelativePath, wrappers: [String]) {
        var path = root
        var wrappers: [String] = []
        for _ in 0..<8 {
            let children = try fs.contentsOfDirectory(at: path).filter {
                let name = $0.components.last!
                return name != "__MACOSX" && name != ".DS_Store" && !name.hasPrefix("._")
            }
            var directories: [SafeRelativePath] = []
            var hasINI = false
            for child in children {
                switch try fs.itemType(at: child, allowingLeafSymlink: true) {
                case .directory: directories.append(child)
                case .regularFile: if child.components.last!.lowercased().hasSuffix(".ini") { hasINI = true }
                default: break
                }
            }
            guard !hasINI, directories.count == 1,
                children.allSatisfy({ child in
                    // Only a readme or an image beside the folder.
                    child == directories[0] || !child.components.last!.lowercased().hasSuffix(".ini")
                }) else { break }
            path = directories[0]
            wrappers.append(path.components.last!)
        }
        return (path, wrappers)
    }

    /// An archive's mod is named after the folder it is wrapped in, as its
    /// author named it, unless that folder is only a character's name
    /// ("Firefly"); then, and for unwrapped archives, after the archive.
    static func importedModName(archiveName: String, wrappers: [String], coreName: String) -> String {
        guard let inner = wrappers.last else { return archiveName }
        let words = ModCharacterCatalog.words(inner)
        let bare = ModCharacterCatalog.characters(forCoreName: coreName).contains { $0.spellings.contains(words) }
        return bare ? archiveName : inner
    }

    /// "Archive.zip / Wrapper / Inner": each part checked on its own (a
    /// display name can't hold "/"), at most 600 bytes; nil when none is valid.
    static func importOrigin(_ parts: [String]) -> String? {
        var kept: [String] = []
        for part in parts.compactMap(validateDisplayName) {
            guard (kept + [part]).joined(separator: " / ").utf8.count <= 600 else { break }
            kept.append(part)
        }
        return kept.isEmpty ? nil : kept.joined(separator: " / ")
    }

    /// Removes macOS's `__MACOSX` folders, `._` resource-fork files and
    /// `.DS_Store` files from a staged import. 3DMigoto would read a
    /// `._name.ini` as a broken INI. True when anything was removed.
    static func removeMacMetadata(in fs: ContainedFileSystem, at root: SafeRelativePath) throws -> Bool {
        var removed = false
        let entries = try fs.inspectTree(at: root)
        let folders = entries.filter { $0.type == .directory && $0.path.components.last == "__MACOSX" }
        for folder in folders {
            try fs.removeItem(at: SafeRelativePath(root.description + "/" + folder.path.description))
            removed = true
        }
        for entry in entries where entry.type == .regularFile {
            let name = entry.path.components.last!
            guard name.hasPrefix("._") || name == ".DS_Store",
                !folders.contains(where: { entry.path.description.hasPrefix($0.path.description + "/") }) else { continue }
            try fs.removeItem(at: SafeRelativePath(root.description + "/" + entry.path.description))
            removed = true
        }
        return removed
    }

    static func importMod(source: URL, layout: ModSupportLayout,
        runner: any ProcessRunner, fileOps: any FileOps, into group: String? = nil) async throws -> ModImportResult {
        guard source.isFileURL, source.path.hasPrefix("/"), !source.lastPathComponent.isEmpty else {
            throw LauncherError.io("Mod import must be a local folder or ZIP archive")
        }
        let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
        var state = try loadState(layout: layout, fs: fs)
        let sourceFS = try ContainedFileSystem(root: source.deletingLastPathComponent())
        let sourcePath = try SafeRelativePath(source.lastPathComponent)
        guard let type = try sourceFS.itemType(at: sourcePath, allowingLeafSymlink: true) else {
            throw LauncherError.io("Mod import source is missing")
        }
        try layout.ensureDirectories(fs, includeMods: state.modsDirectory == nil)
        let library = try libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
        let importName = "import-\(UUID().uuidString)"
        let importRoot = layout.stagingPath(importName)
        defer { try? fs.removeItem(at: importRoot) }

        let modPath: SafeRelativePath
        var name: String
        var fileCount: Int
        var skipped: [String] = []
        var wrappers: [String] = []
        switch type {
        case .directory:
            name = sourcePath.components.last!
            let staged = try SafeRelativePath(importRoot.description + "/mod")
            let scan = try ModSupportFileSystem.cloneOrCopyContents(from: sourceFS, sourceDirectory: sourcePath,
                to: fs, destinationDirectory: staged, limit: .mod, executables: .skip).scan
            guard scan.iniCount > 0 else { throw LauncherError.io("Mod package contains no INI file") }
            let removed = try removeMacMetadata(in: fs, at: staged)
            // A folder keeps the name it was imported under; wrapper folders
            // inside it are kept in `origin` for sorting.
            let root = try modRoot(in: fs, at: staged)
            wrappers = root.wrappers
            if root.path != staged || removed {
                let rescan = try ModSupportFileSystem.scanTree(fs, root: root.path, validateModContent: true,
                    limit: .mod, executables: .skip)
                guard rescan.iniCount > 0 else { throw LauncherError.io("Mod package contains no INI file") }
                fileCount = rescan.files.count
                skipped = rescan.skipped
            } else {
                fileCount = scan.files.count
                skipped = scan.skipped
            }
            modPath = root.path
        case .regularFile:
            let fileExtension = (sourcePath.components.last! as NSString).pathExtension.lowercased()
            guard modArchiveExtensions.contains(fileExtension) else {
                throw LauncherError.io("Mod import supports folders and ZIP, RAR or 7z archives")
            }
            let archivePath = try SafeRelativePath(importRoot.description + "/source." + fileExtension)
            try stageArchiveCopy(source: source, to: archivePath, fs: fs, expectedSize: nil,
                limit: ModSupportConstants.maximumModBytes)
            let extracted = try SafeRelativePath(importRoot.description + "/extracted")
            let extractor = ArchiveExtractor(runner: runner,
                maxExpandedBytes: ModSupportConstants.maximumModBytes,
                maxEntries: ModSupportConstants.maximumModFiles)
            try await extractor.extractModArchive(archivePath.resolved(against: layout.root),
                into: extracted.resolved(against: layout.root))
            _ = try removeMacMetadata(in: fs, at: extracted)
            let root = try modRoot(in: fs, at: extracted)
            wrappers = root.wrappers
            modPath = root.path
            name = importedModName(archiveName: source.deletingPathExtension().lastPathComponent,
                wrappers: root.wrappers, coreName: layout.profile.coreName)
            let scan = try ModSupportFileSystem.scanTree(fs, root: modPath, validateModContent: true,
                limit: .mod, executables: .skip)
            guard scan.iniCount > 0 else { throw LauncherError.io("Mod package contains no INI file") }
            fileCount = scan.files.count
            skipped = scan.skipped
        case .other:
            throw LauncherError.unsafePath(sourcePath.description)
        }

        guard let validatedName = validateDisplayName(name) else {
            throw LauncherError.io("Mod name is invalid")
        }
        name = validatedName
        let id = stableModID(for: name)
        var folder: String?
        if let group {
            guard let existing = state.folders?.first(where: { foldedName($0) == foldedName(group) }) else {
                throw LauncherError.io("Mod folder is missing")
            }
            // Inside a mod folder the mod's folder is named like the mod.
            folder = existing + "/" + (isDisabledByName(name) ? id : name)
        }
        let destination = try SafeRelativePath(folder ?? id)
        guard !state.mods.contains(where: { foldedName($0.name) == foldedName(name) }),
            !state.mods.contains(where: { $0.id == id }), !state.hasGroup(id),
            try library.itemType(at: destination) == nil else {
            throw LauncherError.io("A mod with this name is already imported")
        }
        do {
            let scan = try ModSupportFileSystem.cloneOrCopyContents(from: fs, sourceDirectory: modPath,
                to: library, destinationDirectory: destination, limit: .mod, executables: .skip).scan
            guard scan.files.count == fileCount else {
                throw LauncherError.io("Mod source changed during import")
            }
            try library.synchronizeTree(at: destination)
            // A folder named DISABLED… is one 3DMigoto would skip; it stays off.
            var mod = ModSupportState.Mod(id: id, name: name, enabled: !isDisabledByName(id), fileCount: fileCount,
                folder: folder)
            // The archive or folder name and the folders it wrapped the mod in
            // often name the character; the sorter reads them.
            mod.origin = importOrigin([source.lastPathComponent] + wrappers)
            state.mods.append(mod)
            try saveState(state, layout: layout, fs: fs)
            return ModImportResult(name: name, skippedFiles: skipped)
        } catch {
            // This destination was absent before this import. A failed copy is
            // unpublished and must not block a later retry of the same mod.
            try? library.removeItem(at: destination)
            throw error
        }
    }

    static func payloadDirectory(for manifest: ModPackageManifest) throws -> SafeRelativePath? {
        let payload = try SafeRelativePath(manifest.payloadPath)
        let components = Array(payload.components.dropLast())
        return components.isEmpty ? nil : try SafeRelativePath(components.joined(separator: "/"))
    }

    static func copyPackage(manifest: ModPackageManifest, layout: ModSupportLayout,
        fs: ContainedFileSystem, sessionPath: SafeRelativePath) throws {
        let version = manifest.version
        let sourceFS = try ContainedFileSystem(root: layout.versions)
        let versionPath = try SafeRelativePath(version)
        // Finder's .DS_Store files (from browsing the installed package) are
        // left out; every declared file is still checked below.
        _ = try ModSupportFileSystem.copyContents(from: sourceFS, sourceDirectory: versionPath,
            to: fs, destinationDirectory: sessionPath, validateModContent: false, limit: .package,
            skippingFinderMetadata: true)
        let scan = try ModSupportFileSystem.scanTree(fs, root: sessionPath, validateModContent: false,
            limit: .package)
        let declared = Set(manifest.files.map(\.path))
        guard declared == Set(scan.files.keys),
            impliedDirectories(declared) == scan.directories else {
            throw LauncherError.io("The installed mod package has changed")
        }
        for file in manifest.files {
            let path = try SafeRelativePath(sessionPath.description + "/" + file.path)
            guard scan.files[file.path] == file.size else {
                throw LauncherError.sizeMismatch(path: file.path, expected: file.size,
                    actual: scan.files[file.path] ?? -1)
            }
            let digest = try ModSupportFileSystem.digest(fs, at: path)
            let expected = try Digest(algorithm: .sha256, hex: file.sha256)
            guard digest == expected else {
                throw LauncherError.digestMismatch(path: file.path, expected: file.sha256, actual: digest.hex)
            }
        }
    }

    /// Copies every enabled mod into `modsPath` under its stable ID and applies
    /// the compatibility pass to the copies only (with the DXMT edits when
    /// `runtimeBundleID` is a DXMT runtime).
    ///
    /// Mods are prepared in parallel: each is its own folder, and the work is
    /// mostly file-system calls. With `reusing`, the report and Mods folder of
    /// the running session, a mod whose library folder has the same
    /// fingerprint as when that copy was made is cloned from the session
    /// instead of copied and checked again, so a live apply only does the
    /// work for the mods that changed.
    @discardableResult
    static func copyEnabledMods(state: ModSupportState, library: ContainedFileSystem,
        fs: ContainedFileSystem, modsPath: SafeRelativePath, libraryNamespaces: Set<String> = [],
        runtimeBundleID: String? = nil,
        reusing previous: (report: ModSessionReport, modsPath: SafeRelativePath)? = nil) throws -> ModSessionReport {
        let dxmt = runtimeBundleID.map { ModSupportConstants.experimentalRuntimeBundleIDs.contains($0) } ?? false
        try fs.createDirectory(at: modsPath)
        // 3DMigoto skips a DISABLED… folder, so such a mod never loads.
        let enabled = state.mods.filter { $0.enabled && !isDisabledByName($0.folderPath) }
        for mod in enabled {
            guard try library.itemType(at: SafeRelativePath(mod.folderPath)) == .directory else {
                throw LauncherError.io("An enabled mod is missing")
            }
        }
        var earlier: [String: ModSessionReport.Mod] = [:]
        if let previous, previous.report.runtimeBundleID == runtimeBundleID {
            for mod in previous.report.mods where mod.source != nil { earlier[mod.id] = mod }
        }
        let job = SessionCopyJob(library: library, fs: fs, modsPath: modsPath,
            libraryNamespaces: libraryNamespaces, dxmt: dxmt, earlier: earlier, earlierPath: previous?.modsPath)
        let results = Mutex([Result<PreparedSessionMod, any Error>?](repeating: nil, count: enabled.count))
        let stop = Mutex(false)
        // The calling thread takes part, so it sees this task's cancellation.
        DispatchQueue.concurrentPerform(iterations: enabled.count) { index in
            if Task.isCancelled { stop.withLock { $0 = true } }
            guard !stop.withLock({ $0 }) else { return }
            let result = Result { try job.prepare(enabled[index]) }
            if case .failure = result { stop.withLock { $0 = true } }
            results.withLock { $0[index] = result }
        }
        guard !Task.isCancelled else { throw LauncherError.cancelled }
        var report = ModSessionReport()
        report.runtimeBundleID = runtimeBundleID
        var timing = ModSessionReport.Timing()
        var checks: [(name: String, seconds: Double)] = []
        for result in results.withLock({ $0 }) {
            // A mod skipped after another failed has no result; the failure is thrown.
            guard let result else { continue }
            let prepared = try result.get()
            timing.copySeconds += prepared.copySeconds
            timing.checkSeconds += prepared.checkSeconds
            // A reused copy had no check this time.
            if prepared.checkSeconds > 0 { checks.append((prepared.report.name, prepared.checkSeconds)) }
            report.mods.append(prepared.report)
        }
        guard report.mods.count == enabled.count else { throw LauncherError.cancelled }
        timing.slowestChecks = checks.sorted { $0.seconds > $1.seconds }.prefix(5)
            .map { "\($0.name): \(String(format: "%.3f", $0.seconds)) s" }
        report.timing = timing
        return report
    }

    struct PreparedSessionMod: Sendable {
        var report: ModSessionReport.Mod
        var copySeconds: Double
        var checkSeconds: Double
    }

    /// One mod's session copy, safe to run for several mods at once: every
    /// mod writes only its own `modsPath/<id>` folder.
    struct SessionCopyJob: Sendable {
        let library: ContainedFileSystem
        let fs: ContainedFileSystem
        let modsPath: SafeRelativePath
        let libraryNamespaces: Set<String>
        let dxmt: Bool
        let earlier: [String: ModSessionReport.Mod]
        let earlierPath: SafeRelativePath?

        func prepare(_ mod: ModSupportState.Mod) throws -> PreparedSessionMod {
            let clock = ContinuousClock()
            let sourcePath = try SafeRelativePath(mod.folderPath)
            let destination = try SafeRelativePath(modsPath.description + "/" + mod.id)
            // Taken before copying: an edit during the copy changes it, so a
            // later apply copies the mod again rather than trusting this copy.
            let source = try? library.treeFingerprint(at: sourcePath)
            let copyStart = clock.now
            if let source, var reused = earlier[mod.id], reused.source == source, let earlierPath,
                let from = try? SafeRelativePath(earlierPath.description + "/" + mod.id),
                ModSupportTreeClone.cloneSessionCopy(in: fs, from: from, to: destination) {
                reused.name = mod.name
                return PreparedSessionMod(report: reused,
                    copySeconds: ModSessionReport.Timing.seconds(clock.now - copyStart), checkSeconds: 0)
            }
            // A clone shares the library's blocks: no data is written for it.
            let (scan, cloned) = try ModSupportFileSystem.cloneOrCopyContents(from: library,
                sourceDirectory: sourcePath, to: fs, destinationDirectory: destination, limit: .mod,
                executables: .skip)
            guard scan.iniCount > 0 else { throw LauncherError.io("An enabled mod contains no INI file") }
            let checkStart = clock.now
            // Only this session's copy changes; see ModSupportSessionCompat.
            var compat = try ModSupportSessionCompat.apply(fs: fs, modDirectory: destination,
                id: mod.id, name: mod.name, libraryNamespaces: libraryNamespaces, dxmt: dxmt)
            compat.skippedFiles = Array(scan.skipped.prefix(ModSupportSessionCompat.maximumListedProblems))
            compat.cloned = cloned
            compat.source = source
            return PreparedSessionMod(report: compat,
                copySeconds: ModSessionReport.Timing.seconds(checkStart - copyStart),
                checkSeconds: ModSessionReport.Timing.seconds(clock.now - checkStart))
        }
    }

    static func configureD3DX(fs: ContainedFileSystem, sessionPath: SafeRelativePath,
        payloadDirectory: SafeRelativePath?, backend: String, target: String,
        settings: ModD3DXSettings? = nil) throws {
        let prefix = payloadDirectory.map { $0.description + "/" } ?? ""
        let path = try SafeRelativePath(sessionPath.description + "/" + prefix + "d3dx.ini")
        var contents: String?
        if let type = try fs.itemType(at: path) {
            guard type == .regularFile else { throw LauncherError.unsafePath(path.description) }
            let data = try fs.readFile(at: path, maxBytes: ModSupportConstants.maximumSettingsTextBytes)
            guard let text = String(data: data, encoding: .utf8) else {
                throw LauncherError.io("d3dx.ini is not UTF-8")
            }
            contents = text
        }
        var ini = D3DXIni(contents)
        try ini.set(section: "Loader", key: "target", value: target)
        try ini.set(section: "Loader", key: "loader", value: "hook-runner.exe")
        try ini.set(section: "System", key: "proxy_d3d11", value: backend)
        try ini.addIfMissing(section: "Include", key: "include_recursive", value: "Mods")
        // Relative to the session payload, which is where the cache is seeded.
        try settings?.apply(to: &ini, cacheDirectory: "ShaderCache")
        guard let data = ini.rendered().data(using: .utf8) else {
            throw LauncherError.io("Cannot encode d3dx.ini")
        }
        try fs.writeAtomically(data, to: path)
    }

    // MARK: - Native proxy snapshots

    /// The shipped model importer core include (ZZMI or GIMI) and mods folder a
    /// native snapshot must load.
    /// The package's own library folder inside a payload root.
    static func librariesPath(payloadRoot: SafeRelativePath, coreName: String) throws -> SafeRelativePath {
        try SafeRelativePath(payloadRoot.description + "/Core/" + coreName + "/Libraries")
    }

    static func nativeCoreInclude(coreName: String) -> String { "Core\\\(coreName)\\main.ini" }
    static let nativeModsInclude = "Mods"
    static func nativeRequiredFiles(coreName: String) -> [String] {
        ["d3d11.dll", "d3dcompiler_47.dll", "d3dx.ini", "Core/\(coreName)/main.ini"]
    }
    static func nativeRequiredDirectories(coreName: String) -> [String] { ["Core", "Core/\(coreName)", "Mods"] }

    static func validateSessionDriveLetter(_ letter: String) throws {
        guard letter.utf8.count == 1, let byte = letter.utf8.first, (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte),
            letter != "C", letter != "Z" else {
            throw LauncherError.io("Invalid mod session drive letter")
        }
    }

    /// The game-visible payload folder of this session through the session drive,
    /// for example `M:\<session UUID>\payload`.
    static func sessionDrivePayloadPath(letter: String, sessionName: String,
        payloadDirectory: SafeRelativePath?) throws -> String {
        try validateSessionDriveLetter(letter)
        guard isCanonicalSessionName(sessionName) else { throw LauncherError.unsafePath(sessionName) }
        return ([letter + ":", sessionName] + (payloadDirectory?.components ?? [])).joined(separator: "\\")
    }

    /// Verifies the copied snapshot (never the installed package) holds every
    /// file the game loads natively as real files and directories. Symlinks fail
    /// closed through `itemType`.
    static func verifyNativeSnapshot(manifest: ModPackageManifest, fs: ContainedFileSystem,
        sessionPath: SafeRelativePath, payloadDirectory: SafeRelativePath?, coreName: String) throws {
        guard try SafeRelativePath(manifest.payloadPath).components.last == "d3d11.dll" else {
            throw LauncherError.io("The native mod payload must be d3d11.dll")
        }
        let prefix = sessionPath.description + "/" + (payloadDirectory.map { $0.description + "/" } ?? "")
        for directory in nativeRequiredDirectories(coreName: coreName) {
            guard try fs.itemType(at: SafeRelativePath(prefix + directory)) == .directory else {
                throw LauncherError.io("The mod package is missing \(directory) for native loading")
            }
        }
        for file in nativeRequiredFiles(coreName: coreName) {
            guard try fs.itemType(at: SafeRelativePath(prefix + file)) == .regularFile else {
                throw LauncherError.io("The mod package is missing \(file) for native loading")
            }
        }
    }

    /// Native loading edits only this session's `d3dx.ini` copy. The shipped
    /// deferred core and mods includes must already be present and unambiguous;
    /// a package that differs is refused rather than repaired.
    static func configureNativeD3DX(fs: ContainedFileSystem, sessionPath: SafeRelativePath,
        payloadDirectory: SafeRelativePath?, backend: String, target: String,
        windowsPayloadDirectory: String, coreName: String, settings: ModD3DXSettings? = nil) throws {
        let prefix = payloadDirectory.map { $0.description + "/" } ?? ""
        let path = try SafeRelativePath(sessionPath.description + "/" + prefix + "d3dx.ini")
        guard try fs.itemType(at: path) == .regularFile else { throw LauncherError.unsafePath(path.description) }
        let data = try fs.readFile(at: path, maxBytes: ModSupportConstants.maximumSettingsTextBytes)
        guard let text = String(data: data, encoding: .utf8) else {
            throw LauncherError.io("d3dx.ini is not UTF-8")
        }
        // Swift treats CRLF as one Character, so edit LF-normalized lines and
        // restore the package's own line endings afterwards.
        let crlf = text.contains("\r\n")
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        try verifyNativeIncludes(normalized, coreName: coreName)
        guard !windowsPayloadDirectory.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw LauncherError.io("Invalid mod session path")
        }
        var ini = D3DXIni(normalized)
        try ini.set(section: "Loader", key: "target", value: target)
        try ini.set(section: "Loader", key: "check_target_even_without_loader", value: "1")
        try ini.set(section: "System", key: "proxy_d3d11", value: backend)
        // Load includes during native initialization so VertexLimitRaise hashes
        // register before buffers created ahead of the first Present.
        try ini.set(section: "System", key: "skip_early_includes_load", value: "0")
        try ini.set(section: "Include", key: "user_config", value: windowsPayloadDirectory + "\\d3dx_user.ini")
        try ini.set(section: "Rendering", key: "override_directory", value: windowsPayloadDirectory + "\\ShaderFixes")
        try ini.set(section: "Rendering", key: "cache_directory", value: windowsPayloadDirectory + "\\ShaderCache")
        try settings?.apply(to: &ini, cacheDirectory: nil)
        let output = crlf ? ini.rendered().replacingOccurrences(of: "\n", with: "\r\n") : ini.rendered()
        guard let rendered = output.data(using: .utf8) else {
            throw LauncherError.io("Cannot encode d3dx.ini")
        }
        try fs.writeAtomically(rendered, to: path)
    }

    /// Exactly one active `include` of the shipped core and one active
    /// `include_recursive` of `Mods`; any other value is a conflict.
    static func verifyNativeIncludes(_ text: String, coreName: String) throws {
        let entries = activeEntries(text, section: "Include")
        func values(_ key: String) -> [String] {
            entries.filter { $0.key.caseInsensitiveCompare(key) == .orderedSame }
                .map { $0.value.replacingOccurrences(of: "/", with: "\\") }
        }
        let core = values("include"), mods = values("include_recursive")
        guard core.count == 1, core[0].caseInsensitiveCompare(nativeCoreInclude(coreName: coreName)) == .orderedSame else {
            throw LauncherError.io(core.isEmpty ? "d3dx.ini does not include the \(coreName) core"
                : "d3dx.ini has conflicting core includes")
        }
        guard mods.count == 1, mods[0].caseInsensitiveCompare(nativeModsInclude) == .orderedSame else {
            throw LauncherError.io(mods.isEmpty ? "d3dx.ini does not include the Mods folder"
                : "d3dx.ini has conflicting Mods includes")
        }
    }

    /// Uncommented `key = value` lines of one section of LF-normalized text.
    static func activeEntries(_ text: String, section: String) -> [(key: String, value: String)] {
        var inSection = false
        var result: [(key: String, value: String)] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r")))
            if line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                let name = line[line.index(after: line.startIndex)..<close]
                inSection = name.caseInsensitiveCompare(section) == .orderedSame
                continue
            }
            guard inSection, !line.isEmpty, !line.hasPrefix(";"), !line.hasPrefix("#"),
                let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { result.append((key, value)) }
        }
        return result
    }

    static func impliedDirectories(_ files: Set<String>) -> Set<String> {
        var result: Set<String> = []
        for file in files {
            let components = file.split(separator: "/")
            guard components.count > 1 else { continue }
            for count in 1..<components.count {
                result.insert(components.prefix(count).joined(separator: "/"))
            }
        }
        return result
    }

    static func sessionFile(_ relative: String, sessionPath: SafeRelativePath) throws -> SafeRelativePath {
        try SafeRelativePath(sessionPath.description + "/" + relative)
    }
}
