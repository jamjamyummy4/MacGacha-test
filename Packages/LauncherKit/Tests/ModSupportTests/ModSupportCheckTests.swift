// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
@testable import ModSupport
import Testing

// Synthetic fixtures only: every file lives in a per-test temporary root.

private func checkStore(_ root: URL) async throws -> ModSupportStore {
    let store = ModSupportStore(paths: appPaths(root), profile: .starRail)
    let package = try PackageFixture(root: root, gameID: "starrail", packageID: "srmi")
    try await store.install(manifest: package.manifest(), archive: package.archive)
    return store
}

private func addMod(_ store: ModSupportStore, root: URL, name: String, ini: String,
    files: [String: Data] = [:]) async throws -> String {
    var all = files
    all["mod.ini"] = Data(ini.utf8)
    try await store.importMod(from: try makeModFolder(root: root, name: name, extra: all))
    let id = try #require(try await store.snapshot().mods.first { $0.name == name }?.id)
    try await store.setModEnabled(id: id, enabled: true)
    return id
}

@Test func theINIScanFindsOverrideMatchesAndEmptyBuffers() {
    let scan = ModINIScan(Data("""
        [TextureOverrideBody]
        hash = 0xA1B2C3D4
        match_first_index = 0
        ib = ResourceBodyIB
        [TextureOverrideFace]
        hash = 11223344
        post ps-t0 = ResourceFace
        [TextureOverrideDetectOnly]
        hash = 55667788
        $active = 1
        [TextureOverrideWithPriority]
        hash = 99aabbcc
        match_priority = 11
        handling = skip
        [ResourceCreditInfo]
        type = Buffer
        ;data = "credits"
        [ResourceText]
        type = Buffer
        data = "hello"
        [ResourceWing]
        type = Buffer
        stride = 40
        filename = Wing.buf
        [ResourceSlot]
        """.utf8))
    #expect(scan.overrideKeys == ["a1b2c3d4/0", "11223344"])
    #expect(scan.emptyBufferSections == ["ResourceCreditInfo"])
    #expect(ModINIScan.replaces("post vb0") && ModINIScan.replaces("ps-t12") && ModINIScan.replaces("drawindexed"))
    #expect(!ModINIScan.replaces("$active") && !ModINIScan.replaces("hash") && !ModINIScan.replaces("override_byte_stride"))
    #expect(scan.resources.map(\.displaySection) == ["ResourceWing"])
}

@Test func checkingAModReadsButNeverWritesIt() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let fs = try ContainedFileSystem(root: root)
    let ini = "[TextureOverrideBody]\nhash = 1\nib = null\n"
        + "[ResourceWing]\ntype = Buffer\nstride = 40\nfilename = Wing.buf\n"
        + "[ResourceInfo]\ntype = Buffer\n"
    try writeFile(Data(ini.utf8), to: root.appendingPathComponent("mod/mod.ini"))
    try writeFile(Data(), to: root.appendingPathComponent("mod/Wing.buf"))
    let result = try ModSupportSessionCompat.analyze(fs: fs, modDirectory: SafeRelativePath("mod"),
        id: "mod", name: "Mod", rewrite: false)
    #expect(result.mod.emptyBuffers == ["mod.ini: [ResourceInfo]", "mod.ini: [ResourceWing]"])
    #expect(result.mod.hiddenNullIndexBuffers == 1)
    #expect(result.mod.missingFiles.isEmpty)
    #expect(result.overrideKeys == ["1"])
    #expect(try Data(contentsOf: root.appendingPathComponent("mod/mod.ini")) == Data(ini.utf8))
}

@Test func theCheckFindsConflictsAndProblemsInEnabledModsOnly() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await checkStore(root)
    _ = try await addMod(store, root: root, name: "Outfit A",
        ini: "[TextureOverrideBody]\nhash = abcd1234\nhandling = skip\n[TextureOverrideHair]\nhash = 00000001\nhandling = skip\n")
    _ = try await addMod(store, root: root, name: "Outfit B",
        ini: "[TextureOverrideBody]\nhash = ABCD1234\nvb0 = ResourceGone\n[ResourceGone]\nfilename = gone.dds\n")
    let off = try await addMod(store, root: root, name: "Outfit C",
        ini: "[TextureOverrideBody]\nhash = abcd1234\nhandling = skip\n")
    try await store.setModEnabled(id: off, enabled: false)
    // Different first index: not the same part.
    _ = try await addMod(store, root: root, name: "Outfit D",
        ini: "[TextureOverrideBody]\nhash = abcd1234\nmatch_first_index = 300\nhandling = skip\n")
    // Only detects the character, or runs in a set order: not a clash.
    _ = try await addMod(store, root: root, name: "Ability Timer",
        ini: "[TextureOverrideBodyPos]\nhash = abcd1234\n$active = 1\n[TextureOverrideHair]\nhash = 00000001\nmatch_priority = 11\nhandling = skip\n")

    let report = try await store.checkMods()
    #expect(report.checkedMods == 4)
    #expect(report.conflicts == [ModCheckReport.Conflict(mods: ["Outfit A", "Outfit B"], shared: 1)])
    #expect(report.mods.map(\.name) == ["Outfit B"])
    #expect(report.mods.first?.missingFiles == ["mod.ini: gone.dds"])
    #expect(report.unreadable.isEmpty)
    #expect(report.engineLog == nil)
}

