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

@Test func modFoldersHoldModsAndMovesKeepIDsThroughRefreshAndUndo() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Firefly Maid"))
    try await store.importMod(from: makeModFolder(root: root, name: "Kafka Coat"))
    let firefly = try await mod(named: "Firefly Maid", in: store)
    let library = try await store.modsDirectoryURL()

    let result = try await store.applyLibraryEdits([.createFolder("Firefly"),
        .move(modID: firefly.id, toFolder: "Firefly")])
    #expect(result.skipped.isEmpty)
    var snapshot = try await store.snapshot()
    #expect(snapshot.folders == ["Firefly"])
    let moved = try await mod(named: "Firefly Maid", in: store)
    #expect(moved.id == firefly.id)
    #expect(moved.folderPath == "Firefly/Firefly Maid")
    #expect(moved.group == "Firefly")
    #expect(moved.enabled == firefly.enabled)
    #expect(FileManager.default.fileExists(atPath:
        library.appendingPathComponent("Firefly/\(ModSupportConstants.modFolderMarker)").path))
    #expect(FileManager.default.fileExists(atPath: library.appendingPathComponent("Firefly/Firefly Maid/mod.ini").path))
    #expect(FileManager.default.fileExists(atPath: library.appendingPathComponent(ModLibraryNotes.readmeName).path))

    // The sorted layout is stable: notes and markers aren't mods.
    #expect(try await store.refreshModLibrary().changed == false)

    // Undo puts the mod back and removes the folder it emptied.
    let history = try await store.libraryHistory()
    #expect(history.count == 1)
    #expect(history[0].movedMods == 1)
    let undo = try await store.undoLibraryChange(id: history[0].id)
    #expect(undo.keptSteps.isEmpty)
    snapshot = try await store.snapshot()
    #expect(snapshot.folders.isEmpty)
    #expect(try await mod(named: "Firefly Maid", in: store).folderPath == firefly.folderPath)
    #expect(try await store.libraryHistory().first?.undone == true)

    // Sorting in Finder: a mod dragged into a marked folder keeps its ID.
    try await store.applyLibraryEdits([.createFolder("Kafka")])
    let kafka = try await mod(named: "Kafka Coat", in: store)
    try FileManager.default.moveItem(at: library.appendingPathComponent(kafka.folderPath),
        to: library.appendingPathComponent("Kafka/\(kafka.folderName)"))
    _ = try await store.refreshModLibrary()
    let refreshed = try await mod(named: "Kafka Coat", in: store)
    #expect(refreshed.id == kafka.id)
    #expect(refreshed.group == "Kafka")
}

@Test func renamesAndINIEditsAreUndoneFromBackups() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Some Mod"))
    let original = try await mod(named: "Some Mod", in: store)
    let library = try await store.modsDirectoryURL()
    let iniURL = library.appendingPathComponent(original.folderPath + "/mod.ini")
    let before = try Data(contentsOf: iniURL)

    let result = try await store.applyLibraryEdits([
        .editINI(modID: original.id, file: "mod.ini", contents: "[TextureOverride]\nhash = fixed\n"),
        .rename(modID: original.id, name: "Acheron Coat"),
        .editINI(modID: original.id, file: "../escape.ini", contents: "x"),
        .editINI(modID: original.id, file: "textures/body.dds", contents: "x"),
    ], kind: .agent, strict: false)
    #expect(result.skipped.count == 2)
    let renamed = try await mod(named: "Acheron Coat", in: store)
    #expect(renamed.id == original.id)
    let editedURL = library.appendingPathComponent(renamed.folderPath + "/mod.ini")
    #expect(try String(contentsOf: editedURL, encoding: .utf8).contains("fixed"))

    let change = try #require(result.change)
    #expect(change.editedFiles == 1)
    let undo = try await store.undoLibraryChange(id: change.id)
    #expect(undo.keptSteps.isEmpty)
    let restored = try await mod(named: "Some Mod", in: store)
    #expect(restored.folderPath == original.folderPath)
    #expect(try Data(contentsOf: iniURL) == before)
}

