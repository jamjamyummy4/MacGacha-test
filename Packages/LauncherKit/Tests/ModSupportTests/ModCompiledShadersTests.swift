// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Darwin
import Foundation
import LauncherCore
@testable import ModSupport
import Testing

// Synthetic fixtures only: every file lives in a per-test temporary root.

private let shaderFix = "payload/ShaderFixes/0123456789abcdef-ps_replace.txt"
private let coreShader = "payload/Core/GIMI/Shaders/Text.hlsl"
private let coreLibrary = "payload/Core/GIMI/Libraries/Shared.ini"

private func genshinStore(_ root: URL) async throws -> ModSupportStore {
    let store = ModSupportStore(paths: appPaths(root), profile: .genshin)
    let package = try PackageFixture(root: root, gameID: "genshin", packageID: ModSupportProfile.genshin.packageID,
        overrides: [
            shaderFix: Data("fix source".utf8),
            coreShader: Data("text source".utf8),
            coreLibrary: Data("namespace = GIMI\\Shared\n[Constants]\nglobal $shared = 1\n".utf8),
        ])
    try await store.install(manifest: package.manifest(), archive: package.archive)
    try await store.setInjectionEnabled(true, acknowledgingRisk: true)
    return store
}

private func launch(_ store: ModSupportStore, root: URL) async throws -> PreparedModLaunch {
    try #require(try await store.prepareLaunch(gameID: "genshin", runtimeBundleID: fixtureRuntime,
        backendD3D11: try makeBackend(root: root), sessionDriveLetter: "M"))
}

private func addMod(_ store: ModSupportStore, root: URL, name: String, files: [String: Data]) async throws -> String {
    try await store.importMod(from: try makeModFolder(root: root, name: name, extra: files))
    let id = try #require(try await store.snapshot().mods.first { $0.name == name }?.id)
    try await store.setModEnabled(id: id, enabled: true)
    return id
}

private func modificationTime(_ url: URL) throws -> timespec {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw LauncherError.io("stat failed") }
    return info.st_mtimespec
}

private func setModificationTime(_ url: URL, _ time: timespec) throws {
    let times = [time, time]
    guard utimensat(AT_FDCWD, url.path, times, 0) == 0 else { throw LauncherError.io("utimensat failed") }
}

/// What 3DMigoto does: writes the compiled file and gives it the source's time.
private func compile(_ source: URL, as name: String, _ contents: String, matching: Bool = true) throws -> URL {
    let compiled = source.deletingLastPathComponent().appendingPathComponent(name)
    try writeFile(Data(contents.utf8), to: compiled)
    var time = try modificationTime(source)
    if !matching { time.tv_sec -= 1000 }
    try setModificationTime(compiled, time)
    return compiled
}

private func report(_ prepared: PreparedModLaunch) throws -> ModSessionReport {
    try JSONDecoder().decode(ModSessionReport.self, from: Data(contentsOf:
        prepared.sessionDirectory.appendingPathComponent(".macgacha-session-report.json")))
}

@Test func compiledShaderNamesMatchTheEngine() {
    func source(_ name: String, _ siblings: [String], fixes: Bool = false) -> String? {
        ModCompiledShaders.sourceName(forCompiled: name, siblings: siblings + [name], inShaderFixes: fixes)
    }
    #expect(source("Glow.ps_5_0.800.bin", ["Glow.hlsl"]) == "Glow.hlsl")
    #expect(source("a.b.vs_5_0.0.bin", ["a.b.hlsl", "a.hlsl"]) == "a.b.hlsl")
    #expect(source("Plain.cs_5_0.1f.bin", ["Plain"]) == "Plain")
    #expect(source("GLOW.ps_5_0.800.bin", ["glow.HLSL"]) == "glow.HLSL")
    // Two sources would share one compiled name: neither is trusted.
    #expect(source("Glow.ps_5_0.800.bin", ["Glow.hlsl", "Glow.fx"]) == nil)
    #expect(source("Glow.ps_5_0.800.bin", []) == nil)
    #expect(source("Glow.ps_4_0.800.bin", ["Glow.hlsl"]) == nil)
    #expect(source("Glow.xs_5_0.800.bin", ["Glow.hlsl"]) == nil)
    #expect(source("Glow.ps_5_0.zz.bin", ["Glow.hlsl"]) == nil)
    #expect(source("Glow.bin", ["Glow.hlsl"]) == nil)
    #expect(source("0123456789abcdef-ps_replace.bin", ["0123456789abcdef-ps_replace.txt"], fixes: true)
        == "0123456789abcdef-ps_replace.txt")
    #expect(source("0123456789abcdef-vs.bin", ["0123456789ABCDEF-vs.txt"], fixes: true) == "0123456789ABCDEF-vs.txt")
    // Replacement names count only in ShaderFixes.
    #expect(source("0123456789abcdef-ps_replace.bin", ["0123456789abcdef-ps_replace.txt"]) == nil)
    #expect(source("0123-ps_replace.bin", ["0123-ps_replace.txt"], fixes: true) == nil)
}

