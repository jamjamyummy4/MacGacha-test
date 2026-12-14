// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Darwin
import Foundation
import LauncherCore

/// Clones a whole mod folder with one APFS call instead of copying every byte.
/// A clone shares the source's data blocks, so a multi-gigabyte mod lands in a
/// launch session in well under a second and writes almost nothing to the SSD.
/// A later write to either side gets its own blocks; the library never changes.
///
/// The clone is made under a fresh hidden staging name next to the destination
/// and is published only after every item passes the same rules as a copy:
/// - the source tree first passes the ordinary mod scan (size and entry limits,
///   no links or special files, program files listed for skipping);
/// - every cloned item is a directory or a regular file with one link, owned by
///   this user, on the staging folder's volume, and matches that scan exactly
///   (names and sizes);
/// - each file is checked and normalized only through a descriptor it holds:
///   flags cleared, mode 0600 (folders 0700), every extended attribute removed,
///   no ACL, and its first bytes checked again for a program. Because the file
///   has one link, these changes can only reach the clone itself.
///
/// Anything unexpected (another volume, no clone support, a changed source, a
/// failed check) removes the staging folder and returns nil, and the caller
/// copies byte by byte as before. Only cancellation propagates.
enum ModSupportTreeClone {
    /// clonefile(2): CLONE_NOFOLLOW (0x1) never follows a source link and
    /// CLONE_NOOWNERCOPY (0x2) makes this user the owner. Without CLONE_ACL
    /// (0x4) no ACL is copied.
    private static let cloneFlags: UInt32 = 0x0001 | 0x0002
    /// Flags a file owner may clear: UF_NODUMP, UF_IMMUTABLE, UF_APPEND,
    /// UF_OPAQUE, UF_TRACKED and UF_HIDDEN. Any other flag (a compressed or
    /// dataless file, a system flag) means the clone is not used.
    private static let clearableFlags: UInt32 = 0x0000_0001 | 0x0000_0002 | 0x0000_0004
        | 0x0000_0008 | 0x0000_0040 | 0x0000_8000
    static let stagingPrefix = ".macgacha-clone-"

    static func clone(from source: ContainedFileSystem, sourceDirectory: SafeRelativePath,
        to destination: ContainedFileSystem, destinationDirectory: SafeRelativePath,
        limit: ModSupportConstants.Limits, executables: ExecutablePolicy) throws -> ModTreeScan? {
        guard let sourceName = sourceDirectory.components.last,
            isMissing(destination, destinationDirectory) else { return nil }
        let destinationParent = Array(destinationDirectory.components.dropLast())
        let stagingName = stagingPrefix + UUID().uuidString
        guard let staging = try? SafeRelativePath((destinationParent + [stagingName]).joined(separator: "/")) else {
            return nil
        }
        var cloned = false
        do {
            let scan = try ModSupportFileSystem.scanTree(source, root: sourceDirectory, validateModContent: true,
                limit: limit, executables: executables)
            let sourceParent = try pinned(source, Array(sourceDirectory.components.dropLast()))
            if !destinationParent.isEmpty {
                try destination.createDirectory(at: SafeRelativePath(destinationParent.joined(separator: "/")))
            }
            let targetParent = try pinned(destination, destinationParent)
            let status: Int32 = try sourceParent.withRootDirectoryDescriptor { from in
                try targetParent.withRootDirectoryDescriptor { to in
                    clonefileat(from, sourceName, to, stagingName, cloneFlags) == 0 ? 0 : errno
                }
            }
            // Removing a partial clone below covers every failed attempt.
            cloned = true
            guard status == 0 else { throw LauncherError.fileSystemFailure("Clone unavailable") }
            try normalize(destination, staging: staging, matching: scan)
            guard !Task.isCancelled else { throw LauncherError.cancelled }
            try destination.moveItem(at: staging, to: destinationDirectory)
            cloned = false
            return scan
        } catch {
            if cloned { removeStaging(destination, staging) }
            if Task.isCancelled { throw LauncherError.cancelled }
            // Renamed but not synchronized: a fallback copy cannot reuse the name.
            if !isMissing(destination, destinationDirectory) { throw error }
            return nil
        }
    }

