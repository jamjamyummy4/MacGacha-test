// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// A key a mod listens for: one `[Key…]` section of one of its INI files.
public struct ModKeyBinding: Sendable, Equatable, Identifiable {
    public struct Variable: Sendable, Equatable {
        /// As written, with its "$".
        public let name: String
        /// The values the key sets, in order (a cycle steps through them).
        public let values: [String]
    }

    /// "file|section", lowercased: stable while the mod keeps its files.
    public var id: String { "\(file)|\(section)".lowercased() }
    /// The INI file, relative to the mod's folder.
    public let file: String
    /// The section's name without brackets, such as "KeySwap".
    public let section: String
    /// The `key =` value, such as "VK_DOWN" or "ctrl alt 1"; "" without one.
    public let key: String
    /// The `back =` value, which steps the other way through a cycle.
    public let back: String?
    /// "cycle", "toggle", "hold" or "activate" (3DMigoto's default).
    public let type: String
    /// The `condition =` expression: the key works only while it holds.
    public let condition: String?
    public let variables: [Variable]
    /// Comment lines right above the section, which often say what it does.
    public let comment: String?
    /// Further `key =` lines (often a controller button) after the one in `key`.
    public var otherKeys: [String] = []

    /// How many states the key switches between.
    public var states: Int {
        switch type {
        case "toggle", "hold": 2
        default: max(variables.map(\.values.count).max() ?? 1, 1)
        }
    }
}

/// A variable a mod keeps between launches: `global persist $x = 0` in its
/// `[Constants]`. The game saves its current value in d3dx_user.ini.
public struct ModPersistentVariable: Sendable, Equatable {
    public let file: String
    /// As written, with its "$".
    public let name: String
    /// The value the INI starts it at.
    public let value: String
}

/// What a mod's INI files let the player switch, read from the files.
public struct ModControls: Sendable, Equatable {
    public internal(set) var keys: [ModKeyBinding] = []
    public internal(set) var persistent: [ModPersistentVariable] = []
    /// The `namespace =` each INI file declares, by file.
    public internal(set) var namespaces: [String: String] = [:]
    /// INI files that are not UTF-8 text; their keys can be read but not changed.
    public internal(set) var unreadableFiles: [String] = []
    /// Number literals each variable is set to or compared with anywhere in
    /// its file (menus drawn by the mod included), by "file|$var" lowercased.
    var literals: [String: Set<String>] = [:]

    public init() {}

    /// "file|$var", lowercased: how info, settings and the inspector name a variable.
    public static func id(file: String, variable: String) -> String {
        "\(file)|\(variable)".lowercased()
    }

    /// The values a persistent variable can usefully take: its starting
    /// value, the values keys cycle it through and every number the file
    /// sets it to or compares it with, in numeric order.
    public func options(for variable: ModPersistentVariable) -> [String] {
        let id = Self.id(file: variable.file, variable: variable.name)
        var values = literals[id] ?? []
        if Double(variable.value) != nil { values.insert(variable.value) }
        for key in keys where key.file == variable.file {
            for keyed in key.variables where keyed.name.lowercased() == variable.name.lowercased() {
                values.formUnion(keyed.values.filter { Double($0) != nil })
            }
        }
        // "1" and "1.0" are one value; keep the shorter spelling.
        var unique: [Double: String] = [:]
        for value in values {
            guard let number = Double(value) else { continue }
            if let kept = unique[number], kept.count <= value.count { continue }
            unique[number] = value
        }
        return unique.keys.sorted().compactMap { unique[$0] }
    }

    /// The keys in the variable's file that change it.
    public func keys(changing variable: ModPersistentVariable) -> [ModKeyBinding] {
        keys.filter { key in
            key.file == variable.file && key.variables.contains { $0.name.lowercased() == variable.name.lowercased() }
        }
    }

