// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
@testable import ModSupport
import Testing

private func installedStore(_ root: URL) async throws -> ModSupportStore {
    let store = ModSupportStore(paths: appPaths(root))
    let package = try PackageFixture(root: root)
    try await store.install(manifest: package.manifest(), archive: package.archive)
    return store
}

private func mod(named name: String, in store: ModSupportStore) async throws -> ManagedMod {
    try #require(try await store.snapshot().mods.first { $0.name == name })
}

private let toggleINI = """
namespace = Alice\\Summer\r
\r
[Constants]\r
global persist $swapvar = 0\r
global $active = 0\r
global persist   $jacket = 1\r
\r
; Toggle jacket\r
[KeyJacket]\r
condition = $active == 1\r
key = VK_DOWN\r
type = cycle\r
$jacket = 0,1\r
\r
;-----------------\r
[KeySwapOutfit]\r
key = ctrl alt 1\r
back = ctrl alt 2\r
type = cycle\r
$swapvar = 0, 1, 2\r
\r
[KeyHoldGlow]\r
key = G\r
type = hold\r
$glow = 1\r
\r
[TextureOverrideAliceBody]\r
hash = 12345678\r
"""

@Test func modINIKeysAndPersistentVariablesAreRead() {
    let controls = ModControls.parse(toggleINI, file: "Summer/Alice.ini")
    #expect(controls.namespaces == ["Summer/Alice.ini": "Alice\\Summer"])
    #expect(controls.persistent.map(\.name) == ["$swapvar", "$jacket"])
    #expect(controls.persistent.map(\.value) == ["0", "1"])
    #expect(controls.keys.map(\.section) == ["KeyJacket", "KeySwapOutfit", "KeyHoldGlow"])
    let jacket = controls.keys[0]
    #expect(jacket.id == "summer/alice.ini|keyjacket")
    #expect(jacket.key == "VK_DOWN")
    #expect(jacket.condition == "$active == 1")
    #expect(jacket.comment == "Toggle jacket")
    #expect(jacket.states == 2)
    let outfit = controls.keys[1]
    #expect(outfit.comment == nil)
    #expect(outfit.back == "ctrl alt 2")
    #expect(outfit.variables == [ModKeyBinding.Variable(name: "$swapvar", values: ["0", "1", "2"])])
    #expect(outfit.states == 3)
    #expect(controls.keys[2].type == "hold" && controls.keys[2].states == 2)
    #expect(controls.conditionalKeys == 1)
    #expect(ModControls.parse("[TextureOverrideX]\nhash = 1\n", file: "a.ini").keys.isEmpty)
}

@Test func rebindingAndDefaultsChangeOnlyTheirLine() throws {
    let rebound = try #require(ModControls.rebinding(toggleINI, section: "keyswapoutfit", back: false, to: "VK_F5"))
    #expect(rebound == toggleINI.replacingOccurrences(of: "key = ctrl alt 1\r", with: "key = VK_F5\r"))
    let back = try #require(ModControls.rebinding(toggleINI, section: "KeySwapOutfit", back: true, to: "shift VK_F6"))
    #expect(back == toggleINI.replacingOccurrences(of: "back = ctrl alt 2\r", with: "back = shift VK_F6\r"))
    // No back key in this section, and no such section.
    #expect(ModControls.rebinding(toggleINI, section: "KeyJacket", back: true, to: "A") == nil)
    #expect(ModControls.rebinding(toggleINI, section: "KeyMissing", back: false, to: "A") == nil)

    let changed = try #require(ModControls.settingDefault(toggleINI, variable: "$JACKET", to: "0"))
    #expect(changed == toggleINI.replacingOccurrences(of: "global persist   $jacket = 1\r", with: "global persist   $jacket = 0\r"))
    // Not persistent, so not a default MacGacha changes.
    #expect(ModControls.settingDefault(toggleINI, variable: "$active", to: "1") == nil)
}

