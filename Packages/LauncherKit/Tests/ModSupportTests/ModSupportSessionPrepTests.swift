// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
@testable import ModSupport
import Testing

private func text(_ data: Data?) -> String? { data.flatMap { String(data: $0, encoding: .utf8) } }

private func installedStore(_ root: URL, gameID: String = "starrail") async throws -> ModSupportStore {
    let profile: ModSupportProfile = ["zzz": .zzz, "genshin": .genshin][gameID] ?? .starRail
    let store = ModSupportStore(paths: appPaths(root), profile: profile)
    let package = try PackageFixture(root: root, gameID: gameID,
        packageID: gameID == "starrail" ? "srmi" : profile.packageID)
    try await store.install(manifest: package.manifest(), archive: package.archive)
    try await store.setInjectionEnabled(true, acknowledgingRisk: true)
    return store
}

private func launch(_ store: ModSupportStore, root: URL, gameID: String = "starrail") async throws
    -> PreparedModLaunch {
    try #require(try await store.prepareLaunch(gameID: gameID, runtimeBundleID: fixtureRuntime,
        backendD3D11: try makeBackend(root: root), sessionDriveLetter: "M"))
}

private func importMod(_ store: ModSupportStore, root: URL, name: String,
    files: [String: Data] = [:]) async throws -> String {
    try await store.importMod(from: try makeModFolder(root: root, name: name, extra: files))
    return try #require(try await store.snapshot().mods.first { $0.name == name }?.id)
}

private func userINI(_ prepared: PreparedModLaunch) -> URL {
    prepared.sessionDirectory.appendingPathComponent("payload/d3dx_user.ini")
}

// MARK: - Saved settings merge

@Test func userConfigOwnersComeFromModFoldersAndNamespaces() {
    let owners = ["outfits\\lynette": "mod-b"]
    #expect(ModUserConfigMerge.owner(of: "$\\mods\\mod-a\\mod.ini\\swap", namespaceOwners: owners) == "mod-a")
    #expect(ModUserConfigMerge.owner(of: "$\\outfits\\lynette\\swap", namespaceOwners: owners) == "mod-b")
    #expect(ModUserConfigMerge.owner(of: "$\\global\\texfx\\mode", namespaceOwners: owners) == nil)
    #expect(ModUserConfigMerge.owner(of: "$costume_mods", namespaceOwners: owners) == nil)
}

@Test func userConfigSeedAndMergeKeepUnloadedModsSettings() throws {
    let stored = Data(("[Constants]\r\n$\\mods\\mod-a\\mod.ini\\swap = 2\r\n$\\mods\\mod-b\\mod.ini\\swap = 1\r\n"
        + "$\\global\\core\\x = 1\r\n").utf8)
    let seeded = try #require(text(ModUserConfigMerge.seed(stored, loaded: ["mod-b"], namespaceOwners: [:])))
    #expect(!seeded.contains("mod-a"))
    #expect(seeded.contains("$\\mods\\mod-b\\mod.ini\\swap = 1\r\n"))
    #expect(seeded.contains("$\\global\\core\\x = 1\r\n"))

    // The game saved only what it loaded; mod-a's value comes back.
    let harvested = Data("[Constants]\r\n$\\mods\\mod-b\\mod.ini\\swap = 0\r\n$\\global\\core\\x = 1\r\n".utf8)
    let merged = try #require(text(ModUserConfigMerge.merged(stored: stored, harvested: harvested,
        loaded: ["mod-b"], namespaceOwners: [:])))
    #expect(merged.contains("$\\mods\\mod-a\\mod.ini\\swap = 2\r\n"))
    #expect(merged.contains("$\\mods\\mod-b\\mod.ini\\swap = 0\r\n"))
    #expect(!merged.contains("swap = 1"))

    // Nothing to add back: the game's file is stored byte for byte.
    #expect(ModUserConfigMerge.merged(stored: stored, harvested: harvested, loaded: ["mod-a", "mod-b"],
        namespaceOwners: [:]) == harvested)
    // No file at all: only the unloaded mods' values survive.
    let cleared = try #require(text(ModUserConfigMerge.merged(stored: stored, harvested: nil,
        loaded: ["mod-b"], namespaceOwners: [:])))
    #expect(cleared == "[Constants]\r\n$\\mods\\mod-a\\mod.ini\\swap = 2\r\n")
    #expect(ModUserConfigMerge.merged(stored: stored, harvested: nil, loaded: ["mod-a", "mod-b"],
        namespaceOwners: [:]) == nil)
}