@Test func undoKeepsAnINIEditedAgainSince() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Some Mod"))
    let original = try await mod(named: "Some Mod", in: store)
    let iniURL = try await store.modsDirectoryURL().appendingPathComponent(original.folderPath + "/mod.ini")
    let change = try #require(try await store.applyLibraryEdits(
        [.editINI(modID: original.id, file: "mod.ini", contents: "agent\n")], kind: .agent).change)
    try Data("user\n".utf8).write(to: iniURL)
    let undo = try await store.undoLibraryChange(id: change.id)
    #expect(undo.undoneSteps == 0)
    #expect(undo.keptSteps.count == 1)
    #expect(try String(contentsOf: iniURL, encoding: .utf8) == "user\n")
}

@Test func deletingAFolderUnsortsItsModsAndCanBeUndone() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Firefly Maid"))
    let firefly = try await mod(named: "Firefly Maid", in: store)
    try await store.applyLibraryEdits([.move(modID: firefly.id, toFolder: "Firefly")])
    try await store.deleteModFolder("firefly")
    var snapshot = try await store.snapshot()
    #expect(snapshot.folders.isEmpty)
    #expect(try await mod(named: "Firefly Maid", in: store).group == nil)
    let library = try await store.modsDirectoryURL()
    #expect(!FileManager.default.fileExists(atPath: library.appendingPathComponent("Firefly").path))

    let delete = try #require(try await store.libraryHistory().first)
    #expect(delete.kind == .deleteFolder)
    try await store.undoLibraryChange(id: delete.id)
    snapshot = try await store.snapshot()
    #expect(snapshot.folders == ["Firefly"])
    #expect(try await mod(named: "Firefly Maid", in: store).group == "Firefly")
}

@Test func renamingAFolderKeepsItsMods() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Firefly Maid"))
    let firefly = try await mod(named: "Firefly Maid", in: store)
    try await store.applyLibraryEdits([.move(modID: firefly.id, toFolder: "Firefly")])
    try await store.renameModFolder("Firefly", to: "SAM")
    #expect(try await store.snapshot().folders == ["SAM"])
    #expect(try await mod(named: "Firefly Maid", in: store).folderPath == "SAM/Firefly Maid")
    // A mod folder can't take a name a mod already uses at the top.
    try await store.importMod(from: makeModFolder(root: root, name: "Kafka Coat"))
    let kafka = try await mod(named: "Kafka Coat", in: store)
    await #expect(throws: (any Error).self) {
        try await store.renameModFolder("SAM", to: kafka.folderPath)
    }
}

@Test func characterMatchingReadsWordsAndNeedsClearEvidence() {
    #expect(ModCharacterCatalog.words("HuTaoBody_v2") == ["hu", "tao", "body", "v", "2"])
    #expect(ModCharacterCatalog.words("March7thSummer") == ["march", "7", "th", "summer"])
    let matcher = ModCharacterMatcher(characters: ModCharacterCatalog.characters(forCoreName: "GIMI"))
    let names = { (text: String) in matcher.mentions(in: text).map { matcher.characters[$0].name } }
    #expect(names("HuTaoBody") == ["Hu Tao"])
    #expect(names("hu_tao kimono") == ["Hu Tao"])
    #expect(names("Amberlight") == [])
    #expect(names("Raiden Shogun x Yae").contains("Raiden Shogun"))

    var evidence = ModCharacterMatcher.Evidence()
    evidence.names = ["Kimono Remix"]
    evidence.origin = "Raiden Kimono.zip / Raiden"
    let found = matcher.best(evidence)
    #expect(found.map { matcher.characters[$0.character].name } == "Raiden Shogun")
    #expect(found?.reason == .archive)

    // Two characters with similar evidence: no guess.
    evidence = ModCharacterMatcher.Evidence()
    evidence.names = ["Hu Tao and Xiao"]
    #expect(matcher.best(evidence) == nil)
    // A common word in INI sections alone doesn't count.
    evidence = ModCharacterMatcher.Evidence()
    evidence.sections = ["KeyTrigger", "TriggerSwap", "AmberGlow"]
    #expect(matcher.best(evidence) == nil)
}

