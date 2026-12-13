// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Darwin
import Foundation
import LauncherCore
@testable import ModSupport
import Testing

// Synthetic fixtures only: every file lives in a per-test temporary root.

private func clonesOnThisVolume(_ root: URL) throws -> Bool {
    let probe = root.appendingPathComponent("probe-\(UUID().uuidString)")
    try writeFile(Data(repeating: 1, count: 4_096), to: probe)
    let copy = root.appendingPathComponent("probe-copy-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: probe); try? FileManager.default.removeItem(at: copy) }
    return clonefile(probe.path, copy.path, 0) == 0
}

/// Bytes of an APFS file not shared with another file: 0 for an untouched clone.
private func unsharedBytes(_ url: URL) throws -> Int64 {
    var list = attrlist()
    list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
    var buffer = [UInt8](repeating: 0, count: 64)
    guard getattrlist(url.path, &list, &buffer, buffer.count, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0 else {
        throw LauncherError.io("Cannot read private size")
    }
    return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
}

private func mode(_ url: URL) throws -> mode_t {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw LauncherError.io("Cannot inspect \(url.lastPathComponent)") }
    return info.st_mode & 0o7777
}

private func flags(_ url: URL) throws -> UInt32 {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw LauncherError.io("Cannot inspect \(url.lastPathComponent)") }
    return info.st_flags
}

/// Attribute names other than the provenance record macOS may protect.
private func attributes(_ url: URL) -> [String] {
    let length = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
    guard length > 0 else { return [] }
    var buffer = [CChar](repeating: 0, count: length)
    let read = listxattr(url.path, &buffer, length, XATTR_NOFOLLOW)
    guard read > 0 else { return [] }
    return buffer.prefix(read).split(separator: 0)
        .map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        .filter { $0 != ModSupportTreeClone.provenanceAttribute }
}

private struct TreeFixture {
    let root: URL
    let library: URL
    let libraryFS: ContainedFileSystem
    let session: URL
    let sessionFS: ContainedFileSystem
    let mod: URL

    init(root: URL) throws {
        self.root = root
        library = root.appendingPathComponent("library", isDirectory: true)
        session = root.appendingPathComponent("session", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: session.appendingPathComponent("Mods"), withIntermediateDirectories: true)
        libraryFS = try ContainedFileSystem(root: library)
        sessionFS = try ContainedFileSystem(root: session)
        mod = library.appendingPathComponent("mod", isDirectory: true)
        try writeFile(Data("[TextureOverride]\nhash = fixture\n".utf8), to: mod.appendingPathComponent("mod.ini"))
        try writeFile(Data(repeating: 9, count: 1_048_576), to: mod.appendingPathComponent("textures/large.dds"))
        try writeFile(Data("DDS fixture".utf8), to: mod.appendingPathComponent("textures/body.dds"))
    }

    func clone(to name: String = "Mods/mod") throws -> ModTreeScan? {
        try ModSupportTreeClone.clone(from: libraryFS, sourceDirectory: SafeRelativePath("mod"),
            to: sessionFS, destinationDirectory: SafeRelativePath(name), limit: .mod, executables: .skip)
    }

    func modsFolder() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: session.appendingPathComponent("Mods").path)) ?? []).sorted()
    }
}