    /// `$name = 1`, `$name == 2`, `$name != 3`… → the numbers, by variable.
    static func numberLiterals(in line: Substring) -> [(variable: String, value: String)] {
        var found: [(String, String)] = []
        var index = line.startIndex
        while let dollar = line[index...].firstIndex(of: "$") {
            var end = line.index(after: dollar)
            while end < line.endIndex, line[end].isLetter || line[end].isNumber || line[end] == "_" {
                end = line.index(after: end)
            }
            let name = line[dollar..<end]
            index = end
            // Variables of other namespaces ($\other\var) belong elsewhere.
            guard name.count > 1, end == line.endIndex || line[end] != "\\" else { continue }
            var cursor = end
            while cursor < line.endIndex, line[cursor] == " " || line[cursor] == "\t" { cursor = line.index(after: cursor) }
            var operatorEnd = cursor
            while operatorEnd < line.endIndex, "=!<>".contains(line[operatorEnd]) {
                operatorEnd = line.index(after: operatorEnd)
            }
            let op = line[cursor..<operatorEnd]
            guard ["=", "==", "!=", "<", ">", "<=", ">="].contains(String(op)) else { continue }
            cursor = operatorEnd
            while cursor < line.endIndex, line[cursor] == " " || line[cursor] == "\t" { cursor = line.index(after: cursor) }
            var numberEnd = cursor
            if numberEnd < line.endIndex, line[numberEnd] == "-" { numberEnd = line.index(after: numberEnd) }
            while numberEnd < line.endIndex, line[numberEnd].isNumber || line[numberEnd] == "." {
                numberEnd = line.index(after: numberEnd)
            }
            let number = String(line[cursor..<numberEnd])
            // A number followed by more of an expression ("$a = 1 + $b") is not a value.
            var after = numberEnd
            while after < line.endIndex, line[after] == " " || line[after] == "\t" { after = line.index(after: after) }
            let ends = after == line.endIndex || line[after] == ";" || line[after] == ")" || line[after] == "&"
                || line[after] == "|" || line[after] == ","
            if Double(number) != nil, ends { found.append((String(name), number)) }
        }
        return found
    }

    /// Keys that only work while another setting holds (`condition =`).
    public var conditionalKeys: Int { keys.filter { $0.condition != nil }.count }

    /// Reads one INI file's keys, persistent variables and namespace.
    static func parse(_ text: String, file: String) -> ModControls {
        var controls = ModControls()
        var section: String?
        var comments: [String] = []
        var sectionComment: String?
        var keyLines: [String] = [], backLines: [String] = [], type = "activate", condition: String?
        var variables: [ModKeyBinding.Variable] = []

        func finishSection() {
            guard let section, section.lowercased().hasPrefix("key") else { return }
            // The keyboard line is the one shown and rebound; controller lines stay as they are.
            let key = keyLines.first { !ModKeyNames.isController($0) } ?? keyLines.first ?? ""
            let back = backLines.first { !ModKeyNames.isController($0) } ?? backLines.first
            var others = keyLines
            if let index = others.firstIndex(of: key) { others.remove(at: index) }
            controls.keys.append(ModKeyBinding(file: file, section: section, key: key, back: back, type: type,
                condition: condition, variables: variables, comment: sectionComment, otherKeys: others))
        }

        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(";") || line.hasPrefix("#") {
                let comment = line.drop { $0 == ";" || $0 == "#" }.trimmingCharacters(in: .whitespaces)
                // Rulers such as ";-----" say nothing.
                if comment.contains(where: { $0.isLetter || $0.isNumber }) { comments.append(comment) }
                continue
            }
            if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
                finishSection()
                section = line[line.index(after: line.startIndex)..<end].trimmingCharacters(in: .whitespaces)
                sectionComment = comments.isEmpty ? nil : comments.suffix(3).joined(separator: " ")
                comments = []
                keyLines = []; backLines = []; type = "activate"; condition = nil; variables = []
                continue
            }
            guard !line.isEmpty else { continue }
            comments = []
            for (variable, number) in numberLiterals(in: Substring(line)) {
                controls.literals[id(file: file, variable: variable), default: []].insert(number)
            }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            let lowered = name.lowercased()
            guard let current = section?.lowercased() else {
                if lowered == "namespace", !value.isEmpty { controls.namespaces[file] = value }
                continue
            }
            if current == "constants" {
                let words = name.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
                if let variable = name.split(whereSeparator: \.isWhitespace).last, variable.hasPrefix("$"),
                    words.contains("global"), words.contains("persist") {
                    controls.persistent.append(ModPersistentVariable(file: file, name: String(variable), value: value))
                }
            } else if current.hasPrefix("key") {
                switch lowered {
                case "key": if !value.isEmpty { keyLines.append(value) }
                case "back": if !value.isEmpty { backLines.append(value) }
                case "type": type = value.lowercased()
                case "condition": condition = value
                default:
                    if lowered.hasPrefix("$"), !lowered.contains(where: \.isWhitespace) {
                        let values = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                        variables.append(ModKeyBinding.Variable(name: name, values: values.filter { !$0.isEmpty }))
                    }
                }
            }
        }
        finishSection()
        return controls
    }

    mutating func append(_ other: ModControls) {
        keys += other.keys
        persistent += other.persistent
        namespaces.merge(other.namespaces) { first, _ in first }
        unreadableFiles += other.unreadableFiles
        literals.merge(other.literals) { $0.union($1) }
    }

    /// `text` with the keyboard `key =` (or `back =`) line of `section` set
    /// to `value`, keeping the old line's `no_…` guards that still fit;
    /// nil when the section has no such line. Controller lines are left
    /// alone: a section with only those gets a keyboard line after them.
    /// Line endings, spacing before the "=" and every other line stay as they are.
    static func rebinding(_ text: String, section: String, back: Bool, to value: String) -> String? {
        let field = back ? "back" : "key"
        var lines = text.components(separatedBy: "\n")
        var inSection = false
        var lastField: Int?
        func insertAfterController() -> String? {
            guard let lastField else { return nil }
            let raw = lines[lastField]
            let ending = raw.hasSuffix("\r") ? "\r" : ""
            let indent = String(raw.prefix { $0 == " " || $0 == "\t" })
            lines.insert(indent + field + " = " + value + ending, at: lastField + 1)
            return lines.joined(separator: "\n")
        }
        for index in lines.indices {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
                if inSection { return insertAfterController() }
                let name = line[line.index(after: line.startIndex)..<end].trimmingCharacters(in: .whitespaces)
                inSection = name.lowercased() == section.lowercased()
                continue
            }
            guard inSection, !line.hasPrefix(";"), let equals = lines[index].firstIndex(of: "=") else { continue }
            let raw = lines[index]
            guard raw[..<equals].trimmingCharacters(in: .whitespaces).lowercased() == field else { continue }
            let ending = raw.hasSuffix("\r") ? "\r" : ""
            let old = raw[raw.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if ModKeyNames.isController(old) {
                lastField = index
                continue
            }
            lines[index] = String(raw[...equals]) + " " + ModKeyNames.keepingGuards(of: old, in: value) + ending
            return lines.joined(separator: "\n")
        }
        return inSection ? insertAfterController() : nil
    }

    /// `text` with the `global persist` value of `variable` in `[Constants]`
    /// set to `value`; nil when there is no such line.
    static func settingDefault(_ text: String, variable: String, to value: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        var inConstants = false
        for index in lines.indices {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
                inConstants = line[line.index(after: line.startIndex)..<end]
                    .trimmingCharacters(in: .whitespaces).lowercased() == "constants"
                continue
            }
            guard inConstants, !line.hasPrefix(";"), let equals = lines[index].firstIndex(of: "=") else { continue }
            let raw = lines[index]
            let words = raw[..<equals].split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
            guard words.last == variable.lowercased(), words.contains("global"), words.contains("persist") else {
                continue
            }
            let ending = raw.hasSuffix("\r") ? "\r" : ""
            lines[index] = String(raw[...equals]) + " " + value + ending
            return lines.joined(separator: "\n")
        }
        return nil
    }
}