@Test func theLatestEngineLogIsReadGroupedAndAttributed() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await checkStore(root)
    let id = try await addMod(store, root: root, name: "Columbina", ini: "[TextureOverrideBody]\nhash = 1\n")
    let logs = appPaths(root).root.appendingPathComponent("Logs")
    try writeFile(Data("old\n".utf8), to: logs.appendingPathComponent("starrail-20261201-100000.d3d11_log.txt"))
    let failed = "Failed to substantiate custom Buffer [resource\\mods\\\(id)\\mod.ini\\wing]: 0x80070057"
    let text = [failed, failed, "Unknown global variable: $creditinfo", "", "Something else",
        "WARNING: duplicate hash, add a match_priority"].joined(separator: "\r\n")
    let latest = logs.appendingPathComponent("starrail-20261213-211442.d3d11_log.txt")
    try writeFile(Data(text.utf8), to: latest)
    try writeFile(Data("session".utf8), to: logs.appendingPathComponent("starrail-20261213-211442.log"))
    try writeFile(Data("other game".utf8), to: logs.appendingPathComponent("zzz-20261214-000000.d3d11_log.txt"))
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3_600)],
        ofItemAtPath: logs.appendingPathComponent("starrail-20261201-100000.d3d11_log.txt").path)

    #expect(store.latestEngineLogURL()?.lastPathComponent == latest.lastPathComponent)
    #expect(store.latestSessionLogURL()?.lastPathComponent == "starrail-20261213-211442.log")
    let log = try #require(try await store.checkMods().engineLog)
    #expect(log.warnings.map(\.text) == [failed, "Unknown global variable: $creditinfo", "Something else",
        "WARNING: duplicate hash, add a match_priority"])
    #expect(log.warnings.map(\.count) == [2, 1, 1, 1])
    #expect(log.warnings.map(\.kind) == [.resourceFailed, .missingReference, .other, .conflict])
    #expect(log.warnings.first?.modName == "Columbina")
    #expect(log.warnings.dropFirst().allSatisfy { $0.modName == nil })
    #expect(!log.truncated)
}

@Test func filesThatFailedToLoadAreTracedToTheModNamingThem() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await checkStore(root)
    _ = try await addMod(store, root: root, name: "Escoffier",
        ini: "[TextureOverrideBody]\nhash = 1\n[ResourceHat]\ntype = Buffer\nfilename = .\\NoHat\\a.buf\n")
    _ = try await addMod(store, root: root, name: "Yelan",
        ini: "[TextureOverrideDress]\nhash = 2\n[ResourceDress]\nfilename = Dress.dds\n")
    let hat = "Failed to load custom buffer resource C:\\windows\\system32\\.\\NoHat\\A.buf: 3"
    let dress = "Failed to load custom texture resource Z:\\other\\dress.dds: 0x80070002"
    let stray = "Failed to load custom texture resource C:\\windows\\system32\\.\\Dress1111.dds: 0x80070002"
    let logs = appPaths(root).root.appendingPathComponent("Logs")
    try writeFile(Data([hat, dress, stray].joined(separator: "\r\n").utf8),
        to: logs.appendingPathComponent("starrail-20261213-211442.d3d11_log.txt"))

    let log = try #require(try await store.checkMods().engineLog)
    #expect(log.warnings.map(\.text) == [hat, dress, stray])
    #expect(log.warnings.map(\.kind) == [.resourceFailed, .resourceFailed, .resourceFailed])
    #expect(log.warnings.map(\.modNames) == [["Escoffier"], ["Yelan"], []])
}