    /// Clones a mod folder of the running session into a new session tree.
    /// That folder was checked and normalized when it was made and is what
    /// the game loads now, so it is cloned as it is. Returns false on anything
    /// unexpected (no clone support, missing folder), leaving nothing behind;
    /// the caller then copies the mod from the library.
    static func cloneSessionCopy(in fs: ContainedFileSystem, from source: SafeRelativePath,
        to destination: SafeRelativePath) -> Bool {
        guard let sourceName = source.components.last, let targetName = destination.components.last,
            (try? fs.itemType(at: source)) == .directory, isMissing(fs, destination),
            let sourceParent = try? pinned(fs, Array(source.components.dropLast())),
            let targetParent = try? pinned(fs, Array(destination.components.dropLast())) else { return false }
        let status: Int32? = try? sourceParent.withRootDirectoryDescriptor { from in
            try targetParent.withRootDirectoryDescriptor { to in
                clonefileat(from, sourceName, to, targetName, cloneFlags) == 0 ? 0 : errno
            }
        }
        if status == 0 { return true }
        if !isMissing(fs, destination) { removeStaging(fs, destination) }
        return false
    }

    /// Checks a cloned tree against the source scan and makes it an ordinary
    /// private tree. Throws on the first difference; the caller removes it.
    static func normalize(_ fs: ContainedFileSystem, staging: SafeRelativePath, matching scan: ModTreeScan) throws {
        guard let root = try fs.pinDirectoryIfPresent(at: staging) else { throw LauncherError.io("Clone is missing") }
        let device: dev_t = try root.withRootDirectoryDescriptor { fd in
            try normalizeDirectory(fd)
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw LauncherError.io("Cannot inspect clone") }
            return info.st_dev
        }
        let skipped = Set(scan.skipped)
        // Directories first, so a read-only source folder cannot block the
        // removal of a skipped program file or the attribute changes below.
        let entries = try root.inspectTree()
        var directories = 0
        for entry in entries where entry.type == .directory {
            guard scan.directories.contains(entry.path.description),
                let child = try root.pinDirectoryIfPresent(at: entry.path) else {
                throw LauncherError.unsafePath(entry.path.description)
            }
            try child.withRootDirectoryDescriptor { fd in
                try normalizeDirectory(fd, device: device)
            }
            directories += 1
        }
        var files = 0
        var removed = 0
        for entry in entries where entry.type != .directory {
            guard !Task.isCancelled else { throw LauncherError.cancelled }
            let relative = entry.path.description
            guard entry.type == .regularFile, entry.linkTarget == nil else { throw LauncherError.unsafePath(relative) }
            if skipped.contains(relative) {
                try root.removeFile(at: entry.path)
                removed += 1
                continue
            }
            guard let size = scan.files[relative] else { throw LauncherError.unsafePath(relative) }
            let handle = try root.openForReading(at: entry.path)
            defer { try? handle.close() }
            try normalizeFile(handle.fileDescriptor, name: entry.path.components.last!, size: size, device: device)
            files += 1
        }
        guard directories == scan.directories.count, files == scan.files.count, removed == skipped.count else {
            throw LauncherError.io("Mod source changed during import")
        }
    }

    private static func normalizeFile(_ fd: Int32, name: String, size: Int64, device: dev_t) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
            info.st_uid == geteuid(), info.st_dev == device, info.st_size == size else {
            throw LauncherError.unsafePath(name)
        }
        try clearFlags(fd, info.st_flags)
        guard fchmod(fd, 0o600) == 0 else { throw LauncherError.fileSystemFailure("Cannot set mod file permissions") }
        try removeAttributes(fd)
        // The scan read the source; this reads what will actually load.
        guard !ModSupportFileSystem.isExecutableName(name) else { throw LauncherError.io("Mods cannot contain executables") }
        var prefix = [UInt8](repeating: 0, count: 4)
        let count = prefix.withUnsafeMutableBytes { pread(fd, $0.baseAddress, 4, 0) }
        guard count >= 0 else { throw LauncherError.io("Cannot read mod file") }
        guard !ModSupportFileSystem.looksExecutable(Array(prefix.prefix(count))) else {
            throw LauncherError.io("Mods cannot contain executables")
        }
        var after = stat()
        guard fstat(fd, &after) == 0, after.st_nlink == 1, after.st_flags == 0, after.st_size == size,
            after.st_mode & 0o7777 == 0o600 else { throw LauncherError.unsafePath(name) }
    }

    private static func normalizeDirectory(_ fd: Int32, device: dev_t? = nil) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
            device == nil || info.st_dev == device else { throw LauncherError.unsafePath("clone folder") }
        try clearFlags(fd, info.st_flags)
        guard fchmod(fd, 0o700) == 0 else { throw LauncherError.fileSystemFailure("Cannot set mod folder permissions") }
        try removeAttributes(fd)
    }

    private static func clearFlags(_ fd: Int32, _ flags: UInt32) throws {
        guard flags != 0 else { return }
        guard flags & ~clearableFlags == 0, fchflags(fd, 0) == 0 else { throw LauncherError.unsafePath("clone flags") }
    }

    /// macOS protects this record of where a file came from; it may stay.
    static let provenanceAttribute = "com.apple.provenance"

    /// Removes every extended attribute (quarantine, Finder info, resource
    /// forks; provenance when macOS allows) and refuses an ACL.
    private static func removeAttributes(_ fd: Int32) throws {
        let names = try attributeNames(fd)
        for name in names {
            guard fremovexattr(fd, name, 0) == 0 || errno == ENOATTR || name == provenanceAttribute else {
                throw LauncherError.fileSystemFailure("Cannot remove mod attributes")
            }
        }
        if !names.isEmpty, try attributeNames(fd).contains(where: { $0 != provenanceAttribute }) {
            throw LauncherError.fileSystemFailure("Cannot remove mod attributes")
        }
        if let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
            _ = acl_free(UnsafeMutableRawPointer(acl))
            throw LauncherError.unsafePath("clone ACL")
        }
    }

    private static func attributeNames(_ fd: Int32) throws -> [String] {
        let length = flistxattr(fd, nil, 0, 0)
        guard length >= 0 else { throw LauncherError.fileSystemFailure("Cannot list mod attributes") }
        guard length > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: length)
        let read = flistxattr(fd, &buffer, length, 0)
        guard read >= 0 else { throw LauncherError.fileSystemFailure("Cannot list mod attributes") }
        return buffer.prefix(read).split(separator: 0).map { name in
            String(decoding: name.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    /// Best effort: a flag the clone inherited (immutable, append-only) would
    /// block removal, so clear it first, only on single-link items this user owns.
    private static func removeStaging(_ fs: ContainedFileSystem, _ staging: SafeRelativePath) {
        if let root = try? fs.pinDirectoryIfPresent(at: staging) {
            _ = try? root.withRootDirectoryDescriptor { fd in releaseFlags(fd, directory: true) }
            for entry in (try? root.inspectTree(allowingExternalHardLinks: true)) ?? [] {
                if entry.type == .directory {
                    if let child = try? root.pinDirectoryIfPresent(at: entry.path) {
                        _ = try? child.withRootDirectoryDescriptor { fd in releaseFlags(fd, directory: true) }
                    }
                } else if entry.type == .regularFile, let handle = try? root.openForReading(at: entry.path) {
                    releaseFlags(handle.fileDescriptor, directory: false)
                    try? handle.close()
                }
            }
        }
        try? fs.removeItem(at: staging)
    }

    private static func releaseFlags(_ fd: Int32, directory: Bool) {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), directory || info.st_nlink == 1,
            info.st_flags & clearableFlags != 0 else { return }
        _ = fchflags(fd, info.st_flags & ~clearableFlags)
        if directory, info.st_mode & 0o700 != 0o700 { _ = fchmod(fd, (info.st_mode & 0o777) | 0o700) }
    }

    private static func isMissing(_ fs: ContainedFileSystem, _ path: SafeRelativePath) -> Bool {
        do { return try fs.itemType(at: path) == nil } catch { return false }
    }

    private static func pinned(_ fs: ContainedFileSystem, _ components: [String]) throws -> ContainedFileSystem {
        if components.isEmpty { return try fs.pinRoot() }
        guard let child = try fs.pinDirectoryIfPresent(at: SafeRelativePath(components.joined(separator: "/"))) else {
            throw LauncherError.io("Folder is missing")
        }
        return child
    }
}