/// 3DMigoto key names for Mac keys, and readable forms of them.
public enum ModKeyNames {
    /// The 3DMigoto name of a Mac key code, or nil for keys it can't use.
    public static func name(forKeyCode code: UInt16) -> String? {
        if let letter = letters[code] { return String(letter) }
        return special[code]
    }

    /// A `key =` value such as "ctrl alt VK_F1", or nil for keys that can't
    /// be used. Command has no Windows counterpart, so it is never part of one.
    public static func combination(keyCode: UInt16, control: Bool, option: Bool, shift: Bool) -> String? {
        guard let name = name(forKeyCode: keyCode) else { return nil }
        var words: [String] = []
        if control { words.append("ctrl") }
        if option { words.append("alt") }
        if shift { words.append("shift") }
        return (words + [name]).joined(separator: " ")
    }

    /// Whether a `key =` value is a controller button (XInput names start with XB_).
    public static func isController(_ value: String) -> Bool {
        value.split(whereSeparator: \.isWhitespace).contains { $0.uppercased().hasPrefix("XB_") }
    }

    /// `new` with the `no_…` guards of `old` that don't contradict it, so a
    /// key that must be pressed alone ("no_modifiers 5") stays that way.
    public static func keepingGuards(of old: String, in new: String) -> String {
        let newWords = Set(new.split(whereSeparator: \.isWhitespace).map { $0.lowercased() })
        let modifierNames = ["ctrl", "alt", "shift", "windows"]
        let modifiers = newWords.filter { word in modifierNames.contains { word == $0 || word == "l" + $0 || word == "r" + $0 } }
        let guards = old.split(whereSeparator: \.isWhitespace).map(String.init).filter { word in
            let lowered = word.lowercased()
            guard lowered.hasPrefix("no_"), !newWords.contains(lowered) else { return false }
            let target = String(lowered.dropFirst(3))
            if target == "modifiers" { return modifiers.isEmpty }
            return !modifiers.contains { $0 == target || $0.hasSuffix(target) || target.hasSuffix($0) }
        }
        return (guards + [new]).joined(separator: " ")
    }