@Test func macKeysBecome3DMigotoKeyNames() {
    #expect(ModKeyNames.combination(keyCode: 0x7D, control: false, option: false, shift: false) == "VK_DOWN")
    #expect(ModKeyNames.combination(keyCode: 0x12, control: true, option: true, shift: false) == "ctrl alt 1")
    #expect(ModKeyNames.combination(keyCode: 0x00, control: false, option: false, shift: true) == "shift A")
    #expect(ModKeyNames.combination(keyCode: 0x60, control: false, option: false, shift: false) == "VK_F5")
    // Caps Lock has no key name here.
    #expect(ModKeyNames.combination(keyCode: 0x39, control: false, option: false, shift: false) == nil)
    #expect(ModKeyNames.display("ctrl alt VK_UP") == "Ctrl + Alt + ↑")
    #expect(ModKeyNames.display("no_modifiers VK_NUMPAD5") == "Num 5")
    #expect(ModKeyNames.display("VK_F10") == "F10")
    #expect(ModKeyNames.isValid("ctrl VK_F1"))
    #expect(!ModKeyNames.isValid("VK_F1\n[Inject]"))
    #expect(!ModKeyNames.isValid(""))
}

@Test func keysCanBeReboundAsUndoableINIEdits() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Alice Summer",
        extra: ["mod.ini": Data(toggleINI.utf8), "DISABLED_old.ini": Data("[KeyOld]\nkey = 9\n".utf8)]))
    let alice = try await mod(named: "Alice Summer", in: store)
    let controls = try await store.modControls(modID: alice.id)
    // The DISABLED file is skipped, as 3DMigoto skips it.
    #expect(controls.keys.map(\.section) == ["KeyJacket", "KeySwapOutfit", "KeyHoldGlow"])
    #expect(try await store.modKeyCounts() == [alice.id: 5])

    let edit = try await store.keyRebindEdit(modID: alice.id, file: "mod.ini", section: "KeyJacket", to: "VK_UP")
    let result = try await store.applyLibraryEdits([edit])
    #expect(try await store.modControls(modID: alice.id).keys[0].key == "VK_UP")
    _ = try await store.undoLibraryChange(id: try #require(result.change).id)
    #expect(try await store.modControls(modID: alice.id).keys[0].key == "VK_DOWN")

    await #expect(throws: LauncherError.self) {
        _ = try await store.keyRebindEdit(modID: alice.id, file: "mod.ini", section: "KeyJacket", to: "A\n[X]")
    }
    // An INI that isn't UTF-8 is never rewritten.
    try await store.importMod(from: makeModFolder(root: root, name: "Latin",
        extra: ["mod.ini": Data([0x5B, 0x4B, 0x65, 0x79, 0x41, 0x5D, 0x0A, 0x6B, 0x65, 0x79, 0x3D, 0x41, 0x0A, 0x3B, 0xE9, 0x0A])]))
    let latin = try await mod(named: "Latin", in: store)
    #expect(try await store.modControls(modID: latin.id).unreadableFiles == ["mod.ini"])
    await #expect(throws: ModININotText.self) {
        _ = try await store.keyRebindEdit(modID: latin.id, file: "mod.ini", section: "KeyA", to: "B")
    }
}

@Test func modInfoIsKeptByIDAndTheAgentsIsUndoable() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "summer vodyanitsa toggle",
        extra: ["mod.ini": Data(toggleINI.utf8)]))
    let summer = try await mod(named: "summer vodyanitsa toggle", in: store)

    try await store.saveModInfo(ModInfo(summary: "  Summer outfit \n", tags: ["Outfit", "outfit", " ", "Summer"]),
        for: summer.id)
    var info = try #require(await store.modInfo()[summer.id])
    #expect(info.summary == "Summer outfit")
    #expect(info.tags == ["Outfit", "Summer"])

    // A rename keeps the first name; it survives moves and later renames.
    try await store.applyLibraryEdits([.rename(modID: summer.id, name: "Vodyanitsa"),
        .move(modID: summer.id, toFolder: "Summer Mods")])
    try await store.applyLibraryEdits([.rename(modID: summer.id, name: "Vodyanitsa Summer")])
    info = try #require(await store.modInfo()[summer.id])
    #expect(info.originalName == "summer vodyanitsa toggle")
    #expect(info.summary == "Summer outfit")

    // The agent's info is added to the user's, only for keys the mod has, and History undoes it.
    let result = try await store.applyLibraryEdits([.addInfo(modID: summer.id, info: ModInfo(
        summary: "Summer outfit for Vodyanitsa's default look", tags: ["Toggles", "summer"],
        keyNotes: ["mod.ini|keyjacket": "Jacket on and off", "mod.ini|keynothere": "?"]))], kind: .agent)
    info = try #require(await store.modInfo()[summer.id])
    #expect(info.summary == "Summer outfit for Vodyanitsa's default look")
    // The agent's "Toggles" is dropped: MacGacha adds that tag itself.
    #expect(info.tags == ["Outfit", "Summer"])
    #expect(info.keyNotes == ["mod.ini|keyjacket": "Jacket on and off"])
    #expect(info.originalName == "summer vodyanitsa toggle")
    _ = try await store.undoLibraryChange(id: try #require(result.change).id)
    #expect(try #require(await store.modInfo()[summer.id]).summary == "Summer outfit")
}