@Test func sortingRulesAreReadFromTheUsersNotes() {
    let rules = ModSupportStore.userSortRules("""
        # Mine
        - Put mods named "Lady" in Skirk.
        * put anything containing 'swim' into "Beach"
        Put mods named "Keep" in Unsorted
        Some other line
        """)
    // A bare "Put mods named …" line counts, as it did before checkboxes.
    #expect(rules.map(\.match) == ["Lady", "swim", "Keep"])
    #expect(rules.map(\.folder) == ["Skirk", "Beach", "Unsorted"])
}

@Test func sorterSuggestsCharacterFoldersForUnsortedMods() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Firefly Maid"))
    try await store.importMod(from: makeModFolder(root: root, name: "Mystery Pack"))
    try await store.importMod(from: makeModFolder(root: root, name: "Kafka Coat"))
    try await store.applyLibraryEdits([.createFolder("Kafka")])

    let suggestions = try await store.suggestSorting().sorted { $0.modName < $1.modName }
    #expect(suggestions.map(\.modName) == ["Firefly Maid", "Kafka Coat"])
    #expect(suggestions.map(\.folder) == ["Firefly", "Kafka"])
    #expect(suggestions.map(\.createsFolder) == [true, false])
    #expect(suggestions.first?.reason == .name)

    // A mod already in its folder gets no suggestion.
    let kafka = try await mod(named: "Kafka Coat", in: store)
    try await store.applyLibraryEdits([.move(modID: kafka.id, toFolder: "Kafka")])
    #expect(try await store.suggestSorting(modIDs: [kafka.id]).isEmpty)
}

@Test func importsUnwrapNestedArchivesAndDropMacMetadata() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    // zip -> Firefly/ -> mod files, with Finder's metadata beside it.
    let source = root.appendingPathComponent("zip-source", isDirectory: true)
    try writeFile(Data("[TextureOverride]\nhash = 1\n".utf8), to: source.appendingPathComponent("Firefly/mod.ini"))
    try writeFile(Data("DDS".utf8), to: source.appendingPathComponent("Firefly/body.dds"))
    try writeFile(Data("junk".utf8), to: source.appendingPathComponent("Firefly/._mod.ini"))
    try writeFile(Data("junk".utf8), to: source.appendingPathComponent("__MACOSX/Firefly/._mod.ini"))
    try writeFile(Data("readme".utf8), to: source.appendingPathComponent("readme.txt"))
    let archive = root.appendingPathComponent("Firefly Maid Outfit.zip")
    try makeZip(source: source, archive: archive)
    try await store.importMod(from: archive)

    let imported = try await mod(named: "Firefly Maid Outfit", in: store)
    #expect(imported.fileCount == 2)
    #expect(imported.origin == "Firefly Maid Outfit.zip / Firefly")
    let folder = try await store.modsDirectoryURL().appendingPathComponent(imported.folderPath)
    let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    #expect(files == ["body.dds", "mod.ini"])

    // zip -> mod files directly, imported into a folder.
    let flat = root.appendingPathComponent("flat-source", isDirectory: true)
    try writeFile(Data("[TextureOverride]\nhash = 2\n".utf8), to: flat.appendingPathComponent("kafka.ini"))
    let flatArchive = root.appendingPathComponent("Kafka Coat.zip")
    try makeZip(source: flat, archive: flatArchive)
    try await store.applyLibraryEdits([.createFolder("Kafka")])
    try await store.importMod(from: flatArchive, into: "Kafka")
    let kafka = try await mod(named: "Kafka Coat", in: store)
    #expect(kafka.folderPath == "Kafka/Kafka Coat")
    #expect(kafka.origin == "Kafka Coat.zip")

    // Unknown archive types are refused before anything is read.
    let other = root.appendingPathComponent("mod.tar")
    try Data("x".utf8).write(to: other)
    await #expect(throws: (any Error).self) { try await store.importMod(from: other) }
}