    /// Whether `value` is safe to write as a `key =` value.
    public static func isValid(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 80
            && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == " ") }
    }

    /// "ctrl VK_UP" → "Ctrl + ↑". Modifiers that must be up ("no_ctrl") are left out.
    public static func display(_ value: String) -> String {
        let words = value.split(whereSeparator: \.isWhitespace).map(String.init)
        let shown = words.compactMap { word -> String? in
            let lowered = word.lowercased()
            if lowered.hasPrefix("no_") { return nil }
            if let modifier = ["ctrl": "Ctrl", "alt": "Alt", "shift": "Shift", "windows": "Win"][lowered] {
                return modifier
            }
            let upper = word.uppercased()
            if let symbol = symbols[upper] { return symbol }
            if upper.hasPrefix("XB_") {
                return "Pad " + upper.dropFirst(3).split(separator: "_").map { $0.capitalized }.joined(separator: " ")
            }
            if upper.hasPrefix("VK_NUMPAD") { return "Num " + upper.dropFirst(9) }
            if upper.hasPrefix("VK_") { return upper.dropFirst(3).capitalized }
            return word.count == 1 ? word.uppercased() : word
        }
        return shown.isEmpty ? value : shown.joined(separator: " + ")
    }

    private static let letters: [UInt16: Character] = [
        0x00: "A", 0x0B: "B", 0x08: "C", 0x02: "D", 0x0E: "E", 0x03: "F", 0x05: "G", 0x04: "H", 0x22: "I",
        0x26: "J", 0x28: "K", 0x25: "L", 0x2E: "M", 0x2D: "N", 0x1F: "O", 0x23: "P", 0x0C: "Q", 0x0F: "R",
        0x01: "S", 0x11: "T", 0x20: "U", 0x09: "V", 0x0D: "W", 0x07: "X", 0x10: "Y", 0x06: "Z",
        0x1D: "0", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7", 0x1C: "8",
        0x19: "9",
    ]

    private static let special: [UInt16: String] = [
        0x7E: "VK_UP", 0x7D: "VK_DOWN", 0x7B: "VK_LEFT", 0x7C: "VK_RIGHT",
        0x7A: "VK_F1", 0x78: "VK_F2", 0x63: "VK_F3", 0x76: "VK_F4", 0x60: "VK_F5", 0x61: "VK_F6",
        0x62: "VK_F7", 0x64: "VK_F8", 0x65: "VK_F9", 0x6D: "VK_F10", 0x67: "VK_F11", 0x6F: "VK_F12",
        0x52: "VK_NUMPAD0", 0x53: "VK_NUMPAD1", 0x54: "VK_NUMPAD2", 0x55: "VK_NUMPAD3", 0x56: "VK_NUMPAD4",
        0x57: "VK_NUMPAD5", 0x58: "VK_NUMPAD6", 0x59: "VK_NUMPAD7", 0x5B: "VK_NUMPAD8", 0x5C: "VK_NUMPAD9",
        0x41: "VK_DECIMAL", 0x43: "VK_MULTIPLY", 0x45: "VK_ADD", 0x4B: "VK_DIVIDE", 0x4E: "VK_SUBTRACT",
        0x31: "VK_SPACE", 0x24: "VK_RETURN", 0x4C: "VK_RETURN", 0x30: "VK_TAB", 0x33: "VK_BACK",
        0x75: "VK_DELETE", 0x73: "VK_HOME", 0x77: "VK_END", 0x74: "VK_PRIOR", 0x79: "VK_NEXT",
        0x29: "VK_OEM_1", 0x18: "VK_OEM_PLUS", 0x2B: "VK_OEM_COMMA", 0x1B: "VK_OEM_MINUS", 0x2F: "VK_OEM_PERIOD",
        0x2C: "VK_OEM_2", 0x32: "VK_OEM_3", 0x21: "VK_OEM_4", 0x2A: "VK_OEM_5", 0x1E: "VK_OEM_6", 0x27: "VK_OEM_7",
    ]

    private static let symbols: [String: String] = [
        "VK_UP": "↑", "VK_DOWN": "↓", "VK_LEFT": "←", "VK_RIGHT": "→", "VK_PRIOR": "Page Up",
        "VK_NEXT": "Page Down", "VK_BACK": "⌫", "VK_RETURN": "↩", "VK_OEM_1": ";", "VK_OEM_PLUS": "=",
        "VK_OEM_COMMA": ",", "VK_OEM_MINUS": "-", "VK_OEM_PERIOD": ".", "VK_OEM_2": "/", "VK_OEM_3": "`",
        "VK_OEM_4": "[", "VK_OEM_5": "\\", "VK_OEM_6": "]", "VK_OEM_7": "'", "VK_ADD": "Num +",
        "VK_SUBTRACT": "Num -", "VK_MULTIPLY": "Num *", "VK_DIVIDE": "Num /", "VK_DECIMAL": "Num .",
        "VK_LBUTTON": "Left Click", "VK_RBUTTON": "Right Click", "VK_MBUTTON": "Middle Click",
    ]
}