@Test func aClonedModIsAPrivateOrdinaryTreeThatSharesTheLibrarysBlocks() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let fixture = try TreeFixture(root: root)
    guard try clonesOnThisVolume(root) else { return }
    let ini = fixture.mod.appendingPathComponent("mod.ini")
    let large = fixture.mod.appendingPathComponent("textures/large.dds")
    let body = fixture.mod.appendingPathComponent("textures/body.dds")
    let textures = fixture.mod.appendingPathComponent("textures")
    let quarantine = Array("0081;00000000;Fixture;".utf8)
    #expect(chmod(ini.path, 0o4755) == 0)
    #expect(setxattr(ini.path, "com.apple.quarantine", quarantine, quarantine.count, 0, 0) == 0)
    #expect(setxattr(textures.path, "com.example.fixture", quarantine, quarantine.count, 0, 0) == 0)
    #expect(chmod(body.path, 0o444) == 0)
    #expect(chflags(large.path, UInt32(UF_HIDDEN | UF_IMMUTABLE)) == 0)
    try writeFile(Data([0x4D, 0x5A, 0, 0]), to: fixture.mod.appendingPathComponent("tool.exe"))
    #expect(chmod(textures.path, 0o555) == 0)
    defer { _ = chmod(textures.path, 0o755); _ = chflags(large.path, 0) }

    let scan = try #require(try fixture.clone())
    #expect(scan.skipped == ["tool.exe"])
    #expect(scan.files.keys.sorted() == ["mod.ini", "textures/body.dds", "textures/large.dds"])
    #expect(fixture.modsFolder() == ["mod"])
    let copy = fixture.session.appendingPathComponent("Mods/mod")
    #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent("tool.exe").path))
    for relative in ["mod.ini", "textures/body.dds", "textures/large.dds"] {
        let url = copy.appendingPathComponent(relative)
        #expect(try mode(url) == 0o600, "\(relative)")
        #expect(try flags(url) == 0, "\(relative)")
        #expect(attributes(url).isEmpty, "\(relative)")
        #expect(try Data(contentsOf: url) == Data(contentsOf: fixture.mod.appendingPathComponent(relative)))
    }
    for folder in ["", "textures"] {
        let url = copy.appendingPathComponent(folder)
        #expect(try mode(url) == 0o700, "\(folder)")
        #expect(attributes(url).isEmpty, "\(folder)")
    }
    // No data was written for the clone.
    #expect(try unsharedBytes(copy.appendingPathComponent("textures/large.dds")) == 0)
    // The library keeps its own modes, flags and attributes.
    #expect(try mode(ini) == 0o4755)
    #expect(getxattr(ini.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
    #expect(try flags(large) & UInt32(UF_IMMUTABLE) != 0)
    #expect(FileManager.default.fileExists(atPath: fixture.mod.appendingPathComponent("tool.exe").path))

    // The game rewriting its session file leaves the library untouched.
    let handle = try FileHandle(forWritingTo: copy.appendingPathComponent("textures/large.dds"))
    try handle.write(contentsOf: Data("changed".utf8))
    try handle.close()
    #expect(try Data(contentsOf: large) == Data(repeating: 9, count: 1_048_576))
    // And the session tree stays removable.
    try FileManager.default.removeItem(at: copy)
}

@Test func aLinkInTheSourceFallsBackAndLeavesNothingBehind() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let fixture = try TreeFixture(root: root)
    try FileManager.default.createSymbolicLink(at: fixture.mod.appendingPathComponent("textures/link.dds"),
        withDestinationURL: root.appendingPathComponent("elsewhere.dds"))
    #expect(try fixture.clone() == nil)
    #expect(fixture.modsFolder().isEmpty)
}

@Test func anExistingDestinationIsNeverReplacedByAClone() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let fixture = try TreeFixture(root: root)
    try writeFile(Data("keep".utf8), to: fixture.session.appendingPathComponent("Mods/mod/keep.txt"))
    #expect(try fixture.clone() == nil)
    #expect(fixture.modsFolder() == ["mod"])
    #expect(try Data(contentsOf: fixture.session.appendingPathComponent("Mods/mod/keep.txt")) == Data("keep".utf8))
}

