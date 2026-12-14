// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

struct ModTreeScan {
    var files: [String: Int64] = [:]
    var directories: Set<String> = []
    var iniCount = 0
    var totalBytes: Int64 = 0
    var entries = 0
    /// Executable files left out (relative paths), with `.skip` only.
    var skipped: [String] = []
}

/// What a mod copy does with a file that is a program: reject the whole tree,
/// or leave the file out and list it. Either way it never reaches a library
/// or a launch session.
enum ExecutablePolicy: Sendable {
    case reject
    case skip
}

enum ModSupportFileSystem {
    private static let executableExtensions: Set<String> = [
        "app", "bat", "cmd", "com", "command", "cpl", "dll", "drv", "dylib", "exe",
        "msi", "ocx", "pif", "ps1", "psm1", "scr", "sh", "so", "sys",
    ]

    static let finderMetadataName = ".DS_Store"

    static func digest(_ fs: ContainedFileSystem, at path: SafeRelativePath) throws -> Digest {
        var hasher = StreamingHasher(.sha256)
        try fs.readFile(at: path) { hasher.update($0) }
        return hasher.finalize()
    }

    static func scanTree(_ fs: ContainedFileSystem, root: SafeRelativePath, validateModContent: Bool,
        limit: ModSupportConstants.Limits = .package, executables: ExecutablePolicy = .reject) throws -> ModTreeScan {
        var scan = ModTreeScan()
        try walk(fs, directory: root, root: root, depth: 0, validateModContent: validateModContent,
            scan: &scan, limit: limit, executables: executables)
        return scan
    }

    static func copyContents(from source: ContainedFileSystem, sourceDirectory: SafeRelativePath,
        to destination: ContainedFileSystem, destinationDirectory: SafeRelativePath,
        validateModContent: Bool, limit: ModSupportConstants.Limits = .mod, executables: ExecutablePolicy = .reject,
        skippingFinderMetadata: Bool = false,
        afterSourceValidation: ((ContainedFileSystem, SafeRelativePath) throws -> Void)? = nil) throws -> ModTreeScan {
        var scan = ModTreeScan()
        try copyDirectory(source, sourceDirectory, sourceDirectory, destination, destinationDirectory, depth: 0,
            validateModContent: validateModContent, scan: &scan, limit: limit, executables: executables,
            skippingFinderMetadata: skippingFinderMetadata, afterSourceValidation: afterSourceValidation)
        return scan
    }

    /// A mod copy that is cloned in one call when the volume allows it (see
    /// ModSupportTreeClone) and otherwise copied byte by byte. Always validates
    /// mod content. `cloned` says which happened.
    static func cloneOrCopyContents(from source: ContainedFileSystem, sourceDirectory: SafeRelativePath,
        to destination: ContainedFileSystem, destinationDirectory: SafeRelativePath,
        limit: ModSupportConstants.Limits = .mod, executables: ExecutablePolicy = .reject) throws
        -> (scan: ModTreeScan, cloned: Bool) {
        if let scan = try ModSupportTreeClone.clone(from: source, sourceDirectory: sourceDirectory,
            to: destination, destinationDirectory: destinationDirectory, limit: limit, executables: executables) {
            return (scan, true)
        }
        let scan = try copyContents(from: source, sourceDirectory: sourceDirectory, to: destination,
            destinationDirectory: destinationDirectory, validateModContent: true, limit: limit,
            executables: executables)
        return (scan, false)
    }

    private static func walk(_ fs: ContainedFileSystem, directory: SafeRelativePath, root: SafeRelativePath,
        depth: Int, validateModContent: Bool, scan: inout ModTreeScan, limit: ModSupportConstants.Limits,
        executables: ExecutablePolicy) throws {
        guard depth <= ModSupportConstants.maximumModDepth else { throw LauncherError.io("Mod directory is too deep") }
        for path in try fs.contentsOfDirectory(at: directory) {
            guard !Task.isCancelled else { throw LauncherError.cancelled }
            scan.entries += 1
            guard scan.entries <= limit.entries else { throw LauncherError.io("Mod tree has too many entries") }
            guard let type = try fs.itemType(at: path, allowingLeafSymlink: true) else { continue }
            switch type {
            case .directory:
                scan.directories.insert(try relativePath(path, under: root))
                try walk(fs, directory: path, root: root, depth: depth + 1,
                    validateModContent: validateModContent, scan: &scan, limit: limit, executables: executables)
            case .regularFile:
                let name = path.components.last!
                // One read of the first bytes decides both policies.
                if validateModContent, try isExecutableModFile(fs, path: path) {
                    guard executables == .skip else { throw LauncherError.io("Mods cannot contain executables") }
                    scan.skipped.append(try relativePath(path, under: root))
                    continue
                }
                guard let size = try fs.size(at: path), size >= 0 else {
                    throw LauncherError.io("Mod file size is invalid")
                }
                let relative = try relativePath(path, under: root)
                let (sum, overflow) = scan.totalBytes.addingReportingOverflow(size)
                guard !overflow, sum <= limit.bytes else {
                    throw LauncherError.fileTooLarge(path: "mod tree", limit: Int(clamping: limit.bytes))
                }
                scan.totalBytes = sum
                scan.files[relative] = size
                if validateModContent, name.lowercased().hasSuffix(".ini") { scan.iniCount += 1 }
            case .other:
                throw LauncherError.unsafePath(path.description)
            }
        }
    }

