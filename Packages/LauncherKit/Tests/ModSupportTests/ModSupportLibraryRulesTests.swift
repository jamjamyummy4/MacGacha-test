// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
@testable import ModSupport
import Testing

private func text(_ data: Data?) -> String? { data.flatMap { String(data: $0, encoding: .utf8) } }

private func installedStore(_ root: URL) async throws -> ModSupportStore {
    let store = ModSupportStore(paths: appPaths(root))
    let package = try PackageFixture(root: root)
    try await store.install(manifest: package.manifest(), archive: package.archive)
    try await store.setInjectionEnabled(true, acknowledgingRisk: true)
    return store
}

private func libraryMod(_ library: URL, _ name: String, ini: String = "[TextureOverride]\nhash = fixture\n")
    throws -> URL {
    let folder = library.appendingPathComponent(name, isDirectory: true)
    try writeFile(Data(ini.utf8), to: folder.appendingPathComponent("mod.ini"))
    return folder
}

private func launch(_ store: ModSupportStore, root: URL) async throws -> PreparedModLaunch {
    try #require(try await store.prepareLaunch(gameID: "starrail", runtimeBundleID: fixtureRuntime,
        backendD3D11: try makeBackend(root: root)))
}

private func sessionMods(_ prepared: PreparedModLaunch) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath:
        prepared.sessionDirectory.appendingPathComponent("payload/Mods").path)) ?? []).sorted()
}

// MARK: - DISABLED folder names

@Test func disabledFolderNamesMatchTheEngine() {
    #expect(isDisabledByName("DISABLED_Lynette"))
    #expect(isDisabledByName("disabled lynette"))
    #expect(isDisabledByName("DISABLEDLynette"))
    #expect(!isDisabledByName("Lynette DISABLED"))
    #expect(nameWithoutDisabledPrefix("DISABLED_Lynette") == "Lynette")
    #expect(nameWithoutDisabledPrefix("DISABLED - Lynette") == "Lynette")
    #expect(nameWithoutDisabledPrefix("Disabled") == "Disabled")
    #expect(nameWithoutDisabledPrefix("Lynette") == "Lynette")
}

@Test func disabledFoldersAreListedButLockedOff() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    let library = try await store.modsDirectoryURL()
    _ = try libraryMod(library, "DISABLED_Old Outfit")
    #expect(try await store.refreshModLibrary().added == 1)
    let mod = try #require(try await store.snapshot().mods.first)
    #expect(mod.disabledByName)
    #expect(!mod.enabled)
    await #expect(throws: LauncherError.self) { try await store.setModEnabled(id: mod.id, enabled: true) }
    #expect(sessionMods(try await launch(store, root: root)).isEmpty)
}

@Test func renamingAFolderToDisabledKeepsTheSameMod() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    let library = try await store.modsDirectoryURL()
    let folder = try libraryMod(library, "Firefly")
    _ = try await store.refreshModLibrary()
    let mod = try #require(try await store.snapshot().mods.first)
    try await store.setModEnabled(id: mod.id, enabled: true)
    #expect(sessionMods(try await launch(store, root: root)) == [mod.id])

    let disabled = library.appendingPathComponent("DISABLED_Firefly", isDirectory: true)
    try FileManager.default.moveItem(at: folder, to: disabled)
    let renamed = try await store.refreshModLibrary()
    #expect(renamed.added == 0 && renamed.removed == 0)
    let off = try #require(try await store.snapshot().mods.first)
    #expect(off.id == mod.id && off.name == "Firefly" && off.disabledByName)
    // 3DMigoto would skip the folder, so the launch leaves it out.
    #expect(sessionMods(try await launch(store, root: root)).isEmpty)

    try FileManager.default.moveItem(at: disabled, to: folder)
    _ = try await store.refreshModLibrary()
    let back = try #require(try await store.snapshot().mods.first)
    #expect(back.id == mod.id && back.enabled && !back.disabledByName && back.folderPath == "Firefly")
    #expect(sessionMods(try await launch(store, root: root)) == [mod.id])
}

