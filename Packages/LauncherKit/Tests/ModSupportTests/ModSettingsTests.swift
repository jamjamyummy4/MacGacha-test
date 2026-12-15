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

/// A mod with an in-game menu: no keys change its settings, its menu does.
private let menuINI = """
[Constants]
global persist $menu_hair = 0
global persist $show_menu = 0
global persist $scale = 1.0
global $mouse = 0

[CommandListClickHair]
if $menu_hair == 2
    $menu_hair = 3
else if $menu_hair >= 1
    $menu_hair = 2
endif
$scale = 1.0 + $mouse

[KeyMenu]
key = XB_LEFT_SHOULDER XB_Y
key = no_modifiers VK_F6
type = toggle
$show_menu = 0,1

[KeyPadOnly]
key = XB_START
$show_menu = 1
"""

@Test func settingOptionsComeFromEverywhereTheModUsesThem() {
    let controls = ModControls.parse(menuINI, file: "Menu.ini")
    #expect(controls.persistent.map(\.name) == ["$menu_hair", "$show_menu", "$scale"])
    let hair = controls.persistent[0]
    #expect(controls.options(for: hair) == ["0", "1", "2", "3"])
    #expect(controls.keys(changing: hair).isEmpty)
    // "1.0 + $mouse" is an expression, not a value.
    #expect(controls.options(for: controls.persistent[2]) == ["1.0"])
    #expect(controls.options(for: controls.persistent[1]) == ["0", "1"])
    #expect(controls.keys(changing: controls.persistent[1]).map(\.section) == ["KeyMenu", "KeyPadOnly"])
}

@Test func keyboardAndControllerLinesAreBothKept() {
    let controls = ModControls.parse(menuINI, file: "Menu.ini")
    let menu = controls.keys[0]
    #expect(menu.key == "no_modifiers VK_F6")
    #expect(menu.otherKeys == ["XB_LEFT_SHOULDER XB_Y"])
    #expect(controls.keys[1].key == "XB_START")
    #expect(ModKeyNames.display("XB_LEFT_SHOULDER XB_Y") == "Pad Left Shoulder + Pad Y")
    #expect(ModKeyNames.display("VK_LBUTTON") == "Left Click")
}

@Test func rebindingChangesTheKeyboardLineAndKeepsItsGuards() throws {
    // A plain key keeps "must be pressed alone".
    let plain = try #require(ModControls.rebinding(menuINI, section: "KeyMenu", back: false, to: "6"))
    #expect(plain == menuINI.replacingOccurrences(of: "key = no_modifiers VK_F6", with: "key = no_modifiers 6"))
    // Modifiers replace it.
    let chord = try #require(ModControls.rebinding(menuINI, section: "KeyMenu", back: false, to: "ctrl alt 1"))
    #expect(chord.contains("key = XB_LEFT_SHOULDER XB_Y\nkey = ctrl alt 1\n"))
    // A controller-only section gets a keyboard line after its controller one.
    let added = try #require(ModControls.rebinding(menuINI, section: "KeyPadOnly", back: false, to: "VK_F7"))
    #expect(added.hasSuffix("key = XB_START\nkey = VK_F7\n$show_menu = 1"))
    #expect(ModKeyNames.keepingGuards(of: "ctrl alt 0 no_shift", in: "ctrl 1") == "no_shift ctrl 1")
    #expect(ModKeyNames.keepingGuards(of: "no_shift 0", in: "shift 1") == "shift 1")
    #expect(ModKeyNames.keepingGuards(of: "no_ctrl no_alt 0", in: "lctrl 1") == "no_alt lctrl 1")
}