    private static func copyDirectory(_ source: ContainedFileSystem, _ sourceDirectory: SafeRelativePath,
        _ sourceRoot: SafeRelativePath, _ destination: ContainedFileSystem, _ destinationDirectory: SafeRelativePath,
        depth: Int, validateModContent: Bool, scan: inout ModTreeScan, limit: ModSupportConstants.Limits,
        executables: ExecutablePolicy, skippingFinderMetadata: Bool = false,
        afterSourceValidation: ((ContainedFileSystem, SafeRelativePath) throws -> Void)?) throws {
        guard depth <= ModSupportConstants.maximumModDepth else { throw LauncherError.io("Mod directory is too deep") }
        try destination.createDirectory(at: destinationDirectory)
        for path in try source.contentsOfDirectory(at: sourceDirectory) {
            guard !Task.isCancelled else { throw LauncherError.cancelled }
            scan.entries += 1
            guard scan.entries <= limit.entries else { throw LauncherError.io("Mod tree has too many entries") }
            let name = path.components.last!
            let target = try SafeRelativePath(destinationDirectory.description + "/" + name)
            switch try source.itemType(at: path, allowingLeafSymlink: true) {
            case .directory:
                try copyDirectory(source, path, sourceRoot, destination, target, depth: depth + 1,
                    validateModContent: validateModContent, scan: &scan, limit: limit, executables: executables,
                    skippingFinderMetadata: skippingFinderMetadata, afterSourceValidation: afterSourceValidation)
            case .regularFile:
                // Finder writes .DS_Store into any folder opened in it.
                if skippingFinderMetadata, name == finderMetadataName { continue }
                guard let size = try source.size(at: path), size >= 0 else {
                    throw LauncherError.io("Mod file size is invalid")
                }
                let (sum, overflow) = scan.totalBytes.addingReportingOverflow(size)
                guard !overflow, sum <= limit.bytes else {
                    throw LauncherError.fileTooLarge(path: "mod tree", limit: Int(clamping: limit.bytes))
                }
                if validateModContent, executables == .skip, try isExecutableModFile(source, path: path) {
                    scan.skipped.append(try relativePath(path, under: sourceRoot))
                    continue
                }
                if validateModContent { try validateRegularModFile(source, path: path) }
                try afterSourceValidation?(source, path)
                try copyFile(source, path, destination, target, size: size)
                // The source path is reopened for the copy, so validate the retained
                // target bytes instead of trusting the earlier source check.
                if validateModContent { try validateRegularModFile(destination, path: target) }
                scan.totalBytes = sum
                scan.files[try relativePath(path, under: sourceRoot)] = size
                if validateModContent, name.lowercased().hasSuffix(".ini") { scan.iniCount += 1 }
            case .other:
                throw LauncherError.unsafePath(path.description)
            case .none:
                throw LauncherError.io("Mod source changed during import")
            }
        }
    }

    /// Copies into a new, exclusively owned file. Cloning is deferred until a safe
    /// retained-descriptor implementation is available. The preference is retained
    /// for regression tests that ensure requesting it cannot bypass safe streaming.
    static func copyFile(_ source: ContainedFileSystem, _ sourcePath: SafeRelativePath,
        _ destination: ContainedFileSystem, _ destinationPath: SafeRelativePath, size: Int64,
        preferClone: Bool = false, afterCopy: (() throws -> Void)? = nil) throws {
        try ModSupportFileCopy.copy(source, sourcePath, destination, destinationPath, size: size,
            preferClone: preferClone, afterCopy: afterCopy)
    }

    private static func validateRegularModFile(_ fs: ContainedFileSystem, path: SafeRelativePath) throws {
        guard try !isExecutableModFile(fs, path: path) else {
            throw LauncherError.io("Mods cannot contain executables")
        }
    }

    /// A program by extension or by its first bytes (PE, ELF, Mach-O).
    static func isExecutableModFile(_ fs: ContainedFileSystem, path: SafeRelativePath) throws -> Bool {
        if isExecutableName(path.components.last!) { return true }
        let input = try fs.openForReading(at: path)
        defer { try? input.close() }
        let prefix = try input.read(upToCount: 4) ?? Data()
        return looksExecutable(Array(prefix))
    }

    static func isExecutableName(_ name: String) -> Bool {
        executableExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func looksExecutable(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 2 else { return false }
        if bytes[0] == 0x4D, bytes[1] == 0x5A { return true } // PE
        guard bytes.count >= 4 else { return false }
        let magic = [UInt8](bytes.prefix(4))
        if magic == [0x7F, 0x45, 0x4C, 0x46] { return true } // ELF
        return magic == [0xFE, 0xED, 0xFA, 0xCE] || magic == [0xCE, 0xFA, 0xED, 0xFE]
            || magic == [0xFE, 0xED, 0xFA, 0xCF] || magic == [0xCF, 0xFA, 0xED, 0xFE]
            || magic == [0xCA, 0xFE, 0xBA, 0xBE]
    }

    private static func relativePath(_ path: SafeRelativePath, under directory: SafeRelativePath) throws -> String {
        let prefix = directory.description + "/"
        guard path.description.hasPrefix(prefix) else { throw LauncherError.unsafePath(path.description) }
        return String(path.description.dropFirst(prefix.count))
    }
}

extension ModSupportConstants {
    struct Limits: Sendable {
        let entries: Int
        let bytes: Int64

        static let package = Limits(entries: ModPackageManifest.maximumFileCount,
            bytes: ModPackageManifest.maximumExpandedBytes)
        static let mod = Limits(entries: maximumModFiles, bytes: maximumModBytes)
        /// A whole managed library can hold many imported mods. Relocation still
        /// bounds entries and bytes so a hostile tree cannot exhaust the copy.
        static let library = Limits(entries: maximumModFiles * 20, bytes: maximumModBytes * 512)
    }
}