@Test func aFolderAndItsDisabledCopyStayTwoMods() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    let library = try await store.modsDirectoryURL()
    _ = try libraryMod(library, "Firefly")
    _ = try await store.refreshModLibrary()
    _ = try libraryMod(library, "DISABLED_Firefly")
    #expect(try await store.refreshModLibrary().added == 1)
    let mods = try await store.snapshot().mods
    #expect(Set(mods.map(\.folderPath)) == ["Firefly", "DISABLED_Firefly"])
}

@Test func importingADisabledFolderStartsLockedOff() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "DISABLED_Test"))
    let mod = try #require(try await store.snapshot().mods.first)
    #expect(mod.disabledByName && !mod.enabled)
}

// MARK: - Importing a d3dx_user.ini

@Test func userSettingsFolderNamesAreTranslatedToModIDs() throws {
    let input = "[Constants]\r\n$\\mods\\characters\\lynette mod\\merged.ini\\swap = 3\r\n"
        + "$\\mods\\gone\\mod.ini\\x = 1\r\n$\\global\\texfx\\mode = 2\r\n"
    let result = ModUserConfigMerge.translatingModFolders(Data(input.utf8)) {
        $0 == "lynette mod" ? "lynette-mod" : nil
    }
    #expect(result.variables == 3)
    #expect(result.unmatched == ["gone"])
    #expect(text(result.data) == "[Constants]\r\n$\\mods\\lynette-mod\\merged.ini\\swap = 3\r\n"
        + "$\\mods\\gone\\mod.ini\\x = 1\r\n$\\global\\texfx\\mode = 2\r\n")

    let noHeader = ModUserConfigMerge.translatingModFolders(Data("$x = 1\n".utf8)) { _ in nil }
    #expect(text(noHeader.data) == "[Constants]\n$x = 1\n")
}

@Test func importedUserSettingsOverlayTheSavedOnes() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    let library = try await store.modsDirectoryURL()
    _ = try libraryMod(library, "Lynette Mod")
    _ = try await store.refreshModLibrary()
    let mod = try #require(try await store.snapshot().mods.first)
    try await store.setModEnabled(id: mod.id, enabled: true)

    // Something saved earlier that the imported file doesn't mention.
    let first = try await launch(store, root: root)
    let userINI = first.sessionDirectory.appendingPathComponent("payload/d3dx_user.ini")
    try writeFile(Data("[Constants]\r\n$costume_mods = 1\r\n".utf8), to: userINI)
    #expect(try await store.finishLaunch(sessionDirectory: first.sessionDirectory) == .stored)

    let file = root.appendingPathComponent("windows/d3dx_user.ini")
    try writeFile(Data(("[Constants]\r\n$\\mods\\Lynette Mod\\mod.ini\\swap = 3\r\n"
        + "$\\mods\\Elsewhere\\mod.ini\\x = 1\r\n").utf8), to: file)
    let result = try await store.importUserSettings(from: file)
    #expect(result.variables == 2)
    #expect(result.unmatchedFolders == ["Elsewhere"])

    let next = try await launch(store, root: root)
    let seeded = try #require(text(try Data(contentsOf:
        next.sessionDirectory.appendingPathComponent("payload/d3dx_user.ini"))))
    #expect(seeded.contains("$\\mods\\\(mod.id)\\mod.ini\\swap = 3\r\n"))
    #expect(seeded.contains("$costume_mods = 1\r\n"))
    // The previous version is backed up, so the import can be undone.
    #expect(try await store.userSettingsBackups().count == 1)

    let notINI = root.appendingPathComponent("windows/readme.txt")
    try writeFile(Data("just some notes\n".utf8), to: notINI)
    await #expect(throws: LauncherError.self) { _ = try await store.importUserSettings(from: notINI) }
}
