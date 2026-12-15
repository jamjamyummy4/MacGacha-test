// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// INI edits that change mods' `global persist` starting values, and how
/// many values they change.
public struct ModDefaultsChange: Sendable, Equatable {
    public let edits: [ModLibraryEdit]
    public let values: Int
}

/// A saved setup: which mods are on, and the saved mod settings
/// (d3dx_user.ini: outfits, toggles) at the time.
public struct ModPreset: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let date: Date
    public let enabledMods: [String]
    /// Whether the preset kept the saved mod settings too.
    public let hasSettings: Bool
}

/// What applying a preset did.
public struct ModPresetApplyResult: Sendable, Equatable {
    public let result: ModLibraryEditResult
    /// The preset's mods that are no longer in the library.
    public let missing: Int
}

private struct StoredPresets: Codable {
    var schemaVersion = 1
    var presets: [ModPreset] = []
}

extension ModSupportLayout {
    var presetsPath: SafeRelativePath { try! SafeRelativePath("\(managerPath)/presets.json") }
    func presetSettingsPath(_ id: String) -> SafeRelativePath {
        try! SafeRelativePath("\(managerPath)/Presets/\(id).ini")
    }
}

extension ModSupportStore {
    static let maximumPresets = 30
    static let maximumSettingValueLength = 64

    // MARK: - Saved settings and INI defaults