@Test func aSettingLineIsRewrittenInPlaceOrAddedToConstants() {
    let file = Data("; header\r\n[Constants]\r\n$\\Mods\\A\\m.ini\\x = 1\r\n\r\n[Other]\r\ny = 2\r\n".utf8)
    let changed = ModUserConfigMerge.setting(file, key: "$\\mods\\a\\m.ini\\x", to: "4")
    #expect(String(decoding: changed, as: UTF8.self)
        == "; header\r\n[Constants]\r\n$\\Mods\\A\\m.ini\\x = 4\r\n\r\n[Other]\r\ny = 2\r\n")
    let added = ModUserConfigMerge.setting(file, key: "$\\mods\\b\\m.ini\\z", to: "2")
    #expect(String(decoding: added, as: UTF8.self)
        == "; header\r\n[Constants]\r\n$\\Mods\\A\\m.ini\\x = 1\r\n$\\mods\\b\\m.ini\\z = 2\r\n\r\n[Other]\r\ny = 2\r\n")
    #expect(String(decoding: ModUserConfigMerge.setting(nil, key: "$\\a\\x", to: "1"), as: UTF8.self)
        == "[Constants]\n$\\a\\x = 1\n")
}

@Test func settingsChangeTheSavedFileOrTheRunningGame() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Menu Mod", extra: ["Menu.ini": Data(menuINI.utf8)]))
    let menu = try await mod(named: "Menu Mod", in: store)

    // Not running: the saved settings change.
    var settings = try await store.modSettings(modID: menu.id, sessionDirectory: nil)
    #expect(!settings.isLive)
    #expect(settings.settings.map(\.value) == ["0", "0", "1.0"])
    #expect(try await store.setModSetting(modID: menu.id, settingID: "menu.ini|$menu_hair", to: "2",
        sessionDirectory: nil) == .saved)
    settings = try await store.modSettings(modID: menu.id, sessionDirectory: nil)
    #expect(settings.settings[0].value == "2" && settings.settings[0].isSaved)
    await #expect(throws: (any Error).self) {
        try await store.setModSetting(modID: menu.id, settingID: "menu.ini|$menu_hair", to: "nan", sessionDirectory: nil)
    }

    // Running: the game's own file changes, and the saved settings stay
    // until the session is harvested, which keeps the new value.
    try await store.setInjectionEnabled(true, acknowledgingRisk: true)
    let prepared = try #require(try await store.prepareLaunch(gameID: "starrail", runtimeBundleID: fixtureRuntime,
        backendD3D11: makeBackend(root: root)))
    let session = prepared.sessionDirectory
    // While a session is open, the saved settings can't change under it.
    await #expect(throws: ModSettingsSessionActive.self) {
        try await store.setModSetting(modID: menu.id, settingID: "menu.ini|$menu_hair", to: "1", sessionDirectory: nil)
    }
    #expect(try await store.setModSetting(modID: menu.id, settingID: "menu.ini|$menu_hair", to: "3",
        sessionDirectory: session) == .live)
    settings = try await store.modSettings(modID: menu.id, sessionDirectory: session)
    #expect(settings.isLive && settings.settings[0].value == "3")
    #expect(try await store.modSettings(modID: menu.id, sessionDirectory: nil).settings[0].value == "2")

    _ = try await store.finishLaunch(sessionDirectory: session)
    #expect(try await store.modSettings(modID: menu.id, sessionDirectory: nil).settings[0].value == "3")
    // A finished session is never written.
    await #expect(throws: (any Error).self) {
        try await store.setModSetting(modID: menu.id, settingID: "menu.ini|$menu_hair", to: "1", sessionDirectory: session)
    }
}

@Test func settingsSavedUnderAnEarlierCopyCanBeUsed() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Menu Mod", extra: ["Menu.ini": Data(menuINI.utf8)]))
    let menu = try await mod(named: "Menu Mod", in: store)
    let url = root.appendingPathComponent("import/d3dx_user.ini")
    try writeFile(Data("[Constants]\n$\\mods\\menu-old-1234\\menu.ini\\menu_hair = 3\n$\\mods\\menu-old-1234\\menu.ini\\scale = 2\n".utf8),
        to: url)
    _ = try await store.importUserSettings(from: url)

    let adoptable = try #require(try await store.modSettings(modID: menu.id, sessionDirectory: nil).adoptable)
    #expect(adoptable == ModSettingsAdoption(modID: "menu-old-1234", values: 2))
    #expect(try await store.adoptModSettings(modID: menu.id, from: "menu-old-1234") == 2)
    let settings = try await store.modSettings(modID: menu.id, sessionDirectory: nil)
    #expect(settings.settings.map(\.value) == ["3", "0", "2"])
    #expect(settings.adoptable == nil)
}