@Test func disabledModKeepsItsSavedSettingsAcrossLaunches() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    let a = try await importMod(store, root: root, name: "Mod A")
    let b = try await importMod(store, root: root, name: "Mod B",
        files: ["mod.ini": Data("namespace = outfits\\b\n[Constants]\nglobal persist $swap = 0\n".utf8)])
    let aLine = "$\\mods\\\(a)\\mod.ini\\swap = 3\r\n"
    let bLine = "$\\outfits\\b\\swap = 1\r\n"

    let first = try await launch(store, root: root)
    try writeFile(Data(("[Constants]\r\n" + aLine + bLine).utf8), to: userINI(first))
    #expect(try await store.finishLaunch(sessionDirectory: first.sessionDirectory) == .stored)

    try await store.setModEnabled(id: a, enabled: false)
    try await store.setModEnabled(id: b, enabled: false)
    let second = try await launch(store, root: root)
    let seeded = try #require(text(try Data(contentsOf: userINI(second))))
    #expect(!seeded.contains(a))
    #expect(!seeded.contains("outfits"))
    try writeFile(Data("[Constants]\r\n".utf8), to: userINI(second))
    #expect(try await store.finishLaunch(sessionDirectory: second.sessionDirectory) == .unchanged)

    try await store.setModEnabled(id: a, enabled: true)
    try await store.setModEnabled(id: b, enabled: true)
    let third = try await launch(store, root: root)
    let restored = try #require(text(try Data(contentsOf: userINI(third))))
    #expect(restored.contains(aLine))
    #expect(restored.contains(bLine))
}

@Test func savedSettingsKeepBackupsThatCanBeRestored() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    for value in 1...12 {
        let prepared = try await launch(store, root: root)
        try writeFile(Data("$costume_mods = \(value)\r\n".utf8), to: userINI(prepared))
        #expect(try await store.finishLaunch(sessionDirectory: prepared.sessionDirectory) == .stored)
    }
    let backups = try await store.userSettingsBackups()
    #expect(backups.count == 10)
    #expect(backups.map(\.revision) == Array((2...11).reversed()))
    #expect(backups.allSatisfy { $0.date.map { abs($0.timeIntervalSinceNow) < 3600 } ?? false })

    try await store.restoreUserSettings(revision: 5)
    let prepared = try await launch(store, root: root)
    #expect(try Data(contentsOf: userINI(prepared)) == Data("$costume_mods = 5\r\n".utf8))
    // The version the restore replaced is itself backed up.
    #expect(try await store.userSettingsBackups().first?.revision == 12)
}

// MARK: - Session compatibility pass and report

@Test func missingIndexBufferFilesAreHiddenAndReported() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    let ini = "namespace = Lyn\\Main\n[TextureOverrideBody]\nhash = 1\nib = ResourceBodyIB\n"
        + "[TextureOverrideDress]\nhash = 2\nib = ResourceDressIB\n"
        + "[ResourceBodyIB]\ntype = Buffer\nfilename = Body.ib\n"
        + "[ResourceDressIB]\ntype = Buffer\nfilename = parts\\Dress.ib\n"
    let id = try await importMod(store, root: root, name: "Partial", files: [
        "mod.ini": Data(ini.utf8), "Body.ib": Data("ib".utf8),
        "DISABLED_old/mod.ini": Data("ib = null\n[ResourceX]\nfilename = nothing.buf\n".utf8),
    ])
    let prepared = try await launch(store, root: root)
    let copy = prepared.sessionDirectory.appendingPathComponent("payload/Mods").appendingPathComponent(id)
    let session = try String(contentsOf: copy.appendingPathComponent("mod.ini"), encoding: .utf8)
    #expect(session.contains("ib = ResourceBodyIB\n"))
    #expect(!session.contains("ib = ResourceDressIB\n"))
    #expect(session.contains("[ResourceMacGachaHiddenIB]"))
    // 3DMigoto skips DISABLED paths, so they are left alone.
    #expect(try Data(contentsOf: copy.appendingPathComponent("DISABLED_old/mod.ini"))
        == Data("ib = null\n[ResourceX]\nfilename = nothing.buf\n".utf8))

    let reportURL = prepared.sessionDirectory.appendingPathComponent(".macgacha-session-report.json")
    let report = try JSONDecoder().decode(ModSessionReport.self, from: Data(contentsOf: reportURL))
    let mod = try #require(report.mods.first { $0.id == id })
    #expect(mod.namespaces == ["lyn\\main"])
    #expect(mod.missingFiles == ["mod.ini: parts\\Dress.ib"])
    #expect(mod.hiddenMissingIndexBuffers == ["mod.ini: [resourcedressib]"])
    #expect(mod.hiddenNullIndexBuffers == 0)

    #expect(try await store.finishLaunch(sessionDirectory: prepared.sessionDirectory) == .unchanged)
    #expect(try await store.lastSessionReport() == report)
}