@Test func compiledShadersAreKeptForIdenticalSourcesOnly() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await genshinStore(root)
    let id = try await addMod(store, root: root, name: "Glow", files: [
        "Glow.hlsl": Data("glow source".utf8), "Other.hlsl": Data("other source".utf8),
        "data.bin": Data("mod data".utf8),
    ])

    let first = try await launch(store, root: root)
    #expect(try report(first).compiledShaders == 0)
    let payload = first.sessionDirectory.appendingPathComponent("payload")
    let mod = payload.appendingPathComponent("Mods/\(id)")
    _ = try compile(mod.appendingPathComponent("Glow.hlsl"), as: "Glow.ps_5_0.800.bin", "glow compiled")
    // A file the engine would discard as stale is not kept.
    _ = try compile(mod.appendingPathComponent("Other.hlsl"), as: "Other.ps_5_0.800.bin", "stale", matching: false)
    _ = try compile(payload.appendingPathComponent("ShaderFixes/0123456789abcdef-ps_replace.txt"),
        as: "0123456789abcdef-ps_replace.bin", "fix compiled")
    _ = try compile(payload.appendingPathComponent("Core/GIMI/Shaders/Text.hlsl"), as: "Text.vs_5_0.800.bin",
        "text compiled")
    _ = try await store.finishLaunch(sessionDirectory: first.sessionDirectory)

    let second = try await launch(store, root: root)
    #expect(try report(second).compiledShaders == 3)
    let payload2 = second.sessionDirectory.appendingPathComponent("payload")
    let mod2 = payload2.appendingPathComponent("Mods/\(id)")
    let glow = mod2.appendingPathComponent("Glow.ps_5_0.800.bin")
    #expect(try Data(contentsOf: glow) == Data("glow compiled".utf8))
    let glowTime = try modificationTime(glow), sourceTime = try modificationTime(mod2.appendingPathComponent("Glow.hlsl"))
    #expect(glowTime.tv_sec == sourceTime.tv_sec && glowTime.tv_nsec == sourceTime.tv_nsec)
    #expect(try Data(contentsOf: payload2.appendingPathComponent("ShaderFixes/0123456789abcdef-ps_replace.bin"))
        == Data("fix compiled".utf8))
    #expect(try Data(contentsOf: payload2.appendingPathComponent("Core/GIMI/Shaders/Text.vs_5_0.800.bin"))
        == Data("text compiled".utf8))
    #expect(!FileManager.default.fileExists(atPath: mod2.appendingPathComponent("Other.ps_5_0.800.bin").path))
    // The mod's own files are untouched and never taken into the cache.
    #expect(try Data(contentsOf: mod2.appendingPathComponent("data.bin")) == Data("mod data".utf8))
    #expect(!((try? FileManager.default.contentsOfDirectory(atPath: second.sessionDirectory.path)) ?? [])
        .contains { $0.hasPrefix(".macgacha-compiled-") })
    _ = try await store.finishLaunch(sessionDirectory: second.sessionDirectory)

    // Editing the mod's shader drops its compiled copy; the package's stay.
    let library = appPaths(root).root.appendingPathComponent("XXMI/Games/genshin/Mods")
    let folder = try #require(try await store.snapshot().mods.first { $0.id == id }?.folderPath)
    try writeFile(Data("glow source, edited".utf8), to: library.appendingPathComponent(folder)
        .appendingPathComponent("Glow.hlsl"))
    let third = try await launch(store, root: root)
    #expect(try report(third).compiledShaders == 2)
    #expect(!FileManager.default.fileExists(atPath: third.sessionDirectory
        .appendingPathComponent("payload/Mods/\(id)/Glow.ps_5_0.800.bin").path))
    await store.discardLaunch(sessionDirectory: third.sessionDirectory)

    // Clearing the shader cache clears these too.
    try await store.clearShaderCache()
    let fourth = try await launch(store, root: root)
    #expect(try report(fourth).compiledShaders == 0)
    await store.discardLaunch(sessionDirectory: fourth.sessionDirectory)

    // With the cache off nothing is put back or kept.
    try await store.setD3DXSettings(ModD3DXSettings(shaderCache: false))
    let fifth = try await launch(store, root: root)
    #expect(try report(fifth).compiledShaders == nil)
    await store.discardLaunch(sessionDirectory: fifth.sessionDirectory)
}