@Test func archivesAreNamedByTheirWrapperUnlessItIsOnlyACharacter() {
    let name = { (wrappers: [String]) in
        ModSupportStore.importedModName(archiveName: "firefly_maid_v2", wrappers: wrappers, coreName: "SRMI")
    }
    #expect(name([]) == "firefly_maid_v2")
    #expect(name(["Firefly"]) == "firefly_maid_v2")
    #expect(name(["Pack", "firefly"]) == "firefly_maid_v2")
    #expect(name(["Firefly Maid"]) == "Firefly Maid")
    #expect(name(["Firefly", "Maid Dress"]) == "Maid Dress")
}

@Test func importOriginsKeepEveryValidPart() {
    #expect(ModSupportStore.importOrigin(["Pack.zip", "Firefly", "Maid"]) == "Pack.zip / Firefly / Maid")
    #expect(ModSupportStore.importOrigin(["Pack.zip", "  ", "Firefly"]) == "Pack.zip / Firefly")
    #expect(ModSupportStore.importOrigin(["", "a\u{0}b"]) == nil)
    let long = String(repeating: "x", count: 200)
    #expect(ModSupportStore.importOrigin([long, long, long, long]) == [long, long].joined(separator: " / "))
}

@Test func agentPlansKeepOnlyWellFormedEditsForTheAskedMods() throws {
    let answer = """
        Here is the plan:
        ```json
        {"summary": "Sorted two mods", "notes": ["One mod is a UI mod"],
         "edits": [
          {"op": "move", "mod": "a", "folder": "Firefly", "reason": "name"},
          {"op": "move", "mod": "b", "folder": "Unsorted", "reason": "unsure"},
          {"op": "rename", "mod": "a", "reason": "no name given"},
          {"op": "move", "mod": "z", "folder": "Kafka", "reason": "not asked"},
          {"op": "setEnabled", "mod": "b", "enabled": false, "reason": "duplicate"},
          {"op": "explode", "reason": "?"},
          "nonsense"
         ]}
        ```
        """
    let plan = try ModAgentPlan.parse(answer, allowedModIDs: ["a", "b"])
    #expect(plan.summary == "Sorted two mods")
    #expect(plan.notes == ["One mod is a UI mod"])
    #expect(plan.proposals.map(\.edit) == [.move(modID: "a", toFolder: "Firefly"), .move(modID: "b", toFolder: nil),
        .setEnabled(modID: "b", enabled: false)])
    #expect(plan.proposals.map(\.id) == [0, 1, 2])
    #expect(plan.rejected.count == 4)
    #expect(throws: (any Error).self) { try ModAgentPlan.parse("no plan here", allowedModIDs: []) }
    // The schema sent to the API is valid JSON.
    #expect(try JSONSerialization.jsonObject(with: Data(ModAgentPlan.schemaJSON.utf8)) is [String: Any])
}

@Test func agentBriefingDescribesTheModsAndBothArchiveLayouts() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    try await store.importMod(from: makeModFolder(root: root, name: "Firefly Maid",
        extra: ["mod.ini": Data("[TextureOverrideFireflyBody]\nhash = 1\n".utf8)]))
    try await store.importMod(from: makeModFolder(root: root, name: "Other"))
    let firefly = try await mod(named: "Firefly Maid", in: store)
    let briefing = try await store.agentBriefing(ModAgentRequest(modIDs: [firefly.id], sort: true, rename: true,
        fix: true, instructions: "Keep author names"))
    #expect(briefing.modCount == 1)
    #expect(briefing.library.contains(firefly.id))
    #expect(briefing.library.contains("TextureOverrideFireflyBody"))
    #expect(!briefing.library.contains("\"Other\""))
    #expect(briefing.instructions.contains("Keep author names"))
    #expect(briefing.instructions.contains("ZIP/RAR/7z"))
    #expect(briefing.combined.hasPrefix(briefing.instructions))
}