@Test func emptyIndexBuffersAreHiddenLikeMissingOnes() async throws {
    // A zero-byte .ib (as several outfit variants ship) or a buffer with no
    // file at all fails to load, so Windows draws nothing for the part.
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    let ini = "[TextureOverrideBody]\nhash = 1\nib = ResourceBodyIB\n"
        + "[TextureOverrideDress]\nhash = 2\nib = ResourceDressIB\n"
        + "[TextureOverrideCape]\nhash = 3\nib = ResourceCapeIB\n"
        + "[TextureOverrideWing]\nhash = 4\nvb1 = ResourceWing\n"
        + "[ResourceBodyIB]\ntype = Buffer\nfilename = Body.ib\n"
        + "[ResourceDressIB]\ntype = Buffer\nfilename = Dress.ib\n"
        + "[ResourceCapeIB]\ntype = Buffer\n"
        + "[ResourceWing]\ntype = Buffer\nstride = 40\nfilename = Wing.buf\n"
    let id = try await importMod(store, root: root, name: "Variants", files: [
        "mod.ini": Data(ini.utf8), "Body.ib": Data("ib".utf8), "Dress.ib": Data(), "Wing.buf": Data(),
    ])
    let prepared = try await launch(store, root: root)
    let copy = prepared.sessionDirectory.appendingPathComponent("payload/Mods").appendingPathComponent(id)
    let session = try String(contentsOf: copy.appendingPathComponent("mod.ini"), encoding: .utf8)
    #expect(session.contains("ib = ResourceBodyIB\n"))
    #expect(!session.contains("ib = ResourceDressIB\n"))
    #expect(!session.contains("ib = ResourceCapeIB\n"))
    // Only index buffer lines change.
    #expect(session.contains("vb1 = ResourceWing\n"))

    let reportURL = prepared.sessionDirectory.appendingPathComponent(".macgacha-session-report.json")
    let report = try JSONDecoder().decode(ModSessionReport.self, from: Data(contentsOf: reportURL))
    let mod = try #require(report.mods.first { $0.id == id })
    #expect(mod.hiddenMissingIndexBuffers == ["mod.ini: [resourcedressib]", "mod.ini: [resourcecapeib]"])
    #expect(Set(mod.emptyBuffers)
        == ["mod.ini: [ResourceCapeIB]", "mod.ini: [ResourceDressIB]", "mod.ini: [ResourceWing]"])
    #expect(mod.missingFiles.isEmpty)
}

// MARK: - Allowed d3dx.ini settings and the shader cache

private func iniValues(_ ini: String, _ section: String, _ key: String) -> [String] {
    ModSupportStore.activeEntries(ini.replacingOccurrences(of: "\r\n", with: "\n"), section: section)
        .filter { $0.key.caseInsensitiveCompare(key) == .orderedSame }.map(\.value)
}

@Test func d3dxSettingsReachTheSessionCopyOnly() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root, gameID: "genshin")
    #expect(try await store.d3dxSettings() == ModD3DXSettings())

    let first = try await launch(store, root: root, gameID: "genshin")
    let defaults = try String(contentsOf: first.sessionDirectory.appendingPathComponent("payload/d3dx.ini"),
        encoding: .utf8)
    #expect(iniValues(defaults, "Logging", "log_level") == ["warning"])
    #expect(iniValues(defaults, "Rendering", "cache_shaders") == ["1"])
    #expect(iniValues(defaults, "Hunting", "hunting").isEmpty)
    #expect(iniValues(defaults, "Rendering", "export_shaders").isEmpty)

    try await store.setD3DXSettings(ModD3DXSettings(logLevel: .info, shaderCache: false, hunting: 2,
        muteWarnings: true, exportShaders: true))
    #expect(try await store.snapshot().d3dxSettings.logLevel == .info)
    let second = try await launch(store, root: root, gameID: "genshin")
    let changed = try String(contentsOf: second.sessionDirectory.appendingPathComponent("payload/d3dx.ini"),
        encoding: .utf8)
    #expect(iniValues(changed, "Logging", "log_level") == ["info"])
    #expect(iniValues(changed, "Rendering", "cache_shaders") == ["0"])
    #expect(iniValues(changed, "Hunting", "hunting") == ["2"])
    #expect(iniValues(changed, "Logging", "show_warnings") == ["0"])
    #expect(iniValues(changed, "Rendering", "export_shaders") == ["1"])
    #expect(iniValues(changed, "Rendering", "export_binary") == ["1"])
    #expect(try await store.snapshot().d3dxSettings.muteWarnings)
    // The cache folder is still the session's own.
    #expect(iniValues(changed, "Rendering", "cache_directory")
        == ["M:\\\(second.sessionDirectory.lastPathComponent)\\payload\\ShaderCache"])

    await #expect(throws: LauncherError.self) {
        try await store.setD3DXSettings(ModD3DXSettings(hunting: 7))
    }
}