    /// Saved values by key (`$\mods\<id>\file.ini\var`, lowercased).
    static func savedValues(_ data: Data?) -> [String: String] {
        guard let data else { return [:] }
        let parsed = ModUserConfigMerge.parse(data)
        var values: [String: String] = [:]
        for (line, key) in zip(parsed.lines, parsed.keys) {
            guard let key else { continue }
            let text = String(decoding: line, as: UTF8.self)
            guard let equals = text.firstIndex(of: "=") else { continue }
            values[key] = text[text.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        }
        return values
    }

    /// Where the game saves a mod variable: under the file's `namespace`
    /// when it declares one, else under the mod's session folder and file.
    static func savedValueKey(of variable: ModPersistentVariable, mod id: String, namespace: String?) -> String {
        let name = variable.name.dropFirst().lowercased()
        if let namespace {
            let path = namespace.replacingOccurrences(of: "/", with: "\\")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\\ ")).lowercased()
            if !path.isEmpty { return "$\\\(path)\\\(name)" }
        }
        let file = variable.file.replacingOccurrences(of: "/", with: "\\").lowercased()
        return "$\\mods\\\(id.lowercased())\\\(file)\\\(name)"
    }

    /// "file|$var", lowercased: how info and the inspector name a variable.
    static func variableID(_ variable: ModPersistentVariable) -> String {
        "\(variable.file)|\(variable.name)".lowercased()
    }

    /// A mod's saved settings by variable ("file|$var", lowercased).
    public func modSavedSettings(modID: String) async -> [String: String] {
        let layout = layout, fileOps = fileOps
        return (try? await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                let mod = state.mods[try Self.modIndex(modID, in: state)]
                let controls = Self.controls(for: mod, library: library)
                let saved = Self.savedValues(try Self.savedUserConfig(layout: layout, fs: fs))
                var values: [String: String] = [:]
                for variable in controls.persistent {
                    let key = Self.savedValueKey(of: variable, mod: mod.id, namespace: controls.namespaces[variable.file])
                    if let value = saved[key] { values[Self.variableID(variable)] = value }
                }
                return values
            }
        }) ?? [:]
    }

    /// Edits that make each mod's `global persist` starting values match the
    /// saved settings, so a mod starts the way the player left it even when
    /// the saved settings are lost. The values the mods came with are kept
    /// in their info, for `originalDefaultsChange`. Mods: the given ones, or
    /// every mod that is on.
    public func savedSettingsDefaultsChange(modIDs: [String]?) async throws -> ModDefaultsChange {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                let saved = Self.savedValues(try Self.savedUserConfig(layout: layout, fs: fs))
                var info = Self.loadModInfo(layout: layout, fs: fs)
                let before = info
                let change = Self.defaultsChange(modIDs: modIDs, state: state, library: library) { mod, variable, namespace in
                    let key = Self.savedValueKey(of: variable, mod: mod.id, namespace: namespace)
                    guard let value = saved[key], Self.isSimpleValue(value) else { return nil }
                    let id = Self.variableID(variable)
                    if info[mod.id]?.originalDefaults[id] == nil, value != variable.value {
                        info[mod.id, default: ModInfo()].originalDefaults[id] = variable.value
                    }
                    return value
                }
                if info != before { try Self.saveModInfo(info, layout: layout, fs: fs) }
                return change
            }
        }
    }

    /// Edits that put back the `global persist` starting values the mods
    /// came with, where MacGacha changed them.
    public func originalDefaultsChange(modIDs: [String]?) async throws -> ModDefaultsChange {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                let info = Self.loadModInfo(layout: layout, fs: fs)
                return Self.defaultsChange(modIDs: modIDs, state: state, library: library) { mod, variable, _ in
                    info[mod.id]?.originalDefaults[Self.variableID(variable)]
                }
            }
        }
    }

    private static func isSimpleValue(_ value: String) -> Bool {
        !value.isEmpty && value.count <= maximumSettingValueLength
            && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-$".contains($0)) }
    }

    /// One INI edit per file whose persistent values `value(for:)` changes.
    private static func defaultsChange(modIDs: [String]?, state: ModSupportState, library: ContainedFileSystem,
        value: (ModSupportState.Mod, ModPersistentVariable, String?) -> String?) -> ModDefaultsChange {
        let wanted = modIDs.map { Set($0) }
        var edits: [ModLibraryEdit] = []
        var count = 0
        for mod in state.mods where wanted?.contains(mod.id) ?? mod.enabled {
            let controls = controls(for: mod, library: library)
            var texts: [String: String] = [:]
            for variable in controls.persistent where !controls.unreadableFiles.contains(variable.file) {
                guard let new = value(mod, variable, controls.namespaces[variable.file]), new != variable.value
                else { continue }
                guard let text = texts[variable.file] ?? iniText(mod, file: variable.file, library: library),
                    let changed = ModControls.settingDefault(text, variable: variable.name, to: new) else { continue }
                texts[variable.file] = changed
                count += 1
            }
            edits += texts.keys.sorted().map { .editINI(modID: mod.id, file: $0, contents: texts[$0]!) }
        }
        return ModDefaultsChange(edits: edits, values: count)
    }

    private static func iniText(_ mod: ModSupportState.Mod, file: String, library: ContainedFileSystem) -> String? {
        guard let path = try? SafeRelativePath(mod.folderPath + "/" + file),
            let data = try? library.readFile(at: path, maxBytes: maximumEditedINIBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Presets

    static func loadPresets(layout: ModSupportLayout, fs: ContainedFileSystem) -> [ModPreset] {
        guard (try? fs.itemType(at: layout.presetsPath)) == .regularFile,
            let data = try? fs.readFile(at: layout.presetsPath, maxBytes: 1 << 20) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(StoredPresets.self, from: data))?.presets ?? []
    }

    static func savePresets(_ presets: [ModPreset], layout: ModSupportLayout, fs: ContainedFileSystem) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try fs.createDirectory(at: SafeRelativePath(layout.managerPath))
        try fs.writeAtomically(try encoder.encode(StoredPresets(presets: presets)), to: layout.presetsPath)
    }

    /// The saved presets, oldest first.
    public func modPresets() async -> [ModPreset] {
        let layout = layout, fileOps = fileOps
        return (try? await gate.run {
            try await BlockingIO.run {
                Self.loadPresets(layout: layout, fs: try ContainedFileSystem(root: layout.root, fileOps: fileOps))
            }
        }) ?? []
    }

    /// Saves which mods are on and the saved mod settings as a preset. A
    /// preset with the same name is replaced.
    @discardableResult
    public func savePreset(named raw: String) async throws -> ModPreset {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                guard let name = validateDisplayName(raw) else { throw LauncherError.io("Preset name is invalid") }
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                var presets = Self.loadPresets(layout: layout, fs: fs)
                let replaced = presets.firstIndex { foldedName($0.name) == foldedName(name) }
                guard replaced != nil || presets.count < Self.maximumPresets else {
                    throw LauncherError.io("There are too many presets; delete one first")
                }
                let settings = try Self.savedUserConfig(layout: layout, fs: fs)
                let preset = ModPreset(id: replaced.map { presets[$0].id } ?? UUID().uuidString, name: name,
                    date: Date(), enabledMods: state.mods.filter(\.enabled).map(\.id), hasSettings: settings != nil)
                let settingsPath = layout.presetSettingsPath(preset.id)
                if let settings {
                    try fs.createDirectory(at: SafeRelativePath("\(layout.managerPath)/Presets"))
                    try fs.writeAtomically(settings, to: settingsPath)
                } else if try fs.itemType(at: settingsPath) == .regularFile {
                    try fs.removeFile(at: settingsPath)
                }
                if let replaced { presets[replaced] = preset } else { presets.append(preset) }
                try Self.savePresets(presets, layout: layout, fs: fs)
                return preset
            }
        }
    }

    public func deletePreset(id: String) async throws {
        let layout = layout, fileOps = fileOps
        try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                var presets = Self.loadPresets(layout: layout, fs: fs)
                presets.removeAll { $0.id == id }
                try Self.savePresets(presets, layout: layout, fs: fs)
                let path = layout.presetSettingsPath(id)
                if try fs.itemType(at: path) == .regularFile { try fs.removeFile(at: path) }
            }
        }
    }

    /// Turns on exactly the preset's mods (as one change History can undo)
    /// and lays its saved settings over the current ones (the current ones
    /// are backed up in Saved Settings history; settings of mods the preset
    /// doesn't know stay). Returns the change and how many of the preset's
    /// mods are no longer in the library.
    public func applyPreset(id: String) async throws -> ModPresetApplyResult {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                guard let preset = Self.loadPresets(layout: layout, fs: fs).first(where: { $0.id == id }) else {
                    throw LauncherError.io("That preset no longer exists")
                }
                let state = try Self.loadState(layout: layout, fs: fs)
                let wanted = Set(preset.enabledMods)
                let edits = state.mods.compactMap { mod -> ModLibraryEdit? in
                    let on = wanted.contains(mod.id)
                    guard mod.enabled != on, !(on && isDisabledByName(mod.folderPath)) else { return nil }
                    return .setEnabled(modID: mod.id, enabled: on)
                }
                let missing = wanted.subtracting(state.mods.map(\.id)).count
                let path = layout.presetSettingsPath(preset.id)
                if preset.hasSettings, try fs.itemType(at: path) == .regularFile {
                    let settings = try fs.readFile(at: path, maxBytes: ModSupportConstants.maximumSRMIUserConfigBytes)
                    let current = try Self.savedUserConfig(layout: layout, fs: fs)
                    try Self.replaceUserConfig(ModUserConfigMerge.overlay(base: current, top: settings),
                        layout: layout, fs: fs)
                }
                let result = try Self.applyEdits(edits, kind: .preset, subject: preset.name, strict: false,
                    layout: layout, fileOps: fileOps)
                return ModPresetApplyResult(result: result, missing: missing)
            }
        }
    }
}