@Test func aFolderNamedLikeAModAtTheTopTakesThatModInside() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    let library = try await store.modsDirectoryURL()
    try writeFile(Data("[TextureOverrideXianglingBody]\nhash = 0123abcd\n".utf8),
        to: library.appendingPathComponent("Xiangling/mod.ini"))
    _ = try await store.refreshModLibrary()
    let xiangling = try await mod(named: "Xiangling", in: store)
    #expect(xiangling.folderPath == "Xiangling")

    // Moving "Xiangling" into a new "Xiangling" folder used to be refused
    // because the mod's own folder already had the name.
    let result = try await store.applyLibraryEdits([.move(modID: xiangling.id, toFolder: "Xiangling")], strict: false)
    #expect(result.skipped.isEmpty)
    let moved = try await mod(named: "Xiangling", in: store)
    #expect(moved.id == xiangling.id)
    #expect(moved.folderPath == "Xiangling/Xiangling")
    #expect(try await store.snapshot().folders == ["Xiangling"])
    #expect(FileManager.default.fileExists(atPath: library.appendingPathComponent("Xiangling/Xiangling/mod.ini").path))
    #expect(try await store.refreshModLibrary().changed == false)

    let change = try #require(result.change)
    let undo = try await store.undoLibraryChange(id: change.id)
    #expect(undo.keptSteps.isEmpty)
    #expect(try await mod(named: "Xiangling", in: store).folderPath == "Xiangling")
    #expect(try await store.snapshot().folders.isEmpty)
    #expect(FileManager.default.fileExists(atPath: library.appendingPathComponent("Xiangling/mod.ini").path))
}

@Test func fixScriptsTeachCharacterHashesAndUpdates() {
    let matcher = ModCharacterMatcher(characters: ModCharacterCatalog.characters(forCoreName: "GIMI"))
    let script = """
    old_vs_new_72 = {
        "Characters": {
            "Odette": {
                "1ef5195e": "6e92bf69",
            },
            "VesnaWings": {"0d7633ec": "079f8754"},
        }
    }
    alljson = [{"old_draw_vb": "16e5380a", "new_draw_vb": "01896bdc", "path": "./PlayerCharacterData/Bennett/hash.json", "position_vb": "385d2fad"}]
    old_vs_new = {
        # Fischl pos
        "9838aedf": "bf6aef4d",
    }
    remaps = {"caddc4c6": RemapData("Amber Global", [7, 6])}
    """
    var found = ModHashKnowledge()
    ModHashKnowledge.parse(script, fileName: "GIFix.py", folder: "Downloads", matcher: matcher, into: &found)
    #expect(found.characters["6e92bf69"] == "Odette")
    #expect(found.characters["1ef5195e"] == "Odette")
    #expect(found.characters["079f8754"] == "Vesna")
    #expect(found.characters["385d2fad"] == "Bennett")
    #expect(found.characters["bf6aef4d"] == "Fischl")
    #expect(found.characters["caddc4c6"] == "Amber")
    #expect(found.updates["1ef5195e"] == "6e92bf69")
    #expect(found.updates["16e5380a"] == "01896bdc")
    #expect(found.updates["9838aedf"] == "bf6aef4d")

    let ini = "[TextureOverrideOdetteBody]\r\nhash = 1EF5195E\r\nmatch_first_index = 0\r\n"
    #expect(found.updatingHashes(in: ini)
        == "[TextureOverrideOdetteBody]\r\nhash = 6e92bf69\r\nmatch_first_index = 0\r\n")
    // A mod made for both game versions keeps its old hash.
    #expect(found.updatingHashes(in: ini + "[TextureOverrideOdetteBodyNew]\nhash = 6e92bf69\n") == nil)
}

