// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// The note files at the top of a sorted mod library: `_README.md`, which
/// MacGacha owns and keeps current, and `_Sorting Rules.md`, which belongs to
/// the user and is only created when missing. Both are plain files, so a
/// library refresh ignores them, and the game never sees them (only enabled
/// mod folders are copied into a launch).
enum ModLibraryNotes {
    static let readmeName = "_README.md"
    static let rulesName = "_Sorting Rules.md"
    /// The first line of MacGacha's README. A README without it is the
    /// user's own and is never replaced.
    static let readmeMarker = "<!-- MacGacha mod library notes, version 1. MacGacha rewrites this file; put your own notes in _Sorting Rules.md. -->"

    static let readme = """
    \(readmeMarker)
    # Mods library

    MacGacha manages this folder. You can browse it in Finder, but sort, rename and move mods in MacGacha's Mod Manager (or press Refresh there after changing things here), so it keeps each mod's on/off choice and saved settings.

    ## Layout

    ```
    Mods/
      _README.md            this file
      _Sorting Rules.md     your own sorting rules (MacGacha's sorter and agent follow them)
      Some Mod/             a mod that isn't sorted yet ("Unsorted")
      Raiden Shogun/        a mod folder, usually one per character
        .macgacha-folder    marks it as a mod folder (hidden; keep it)
        Raiden Kimono/      a mod
        Raiden Swimsuit/    another mod
      Shared/               a mod folder for mods that aren't one character's
    ```

    - A folder at the top is either **one mod**, or a **mod folder** that holds mods. The hidden `.macgacha-folder` file is the difference. Without it, MacGacha would treat the whole folder as a single mod.
    - Only two levels: `Mod folder/Mod`. A mod's own subfolders (variants, toggles, textures) belong to that mod.
    - The game never sees these names. Every enabled mod is copied into the game by its ID, so moving or renaming a mod changes nothing in game, and its saved toggles follow it.
    - Folder names starting with `DISABLED` are skipped by 3DMigoto, so MacGacha keeps such a mod off.

    ## Imports

    Mods come as folders or as ZIP, RAR or 7z archives, laid out in one of two ways:

    1. The archive holds the mod's files directly (`mod.ini`, textures, buffers).
    2. The archive holds one folder, sometimes several nested, often named after the character, with the mod's files inside.

    MacGacha finds the level with the mod's own INI file and imports from there; the folder names around it are kept as a hint for sorting. macOS's `__MACOSX` and `._` files are left out, because 3DMigoto would try to read them as INIs.

    ## Sorting

    - Mod folder names are character names as the game writes them in English ("Raiden Shogun", "Hu Tao", "March 7th").
    - Mods that aren't for one playable character (UI, effects, weapons, NPCs, shared libraries such as BufferValues) go in **Shared**.
    - Mod names: `<Character> <Outfit or change>`, keeping the author's name if the original had it, for example `Raiden Kimono (by Author)`.
    - When unsure, leave a mod unsorted. Your rules in `_Sorting Rules.md` come first.

    ## What may be changed

    - Moving and renaming mods and mod folders, in MacGacha.
    - A mod's INI files, to fix a file name it points to or to turn off a duplicate part. Every such change is backed up and can be undone in Mod Manager → History.
    - Never: textures, models and buffers (.dds, .buf, .ib), programs, anything outside this folder, and the XXMI package.
    """

    static let rules = """
    # Sorting rules

    Your own rules for this library. MacGacha's sorter and agent follow them before their own rules, first rule first. Edit them in Mod Manager > Sorting Rules, or here: one rule per line, starting with "- [x]" for a rule that is on or "- [ ]" for one that is off (kept, but ignored). The Sort button understands rules like the first example below; the agent reads every rule that is on. Rules the agent suggested and you kept end with "<!-- from agent, date -->".

    ```
    - [x] Put mods named "Lady" in Skirk.
    - [x] Keep author names out of mod names.
    ```

    ## Rules

    """

    /// The first template's introduction and examples. Under it, the
    /// examples are text, not rules.
    static let legacyIntro = "Your own rules for this library. MacGacha's sorter and agent read this file and follow it before their own rules. Write one rule per line, for example:"
    static let legacyExamples: Set<String> = ["- Put mods named \"Lady\" in Skirk.",
        "- Keep everything by MyFavouriteAuthor in Unsorted."]

    /// Writes MacGacha's README when missing or older, and the rules file
    /// when missing. Best effort; never replaces a file the user wrote.
    static func write(_ library: ContainedFileSystem) throws {
        let readmePath = try SafeRelativePath(readmeName)
        let wanted = Data(readme.utf8)
        switch try library.itemType(at: readmePath) {
        case nil:
            try library.writeAtomically(wanted, to: readmePath)
        case .regularFile:
            let current = try library.readFile(at: readmePath, maxBytes: 256 << 10)
            let firstLine = String(decoding: current.prefix(400), as: UTF8.self)
                .split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            if firstLine.hasPrefix("<!-- MacGacha mod library notes"), current != wanted {
                try library.writeAtomically(wanted, to: readmePath)
            }
        default:
            break
        }
        let rulesPath = try SafeRelativePath(rulesName)
        if try library.itemType(at: rulesPath) == nil {
            try library.writeAtomically(Data(rules.utf8), to: rulesPath)
        }
    }

    /// The rules that are on, one "- rule" line each, or "".
    static func userRules(_ library: ContainedFileSystem) -> String {
        enabledRules(library).map { "- " + $0.text }.joined(separator: "\n")
    }

    static func enabledRules(_ library: ContainedFileSystem) -> [ModSortingRule] {
        guard let path = try? SafeRelativePath(rulesName),
            (try? library.itemType(at: path)) == .regularFile,
            let data = try? library.readFile(at: path, maxBytes: ModSupportStore.maximumRulesBytes) else { return [] }
        return ModSortingRules.parse(String(decoding: data, as: UTF8.self)).rules.filter(\.enabled)
    }
}

extension ModSupportStore {
    static func writeLibraryNotes(_ library: ContainedFileSystem) throws {
        try ModLibraryNotes.write(library)
    }
}