@Test func modsRenamedBeforeInfoExistedGetTheirOldNameFromHistory() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Old Name"))
    let old = try await mod(named: "Old Name", in: store)
    try await store.applyLibraryEdits([.rename(modID: old.id, name: "New Name")])
    // As if the rename happened in a version without mod-info.json.
    let info = root.appendingPathComponent("app")
    for case let url as URL in FileManager.default.enumerator(at: info, includingPropertiesForKeys: nil)!.allObjects
    where url.lastPathComponent == "mod-info.json" {
        try FileManager.default.removeItem(at: url)
    }
    #expect(await store.modInfo()[old.id]?.originalName == "Old Name")
}

@Test func theAgentDescribesModsAndTheirKeys() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Alice Summer",
        extra: ["mod.ini": Data(toggleINI.utf8)]))
    let alice = try await mod(named: "Alice Summer", in: store)
    try await store.saveModInfo(ModInfo(tags: ["Mine"]), for: alice.id)

    let briefing = try await store.agentBriefing(ModAgentRequest(modIDs: [alice.id], sort: false, describe: true))
    #expect(briefing.instructions.contains("Describe:"))
    #expect(briefing.library.contains("mod.ini|keyjacket"))
    #expect(briefing.library.contains("\"tags\":[\"Mine\"]"))
    // With Describe on, the INI text shows where the key variables are used.
    #expect(briefing.library.contains("iniText"))

    let answer = #"{"summary": "s", "notes": [], "edits": [{"op": "describe", "mod": "\#(alice.id)", "description": "Summer outfit", "tags": ["Outfit"], "keys": [{"key": "mod.ini|KeyJacket", "does": "Jacket on and off"}], "reason": "r"}, {"op": "describe", "mod": "\#(alice.id)", "reason": "nothing to say"}]}"#
    let plan = try ModAgentPlan.parse(answer, allowedModIDs: [alice.id])
    #expect(plan.proposals.map(\.edit) == [.addInfo(modID: alice.id, info: ModInfo(summary: "Summer outfit",
        tags: ["Outfit"], keyNotes: ["mod.ini|keyjacket": "Jacket on and off"]))])
    #expect(plan.rejected.count == 1)
}

private let plainINI = """
[Constants]
global persist $outfit = 0

[KeyOutfit]
key = 5
type = cycle
$outfit = 0,1,2,3
"""

private func importSettings(_ text: String, root: URL, into store: ModSupportStore) async throws {
    let url = root.appendingPathComponent("import-\(UUID().uuidString)/d3dx_user.ini")
    try writeFile(Data(text.utf8), to: url)
    _ = try await store.importUserSettings(from: url)
}

@Test func savedValuesAreFoundUnderTheModsFolderOrItsNamespace() {
    let plain = ModPersistentVariable(file: "Sub/Mod.ini", name: "$Outfit", value: "0")
    #expect(ModSupportStore.savedValueKey(of: plain, mod: "AbC", namespace: nil) == "$\\mods\\abc\\sub\\mod.ini\\outfit")
    #expect(ModSupportStore.savedValueKey(of: plain, mod: "abc", namespace: "Alice\\Summer\\")
        == "$\\alice\\summer\\outfit")
    #expect(ModSupportStore.savedValues(Data("[Constants]\r\n$\\mods\\a\\m.ini\\x = 2\r\n".utf8))
        == ["$\\mods\\a\\m.ini\\x": "2"])
}