@Test func unreadableD3DXSettingsFallBackToDefaults() throws {
    let decoded = try JSONDecoder().decode(ModD3DXSettings.self,
        from: Data(#"{"logLevel":"loud","hunting":9,"exportShaders":"yes","future":true}"#.utf8))
    #expect(decoded == ModD3DXSettings())
}

@Test func shaderCacheFileNamesMatchTheEngine() {
    #expect(ModShaderCache.isCacheFileName("0123456789abcdef-ps_regex.bin"))
    #expect(ModShaderCache.isCacheFileName("0123456789ABCDEF-vs_regex.dat"))
    #expect(!ModShaderCache.isCacheFileName("0123456789abcdef-ps_regex.txt"))
    #expect(!ModShaderCache.isCacheFileName("0123456789abcdef-ps.bin"))
    #expect(!ModShaderCache.isCacheFileName("0123-ps_regex.bin"))
    #expect(!ModShaderCache.isCacheFileName("../0123456789abcdef-ps_regex.bin"))
    #expect(ModShaderCache.key(packageVersion: "8.9.4-macgacha.14", runtimeBundleID: "a/b")
        == "8.9.4-macgacha.14_a_b")
}

@Test func shaderCacheIsKeptBetweenLaunchesAndCleared() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root, gameID: "genshin")
    let dat = "0123456789abcdef-ps_regex.dat", bin = "0123456789abcdef-ps_regex.bin"
    let stale = "fedcba9876543210-vs_regex.bin"

    let first = try await launch(store, root: root, gameID: "genshin")
    let firstCache = first.sessionDirectory.appendingPathComponent("payload/ShaderCache")
    try writeFile(Data("meta".utf8), to: firstCache.appendingPathComponent(dat))
    try writeFile(Data("DXBC".utf8), to: firstCache.appendingPathComponent(bin))
    try writeFile(Data("dump".utf8), to: firstCache.appendingPathComponent("0123456789abcdef-ps.bin"))
    _ = try await store.finishLaunch(sessionDirectory: first.sessionDirectory)

    let second = try await launch(store, root: root, gameID: "genshin")
    let secondCache = second.sessionDirectory.appendingPathComponent("payload/ShaderCache")
    #expect(try Data(contentsOf: secondCache.appendingPathComponent(dat)) == Data("meta".utf8))
    #expect(try Data(contentsOf: secondCache.appendingPathComponent(bin)) == Data("DXBC".utf8))
    #expect(!FileManager.default.fileExists(atPath: secondCache.appendingPathComponent("0123456789abcdef-ps.bin").path))
    // The engine deleted the .bin while rewriting the entry: it must not come back.
    try FileManager.default.removeItem(at: secondCache.appendingPathComponent(bin))
    try writeFile(Data("x".utf8), to: secondCache.appendingPathComponent(stale))
    _ = try await store.finishLaunch(sessionDirectory: second.sessionDirectory)

    let third = try await launch(store, root: root, gameID: "genshin")
    let thirdCache = third.sessionDirectory.appendingPathComponent("payload/ShaderCache")
    #expect(FileManager.default.fileExists(atPath: thirdCache.appendingPathComponent(dat).path))
    #expect(!FileManager.default.fileExists(atPath: thirdCache.appendingPathComponent(bin).path))
    #expect(FileManager.default.fileExists(atPath: thirdCache.appendingPathComponent(stale).path))
    await store.discardLaunch(sessionDirectory: third.sessionDirectory)

    try await store.clearShaderCache()
    let fourth = try await launch(store, root: root, gameID: "genshin")
    let fourthCache = fourth.sessionDirectory.appendingPathComponent("payload/ShaderCache")
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: fourthCache.path)) ?? []).isEmpty)
}

// MARK: - Finder metadata in the installed package

@Test func finderMetadataInTheInstalledPackageDoesNotBlockLaunch() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root, gameID: "genshin")
    // Browsing the installed package in Finder leaves .DS_Store files behind.
    let installed = appPaths(root).root.appendingPathComponent("XXMI/Versions/genshin/\(fixtureVersion)")
    for folder in ["", "payload", "payload/Core", "payload/Core/GIMI"] {
        try writeFile(Data("Bud1".utf8), to: installed.appendingPathComponent(folder).appendingPathComponent(".DS_Store"))
    }
    let prepared = try await launch(store, root: root, gameID: "genshin")
    for folder in ["", "payload", "payload/Core", "payload/Core/GIMI"] {
        #expect(!FileManager.default.fileExists(atPath: prepared.sessionDirectory
            .appendingPathComponent(folder).appendingPathComponent(".DS_Store").path))
    }
    #expect(FileManager.default.fileExists(atPath: prepared.payloadURL.path))
}