@Test func sectionsNamedByNamespaceAreTracedToTheirMod() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await checkStore(root)
    _ = try await addMod(store, root: root, name: "Swap Lock Toggle",
        ini: "namespace = SwapLock\n[TextureOverrideBody]\nhash = 1\n")
    _ = try await addMod(store, root: root, name: "Plain", ini: "[TextureOverrideBody]\nhash = 2\n")
    let text = ["Unrecognised entry: post $locked", " - [Present] @ [SwapLock]",
        "Unrecognised entry: post $info", " - [Present] @ [Elsewhere]"].joined(separator: "\r\n")
    let logs = appPaths(root).root.appendingPathComponent("Logs")
    try writeFile(Data(text.utf8), to: logs.appendingPathComponent("starrail-20261213-211442.d3d11_log.txt"))

    let log = try #require(try await store.checkMods().engineLog)
    #expect(log.warnings.map(\.text) == ["Unrecognised entry: post $locked", "Unrecognised entry: post $info"])
    #expect(log.warnings.map(\.modNames) == [["Swap Lock Toggle"], []])
}

@Test func storageSizesCoverTheGamesOwnFolders() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await checkStore(root)
    _ = try await addMod(store, root: root, name: "Sized", ini: "[TextureOverrideBody]\nhash = 1\n",
        files: ["big.dds": Data(repeating: 1, count: 200_000)])
    let usage = try await store.storageUsage()
    #expect((usage.library ?? 0) >= 200_000)
    #expect((usage.packages ?? 0) > 0)
    #expect(usage.shaderCache == 0)
    #expect(usage.sessions != nil)
}

@Test func olderSessionReportsStillDecode() throws {
    let json = #"{"schemaVersion":1,"mods":[{"id":"a","name":"A","namespaces":[],"hiddenNullIndexBuffers":2,"hiddenMissingIndexBuffers":[],"missingFiles":[]}]}"#
    let report = try JSONDecoder().decode(ModSessionReport.self, from: Data(json.utf8))
    #expect(report.mods.first?.hiddenNullIndexBuffers == 2)
    #expect(report.mods.first?.skippedFiles == [])
    #expect(report.mods.first?.emptyBuffers == [])
    #expect(report.mods.first?.cloned == nil)
}

@Test func multiLineEngineMessagesAreKeptTogether() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let lines = [
        "Possible Mod Conflict: Duplicate TextureOverride hash=1a2b3c4d",
        "[\\Mods\\abc\\a.ini\\TextureOverrideBody]",
        "[\\Mods\\def\\b.ini\\TextureOverrideBody]",
        "If this is intentional, add a match_priority=n to suppress warning and disambiguate order",
        "Duplicate section found",
        " - [\\Mods\\abc\\a.ini\\ResourceBody]",
        "Unrecognised entry: pps-t0=ResourceTex",
        " - [TextureOverrideFace] @ [\\Mods\\def\\b.ini]",
        "Syntax Error in `post` command: `$info = $creditinfo`",
        "                                         ^ Unknown global variable: $creditinfo",
        "  [Present] @ [\\Mods\\def\\b.ini]",
        "Possible Mod Conflict: Duplicate TextureOverride hash=1a2b3c4d",
        "[\\Mods\\abc\\a.ini\\TextureOverrideBody]",
        "[\\Mods\\def\\b.ini\\TextureOverrideBody]",
        "If this is intentional, add a match_priority=n to suppress warning and disambiguate order",
        "[TextureOverrideLooksLikeASection]",
        "Statement \"endif\" missing \"if\"",
        " - [Present] @ [嚰梟]",
    ]
    let url = root.appendingPathComponent("genshin-1.d3d11_log.txt")
    try writeFile(Data(lines.joined(separator: "\n").utf8), to: url)
    let log = try #require(ModSupportStore.readEngineLog(url, modNames: ["abc": "Alpha", "def": "Delta"]))
    #expect(log.warnings.map(\.text) == [
        "Possible Mod Conflict: Duplicate TextureOverride hash=1a2b3c4d",
        "Duplicate section found",
        "Unrecognised entry: pps-t0=ResourceTex",
        "Unknown global variable: $creditinfo",
        "[TextureOverrideLooksLikeASection]",
        "Statement \"endif\" missing \"if\"",
    ])
    #expect(log.warnings.map(\.count) == [2, 1, 1, 1, 1, 1])
    #expect(log.warnings.map(\.kind) == [.conflict, .notUnderstood, .notUnderstood, .missingReference, .other, .notUnderstood])
    #expect(log.warnings[5].details == ["[Present]"])
    // A reload logs every INI warning again; only the latest load counts, and the banner isn't a message.
    let reloaded = root.appendingPathComponent("genshin-2.d3d11_log.txt")
    try writeFile(Data(([
        "D3D11 DLL starting init - v 0.0.0.0 - Mon Dec 14 19:20:00 2026",
        "Unknown global variable: $old",
        "Scope unbalanced",
        " - [\\Mods\\abc\\a.ini]",
        "",
        "------------------------------------------------------------------------------------------------------",
        " Reloading d3dx.ini...",
        "------------------------------------------------------------------------------------------------------",
        "",
        "D3D11 DLL starting init - v 0.0.0.0 - Mon Dec 14 19:26:18 2026",
        "Scope unbalanced",
        " - [\\Mods\\abc\\a.ini]",
        "> Reloaded config in 1.805s",
    ]).joined(separator: "\n").utf8), to: reloaded)
    let latest = try #require(ModSupportStore.readEngineLog(reloaded, modNames: ["abc": "Alpha"]))
    #expect(latest.warnings.map(\.text) == ["Scope unbalanced"])
    #expect(latest.warnings.map(\.count) == [1])
    #expect(latest.warnings[0].details == ["[\\Mods\\abc\\a.ini]"])
    #expect(ModSupportStore.withoutGarbledNamespace("[Present] @ [\\Mods\\胡桃\\a.ini]") == "[Present] @ [\\Mods\\胡桃\\a.ini]")
    #expect(ModSupportStore.withoutGarbledNamespace("[Present] @ [淌p]") == "[Present]")
    #expect(ModSupportStore.withoutGarbledNamespace("[Present] @ [p\u{1}]") == "[Present]")
    #expect(ModSupportStore.withoutGarbledNamespace("[Present] @ [abc]") == "[Present] @ [abc]")
    #expect(ModSupportStore.withoutGarbledNamespace("[Present] @ [胡.i]") == "[Present] @ [胡.i]")
    #expect(log.warnings[0].modNames == ["Alpha", "Delta"])
    #expect(log.warnings[0].details == ["[\\Mods\\abc\\a.ini\\TextureOverrideBody]", "[\\Mods\\def\\b.ini\\TextureOverrideBody]"])
    #expect(log.warnings[1].details == ["[\\Mods\\abc\\a.ini\\ResourceBody]"])
    #expect(log.warnings[2].modNames == ["Delta"])
    #expect(log.warnings[3].details == ["Syntax Error in `post` command: `$info = $creditinfo`", "[Present] @ [\\Mods\\def\\b.ini]"])
    #expect(log.warnings[3].modNames == ["Delta"])
}