/// A mod INI file is not UTF-8 text, so MacGacha won't rewrite it.
public struct ModININotText: Error, Sendable {
    public let file: String
}

extension ModSupportStore {
    static let maximumControlsINIs = 40

    /// The keys and persistent variables in a mod's INI files. Files whose
    /// names start with DISABLED are skipped, as 3DMigoto skips them.
    static func controls(for mod: ModSupportState.Mod, library: ContainedFileSystem) -> ModControls {
        var controls = ModControls()
        guard let root = try? SafeRelativePath(mod.folderPath),
            let scan = try? ModSupportFileSystem.scanTree(library, root: root, validateModContent: false, limit: .mod)
        else { return controls }
        let inis = scan.files.keys.filter {
            $0.lowercased().hasSuffix(".ini") && !isDisabledByName(modFolderName($0))
        }.sorted().prefix(maximumControlsINIs)
        for relative in inis {
            guard let path = try? SafeRelativePath(mod.folderPath + "/" + relative),
                let data = try? library.readFile(at: path, maxBytes: maximumEditedINIBytes) else { continue }
            if let text = String(data: data, encoding: .utf8) {
                controls.append(ModControls.parse(text, file: relative))
            } else {
                var parsed = ModControls.parse(String(decoding: data, as: UTF8.self), file: relative)
                parsed.unreadableFiles = [relative]
                controls.append(parsed)
            }
        }
        return controls
    }

    /// What a mod's INI files let the player switch.
    public func modControls(modID: String) async throws -> ModControls {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                return Self.controls(for: state.mods[try Self.modIndex(modID, in: state)], library: library)
            }
        }
    }

    /// How many keys and settings each mod has, by mod ID (mods with
    /// neither are left out). Mods with an in-game menu have only settings.
    public func modKeyCounts() async throws -> [String: Int] {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                var counts: [String: Int] = [:]
                for mod in state.mods {
                    guard !Task.isCancelled else { throw LauncherError.cancelled }
                    let controls = Self.controls(for: mod, library: library)
                    let count = controls.keys.count
                        + Set(controls.persistent.map { ModControls.id(file: $0.file, variable: $0.name) }).count
                    if count > 0 { counts[mod.id] = count }
                }
                return counts
            }
        }
    }

    /// The edit that binds `section`'s key (or its `back` key, which steps a
    /// cycle the other way) in a mod's INI to `value`.
    public func keyRebindEdit(modID: String, file: String, section: String, back: Bool = false,
        to value: String) async throws -> ModLibraryEdit {
        guard ModKeyNames.isValid(value) else { throw LauncherError.io("That key can't be used") }
        let text = try await modINIText(modID: modID, file: file)
        guard let changed = ModControls.rebinding(text, section: section, back: back, to: value) else {
            throw LauncherError.io("The key is no longer in the mod's INI")
        }
        return .editINI(modID: modID, file: file, contents: changed)
    }

    /// One of a mod's INI files as text. Throws `ModININotText` when it
    /// isn't UTF-8, so a rewrite never damages it.
    public func modINIText(modID: String, file: String) async throws -> String {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                let mod = state.mods[try Self.modIndex(modID, in: state)]
                let path = try SafeRelativePath(mod.folderPath + "/" + SafeRelativePath(file).description)
                let data = try library.readFile(at: path, maxBytes: Self.maximumEditedINIBytes)
                guard let text = String(data: data, encoding: .utf8) else { throw ModININotText(file: file) }
                return text
            }
        }
    }
}