@Test func savedSettingsBecomeStartingValuesAndTheOriginalsComeBack() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Alice Summer",
        extra: ["mod.ini": Data(toggleINI.utf8)]))
    try await store.importMod(from: makeModFolder(root: root, name: "Plain", extra: ["mod.ini": Data(plainINI.utf8)]))
    let alice = try await mod(named: "Alice Summer", in: store)
    let plain = try await mod(named: "Plain", in: store)
    try await importSettings("[Constants]\n$\\alice\\summer\\swapvar = 2\n$\\alice\\summer\\jacket = 1\n"
        + "$\\mods\\\(plain.id)\\mod.ini\\outfit = 3\n", root: root, into: store)
    #expect(await store.modSavedSettings(modID: alice.id) == ["mod.ini|$swapvar": "2", "mod.ini|$jacket": "1"])

    let ids = [alice.id, plain.id]
    let change = try await store.savedSettingsDefaultsChange(modIDs: ids)
    // $jacket is already 1 in the INI.
    #expect(change.values == 2)
    #expect(change.edits.count == 2)
    let result = try await store.applyLibraryEdits(change.edits, kind: .edit, subject: "Saved settings")
    #expect(try #require(result.change).editedFiles == 2)
    #expect(try await store.modControls(modID: alice.id).persistent.map(\.value) == ["2", "1"])
    #expect(try await store.modControls(modID: plain.id).persistent.map(\.value) == ["3"])
    #expect(await store.modInfo()[plain.id]?.originalDefaults == ["mod.ini|$outfit": "0"])
    // Nothing left to change.
    #expect(try await store.savedSettingsDefaultsChange(modIDs: ids).edits.isEmpty)

    let restore = try await store.originalDefaultsChange(modIDs: [plain.id])
    #expect(restore.values == 1)
    try await store.applyLibraryEdits(restore.edits)
    #expect(try await store.modControls(modID: plain.id).persistent.map(\.value) == ["0"])
    #expect(try await store.modControls(modID: alice.id).persistent.map(\.value) == ["2", "1"])
}

@Test func presetsSwitchWhichModsAreOnAndTheirSettings() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Plain", extra: ["mod.ini": Data(plainINI.utf8)]))
    try await store.importMod(from: makeModFolder(root: root, name: "Other"))
    let plain = try await mod(named: "Plain", in: store)
    let other = try await mod(named: "Other", in: store)
    try await store.applyLibraryEdits([.setEnabled(modID: plain.id, enabled: true),
        .setEnabled(modID: other.id, enabled: true)])
    try await importSettings("$\\mods\\\(plain.id)\\mod.ini\\outfit = 2\n", root: root, into: store)
    let both = try await store.savePreset(named: "Both")
    #expect(both.enabledMods.sorted() == [plain.id, other.id].sorted())
    #expect(both.hasSettings)

    try await store.applyLibraryEdits([.setEnabled(modID: other.id, enabled: false)])
    try await importSettings("$\\mods\\\(plain.id)\\mod.ini\\outfit = 3\n", root: root, into: store)
    try await store.savePreset(named: "Plain only")
    // The same name replaces a preset.
    let replaced = try await store.savePreset(named: "plain ONLY")
    #expect(await store.modPresets().map(\.name) == ["Both", "plain ONLY"])

    let applied = try await store.applyPreset(id: both.id)
    #expect(applied.missing == 0)
    let change = try #require(applied.result.change)
    #expect(change.kind == .preset && change.switchedMods == 1)
    #expect(try await store.snapshot().mods.allSatisfy(\.enabled))
    #expect(await store.modSavedSettings(modID: plain.id) == ["mod.ini|$outfit": "2"])

    _ = try await store.applyPreset(id: replaced.id)
    #expect(try await mod(named: "Other", in: store).enabled == false)
    #expect(await store.modSavedSettings(modID: plain.id) == ["mod.ini|$outfit": "3"])

    try await store.deletePreset(id: both.id)
    #expect(await store.modPresets().map(\.id) == [replaced.id])
    await #expect(throws: LauncherError.self) { _ = try await store.applyPreset(id: both.id) }
}