@Test func otherLinesAndSettingEchoesNeverCrowdOutWarnings() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    // A Detailed log cut mid-session: no log_level line, so nothing is filtered.
    var lines = (0...ModSupportStore.maximumEngineWarnings).map { "routine line \($0)" }
    lines += ["match_priority=11", "allow_duplicate_hash = overrule", "Hash=000000004b21b3ba",
        "Unrecognised entry: endif", " - [Present] @ [\\Mods\\abc\\a.ini]",
        "Possible Mod Conflict: Duplicate TextureOverride hash=1a2b3c4d"]
    let url = root.appendingPathComponent("genshin-1.d3d11_log.txt")
    try writeFile(Data(lines.joined(separator: "\n").utf8), to: url)
    let log = try #require(ModSupportStore.readEngineLog(url, modNames: ["abc": "Alpha"]))
    let named = log.warnings.filter { $0.kind != .other }
    #expect(named.map(\.text) == ["Unrecognised entry: endif", "Possible Mod Conflict: Duplicate TextureOverride hash=1a2b3c4d"])
    #expect(named.map(\.kind) == [.notUnderstood, .conflict])
    #expect(log.warnings.filter { $0.kind == .other }.count == ModSupportStore.maximumEngineWarnings)
    #expect(log.truncated)
    #expect(ModSupportStore.kind(of: "match_priority=11") == .other)
    #expect(ModSupportStore.kind(of: "Failed to load custom texture resource C:\\windows\\system32\\a.dds: 0x80070003") == .resourceFailed)
    #expect(ModSupportStore.kind(of: "Scope unbalanced") == .notUnderstood)
    #expect(ModSupportStore.kind(of: "If this is intentional, add a match_priority=n to suppress warning") == .conflict)
    #expect(ModSupportStore.kind(of: "Unrecognised entry: allow_duplicate_hash=overrule") == .notUnderstood)
}