// The checks run on the cloned tree itself, so a source that changed between
// the scan and the clone is caught. Each case builds a "clone" by hand.
@Test func normalizationRejectsAnyDifferenceFromTheScan() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let fixture = try TreeFixture(root: root)
    let scan = try ModSupportFileSystem.scanTree(fixture.libraryFS, root: SafeRelativePath("mod"),
        validateModContent: true, limit: .mod, executables: .skip)
    let outside = root.appendingPathComponent("outside.txt")
    try writeFile(Data(repeating: 9, count: 1_048_576), to: outside)
    #expect(chmod(outside.path, 0o644) == 0)

    func staged(_ change: (URL) throws -> Void) throws -> Bool {
        let name = "Mods/.macgacha-clone-\(UUID().uuidString)"
        let url = fixture.session.appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixture.mod, to: url)
        try change(url)
        do {
            try ModSupportTreeClone.normalize(fixture.sessionFS, staging: SafeRelativePath(name), matching: scan)
            return true
        } catch { return false }
    }

    #expect(try staged { _ in })
    #expect(try !staged { try writeFile(Data("new".utf8), to: $0.appendingPathComponent("extra.dds")) })
    #expect(try !staged { try writeFile(Data("grown".utf8), to: $0.appendingPathComponent("textures/body.dds")) })
    #expect(try !staged { try FileManager.default.removeItem(at: $0.appendingPathComponent("mod.ini")) })
    // Same size as the scanned file, but now a program.
    #expect(try !staged { try writeFile(Data([0x4D, 0x5A, 0x90, 0]) + Data("DDS fix".utf8),
        to: $0.appendingPathComponent("textures/body.dds")) })
    #expect(try !staged { try FileManager.default.createDirectory(at: $0.appendingPathComponent("more"),
        withIntermediateDirectories: false) })
    // A name linked to a file outside the clone is refused before any change.
    #expect(try !staged { folder in
        let target = folder.appendingPathComponent("textures/large.dds")
        try FileManager.default.removeItem(at: target)
        guard link(outside.path, target.path) == 0 else { throw LauncherError.io("Cannot link fixture") }
    })
    #expect(try mode(outside) == 0o644)
}

// MARK: - Session copies

@Test func launchSessionsCloneModsAndReportIt() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = ModSupportStore(paths: appPaths(root), profile: .starRail)
    let package = try PackageFixture(root: root, gameID: "starrail", packageID: "srmi")
    try await store.install(manifest: package.manifest(), archive: package.archive)
    try await store.setInjectionEnabled(true, acknowledgingRisk: true)
    try await store.importMod(from: try makeModFolder(root: root, name: "Cloned",
        extra: ["textures/large.dds": Data(repeating: 3, count: 262_144)]))
    let id = try #require(try await store.snapshot().mods.first { $0.name == "Cloned" }?.id)
    let prepared = try #require(try await store.prepareLaunch(gameID: "starrail", runtimeBundleID: fixtureRuntime,
        backendD3D11: try makeBackend(root: root), sessionDriveLetter: "M"))

    let reportURL = prepared.sessionDirectory.appendingPathComponent(".macgacha-session-report.json")
    let report = try JSONDecoder().decode(ModSessionReport.self, from: Data(contentsOf: reportURL))
    let mod = try #require(report.mods.first { $0.id == id })
    let clones = try clonesOnThisVolume(root)
    #expect(mod.cloned == clones)
    let mods = prepared.sessionDirectory.appendingPathComponent("payload/Mods")
    let names = try FileManager.default.contentsOfDirectory(atPath: mods.path)
    #expect(!names.contains { $0.hasPrefix(ModSupportTreeClone.stagingPrefix) })
    #expect(try Data(contentsOf: mods.appendingPathComponent(id).appendingPathComponent("textures/large.dds"))
        == Data(repeating: 3, count: 262_144))
}

@Test func missingFileChecksIgnoreLetterCase() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let fs = try ContainedFileSystem(root: root)
    let ini = "[TextureOverrideBody]\nhash = 1\nib = ResourceBodyIB\n"
        + "[ResourceBodyIB]\nfilename = Parts\\BODY.ib\n"
        + "[ResourceGone]\nfilename = parts/gone.ib\n"
    try writeFile(Data(ini.utf8), to: root.appendingPathComponent("mod/mod.ini"))
    try writeFile(Data("ib".utf8), to: root.appendingPathComponent("mod/parts/body.ib"))
    let mod = try ModSupportSessionCompat.apply(fs: fs, modDirectory: SafeRelativePath("mod"), id: "mod", name: "Mod")
    #expect(mod.missingFiles == ["mod.ini: parts/gone.ib"])
    #expect(mod.hiddenMissingIndexBuffers.isEmpty)
}