@Test func sortingUsesHashesLearnedFromSortedFolders() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    let hashes = "[TextureOverrideBody]\nhash = 9a8b7c6d\n[TextureOverrideHead]\nhash = 1a2b3c4d\n"
    try await store.importMod(from: makeModFolder(root: root, name: "Sandrone Maid",
        extra: ["mod.ini": Data(("; first\n" + hashes).utf8)]))
    try await store.importMod(from: makeModFolder(root: root, name: "Pretty Dress",
        extra: ["mod.ini": Data(("; second\n" + hashes).utf8)]))
    let known = try await mod(named: "Sandrone Maid", in: store)
    // A folder whose name isn't in the character list: only the hashes link them.
    try await store.applyLibraryEdits([.move(modID: known.id, toFolder: "Puppet")])

    let suggestions = try await store.suggestSorting()
    #expect(suggestions.map(\.modName) == ["Pretty Dress"])
    #expect(suggestions.first?.folder == "Puppet")
    #expect(suggestions.first?.reason == .hashes)
    // A mod's own hashes are no evidence for itself.
    #expect(try await store.suggestSorting(modIDs: [known.id]).isEmpty)
}

@Test func sortingRulesFilesKeepEverythingButTheRulesTheyChange() {
    let text = "# Mine\r\n\r\nIntro text\r\n- [x] Put mods named \"Lady\" in Skirk.\r\n"
        + "- [ ] put anything containing 'swim' into \"Beach\"\r\n* Keep author names out of mod names.\r\n"
        + "```\r\n- [x] An example in a fence\r\n```\r\n<!--\r\n- [x] A rule in a comment\r\n-->\r\n"
        + "- [x] Put Ability Timer mods in Shared. <!-- from agent, 2026-12-15 -->\r\nTrailing text\r\n"
    let document = ModSortingRules.parse(text)
    #expect(document.rules.map(\.text) == ["Put mods named \"Lady\" in Skirk.",
        "put anything containing 'swim' into \"Beach\"", "Keep author names out of mod names.",
        "Put Ability Timer mods in Shared."])
    #expect(document.rules.map(\.enabled) == [true, false, true, true])
    #expect(document.rules.map(\.agentDate) == [nil, nil, nil, "2026-12-15"])
    #expect(document.rules.map { $0.sorterForm?.folder } == ["Skirk", "Beach", nil, nil])
    // Unchanged rules give the file back byte for byte.
    #expect(document.rewritten(with: document.rules) == text)

    // Turning one off rewrites that line only; a new rule goes after the last one.
    var changed = document.rules
    changed[0].enabled = false
    changed.append(ModSortingRule(text: "Put mods named \"Beach\" in Shared."))
    #expect(document.rewritten(with: changed) == text
        .replacingOccurrences(of: "- [x] Put mods named \"Lady\"", with: "- [ ] Put mods named \"Lady\"")
        .replacingOccurrences(of: "2026-12-15 -->\r\n", with: "2026-12-15 -->\r\n- [x] Put mods named \"Beach\" in Shared.\r\n"))

    // Reordering and deleting keep the other text and the moved lines as written.
    let reordered = document.rewritten(with: [document.rules[2], document.rules[0]])
    #expect(ModSortingRules.parse(reordered).rules.map(\.text) == [document.rules[2].text, document.rules[0].text])
    #expect(reordered.contains("* Keep author names out of mod names.\r\n"))
    #expect(reordered.contains("Intro text\r\n") && reordered.contains("- [x] An example in a fence\r\n"))
    #expect(!reordered.contains("Ability Timer"))

    // The sorter reads only rules that are on.
    #expect(ModSupportStore.userSortRules(text).map(\.match) == ["Lady"])
    // Neither template has rules of its own.
    #expect(ModSortingRules.parse(ModLibraryNotes.rules).rules.isEmpty)
    #expect(ModSortingRules.parse("# Sorting rules\n\n" + ModLibraryNotes.legacyIntro
        + "\n\n- Put mods named \"Lady\" in Skirk.\n- Keep everything by MyFavouriteAuthor in Unsorted.\n").rules.isEmpty)
    // A file with no rules gets new ones at its end.
    #expect(ModSortingRules.parse("# Rules\n").rewritten(with: [ModSortingRule(text: "One")]) == "# Rules\n- [x] One\n")
}