@Test func aDetailedLogIsRecognisedWithoutItsLevelLine() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    // Read from mid-session: no log_level line, but 3DMigoto's indented echo of a setting.
    let first = [
        "[TextureOverrideBody]",
        "  match_priority=11",
        "Unrecognised entry: endif",
        " - [Present] @ [\\Mods\\abc\\a.ini]",
        "override found for shader",
    ]
    let url = root.appendingPathComponent("genshin-1.d3d11_log.txt")
    try writeFile(Data(first.joined(separator: "\n").utf8), to: url)
    let log = try #require(ModSupportStore.readEngineLog(url, modNames: [:]))
    #expect(log.warnings.map(\.text) == ["Unrecognised entry: endif"])
    // A reload whose own log_level line was not read stays Detailed.
    let reloaded = root.appendingPathComponent("genshin-2.d3d11_log.txt")
    let lines = first + [" Reloading d3dx.ini...", "[Present]", "Shader not found: abc", "routine line"]
    try writeFile(Data(lines.joined(separator: "\n").utf8), to: reloaded)
    let latest = try #require(ModSupportStore.readEngineLog(reloaded, modNames: [:]))
    #expect(latest.warnings.map(\.text) == ["Shader not found: abc"])
}

@Test func aDetailedEngineLogKeepsOnlyWarnings() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let lines = [
        "D3D11 DLL starting init - v 0.0.0.0 - Mon Dec 14 19:20:00 2026",
        "Game path: C:\\Games\\GenshinImpact.exe",
        "3DMigoto path: C:\\Games\\d3d11.dll",
        "----------- d3dx.ini settings -----------",
        "[Logging]",
        "  log_level=info",
        "[Present]",
        "  run = CommandListSkin",
        "Unrecognised entry: pps-t0=ResourceTex",
        " - [TextureOverrideBody] @ [\\Mods\\abc\\a.ini]",
        "    ReloadShader shader not found: body",
        "  override found for shader",
        "Failed to load custom texture resource \\Mods\\abc\\tex.dds: 0x80070002",
        "Substantiated custom Texture2D [ResourceTex], bind_flags=0x008",
        "Syntax Error in `post` command: `$x = $`",
        "                                      ^ Invalid variable: $",
        "  [Present] @ [\\Mods\\abc\\a.ini]",
        "shaders\\a.hlsl(3,1): error X3000: syntax error",
    ]
    let url = root.appendingPathComponent("genshin-1.d3d11_log.txt")
    try writeFile(Data(lines.joined(separator: "\n").utf8), to: url)
    let log = try #require(ModSupportStore.readEngineLog(url, modNames: ["abc": "Alpha"]))
    #expect(log.warnings.map(\.text) == [
        "Unrecognised entry: pps-t0=ResourceTex",
        "Failed to load custom texture resource \\Mods\\abc\\tex.dds: 0x80070002",
        "Invalid variable: $",
        "shaders\\a.hlsl(3,1): error X3000: syntax error",
    ])
    // At "Problems only" there is no log_level line and no settings echo; then every line is a
    // message, as before, but the paths after the start banner are not.
    let plain = root.appendingPathComponent("genshin-2.d3d11_log.txt")
    let unmarked = lines.filter { !$0.contains("log_level=") && !$0.hasPrefix("  run =") }
    try writeFile(Data(unmarked.joined(separator: "\n").utf8), to: plain)
    let all = try #require(ModSupportStore.readEngineLog(plain, modNames: ["abc": "Alpha"]))
    #expect(all.warnings.count == 10)
    #expect(!all.warnings.contains { $0.text.hasPrefix("Game path") || $0.text.hasPrefix("3DMigoto path") })
}

@Test func aLargeEngineLogIsReadAtItsStartAndEnd() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    var data = Data([
        "D3D11 DLL starting init - v 0.0.0.0 - Mon Dec 14 19:20:00 2026",
        "Unknown global variable: $early",
        " - [Present] @ [\\Mods\\abc\\a.ini]",
        "",
    ].joined(separator: "\n").utf8)
    let fillerText = "filler " + String(repeating: "x", count: 192)
    let filler = Data((fillerText + "\n").utf8)
    while data.count <= 2 * ModSupportStore.maximumEngineLogBytes { data.append(filler) }
    data.append(Data("[MacGacha left out 5 bytes here]\nUnknown global variable: $late\n - [Present] @ [\\Mods\\def\\b.ini]\n".utf8))
    let url = root.appendingPathComponent("genshin-1.d3d11_log.txt")
    try writeFile(data, to: url)
    let log = try #require(ModSupportStore.readEngineLog(url, modNames: ["abc": "Alpha", "def": "Delta"]))
    #expect(log.warnings.map(\.text) == ["Unknown global variable: $early", fillerText, "Unknown global variable: $late"])
    #expect(log.warnings.map(\.modNames) == [["Alpha"], [], ["Delta"]])
}