// MARK: - INIs left out of launch copies (the XXMI Launcher's mod optimizer)

@Test func theINIScanFindsD3DXCopiesAndGlobalTriggers() {
    let copy = ModINIScan(Data("[Loader]\ntarget = Game.exe\n[Include]\ninclude_recursive = Mods\n".utf8))
    #expect(copy.looksLikeD3DXIni)
    #expect(ModINIScan(Data("[Include]\nexclude_recursive = DISABLED*\n".utf8)).looksLikeD3DXIni)
    #expect(!ModINIScan(Data("[Include]\ninclude = parts\\body.ini\n[SystemInfo]\n".utf8)).looksLikeD3DXIni)

    let triggers = ModINIScan(Data("""
        [ShaderRegexGlobal]
        shader_model = ps_5_0
        checktextureoverride = ps-t0
        run = CommandListMore
        [CommandListMore]
        checktextureoverride = ps-t1
        checktextureoverride = ps-t2
        [ShaderRegexScoped]
        checktextureoverride = ps-t3
        [ShaderRegexScoped.Pattern]
        mul r0.xyzw
        [TextureOverrideBody]
        checktextureoverride = ps-t4
        """.utf8))
    #expect(triggers.globalTriggers == 3)
}

@Test func copiesOfD3DXLibrariesAndHelpersAreLeftOutOfLaunchCopiesOnly() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await genshinStore(root)
    let library = "namespace = GIMI\\Shared\n[Constants]\nglobal $shared = 2\n"
    let d3dx = "[Loader]\ntarget = GenshinImpact.exe\n[Include]\ninclude_recursive = Mods\n"
    let id = try await addMod(store, root: root, name: "Bundle", files: [
        "Shared.ini": Data(library.utf8),
        "extra/d3dx.ini": Data(d3dx.utf8),
        "ShaderFixes/help.ini": Data("[Constants]\n".utf8),
        "parts/help.ini": Data("[Constants]\n".utf8),
        "fx.ini": Data("[ShaderRegexAll]\ncheckTextureOverride = ps-t0\n".utf8),
    ])

    let check = try await store.checkMods()
    let checked = try #require(check.mods.first { $0.id == id })
    #expect(Set(checked.leftOut.map(\.path)) == ["Shared.ini", "extra/d3dx.ini", "ShaderFixes/help.ini"])
    #expect(checked.leftOut.first { $0.path == "Shared.ini" }?.detail == "gimi\\shared")
    #expect(checked.globalTriggers == 1)

    let prepared = try await launch(store, root: root)
    let copy = prepared.sessionDirectory.appendingPathComponent("payload/Mods/\(id)")
    let names = Set(try FileManager.default.subpathsOfDirectory(atPath: copy.path))
    #expect(names.isSuperset(of: ["DISABLED_Shared.ini", "extra/DISABLED_d3dx.ini", "ShaderFixes/DISABLED_help.ini",
        "parts/help.ini", "fx.ini", "mod.ini"]))
    #expect(!names.contains("Shared.ini") && !names.contains("extra/d3dx.ini"))
    let sessionMod = try #require(try report(prepared).mods.first { $0.id == id })
    #expect(sessionMod.leftOut.map(\.reason).sorted { $0.rawValue < $1.rawValue }
        == [.d3dxCopy, .duplicateLibrary, .shaderFixesHelper])
    #expect(sessionMod.globalTriggers == 1)
    // The library copy is never changed.
    let folder = try #require(try await store.snapshot().mods.first { $0.id == id }?.folderPath)
    let original = appPaths(root).root.appendingPathComponent("XXMI/Games/genshin/Mods/\(folder)")
    #expect(FileManager.default.fileExists(atPath: original.appendingPathComponent("Shared.ini").path))
    #expect(FileManager.default.fileExists(atPath: original.appendingPathComponent("extra/d3dx.ini").path))
    await store.discardLaunch(sessionDirectory: prepared.sessionDirectory)
}