@Test func agentPlansSuggestRulesAsSingleLines() throws {
    let answer = #"{"summary": "s", "edits": [], "notes": [], "rules": ["Put mods named \"Lady\" in Skirk.", "", 5, "two\nlines", "x <!-- y -->", "put mods named \"lady\" in skirk."]}"#
    let plan = try ModAgentPlan.parse(answer, allowedModIDs: [])
    #expect(plan.rules == ["Put mods named \"Lady\" in Skirk."])
    #expect(plan.rejected.count == 5)
}

@Test func savedRulesAreUndoableAndNeverOverwriteOutsideChanges() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = try await installedStore(root)
    let url = try await store.sortingRulesURL()
    let template = try String(contentsOf: url, encoding: .utf8)
    let base = try await store.sortingRules()
    #expect(base.rules.isEmpty)

    let saved = try await store.saveSortingRules([ModSortingRule(text: "Put mods named \"Lady\" in Skirk."),
        ModSortingRule(text: "Keep author names", enabled: false), ModSortingRule(text: "  ")], over: base)
    #expect(saved.rules.map(\.text) == ["Put mods named \"Lady\" in Skirk.", "Keep author names"])
    #expect(try String(contentsOf: url, encoding: .utf8) == template
        + "- [x] Put mods named \"Lady\" in Skirk.\n- [ ] Keep author names\n")
    let history = try await store.libraryHistory()
    #expect(history.first?.kind == .rules)

    // The agent's briefing has the rules that are on, and nothing else.
    try await store.importMod(from: makeModFolder(root: root, name: "Some Mod"))
    let some = try await mod(named: "Some Mod", in: store)
    let briefing = try await store.agentBriefing(ModAgentRequest(modIDs: [some.id]))
    #expect(briefing.instructions.contains("- Put mods named \"Lady\" in Skirk."))
    #expect(!briefing.instructions.contains("Keep author names"))

    // A change made in a text editor since wins: the save is refused.
    try (template + "- [x] Mine\n").write(to: url, atomically: true, encoding: .utf8)
    await #expect(throws: ModSortingRulesChanged.self) {
        _ = try await store.saveSortingRules([], over: saved)
    }

    // Agent rules the user kept are added after theirs, tagged, and undone with the change.
    let result = try await store.applyLibraryEdits([.addSortingRules(["Put Ability Timer mods in Shared.", "Mine"])],
        kind: .agent)
    let after = try await store.sortingRules()
    #expect(after.rules.map(\.text) == ["Mine", "Put Ability Timer mods in Shared."])
    #expect(after.rules.last?.agentDate?.isEmpty == false)
    let change = try #require(result.change)
    #expect(change.editedFiles == 0)
    _ = try await store.undoLibraryChange(id: change.id)
    #expect(try String(contentsOf: url, encoding: .utf8) == template + "- [x] Mine\n")

    // Declined suggestions are logged and read back for the next run.
    let plan = try ModAgentPlan.parse(#"{"summary": "Done", "edits": [], "notes": ["A note"]}"#, allowedModIDs: [])
    try await store.recordAgentReview(plan, declined: [.move(modID: some.id, toFolder: "Kafka")])
    #expect(await store.agentNotes().contains("A note"))
    let next = try await store.agentBriefing(ModAgentRequest(modIDs: [some.id]))
    #expect(next.instructions.contains("move Some Mod to Kafka"))
}
