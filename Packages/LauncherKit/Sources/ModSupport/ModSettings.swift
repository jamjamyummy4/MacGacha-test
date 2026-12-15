// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// One setting a mod keeps between launches (a `global persist` variable),
/// with the value the game uses now and the values it can take. Mods whose
/// options live in an in-game menu keep them in these variables too, so this
/// is how such a mod is set up from MacGacha.
public struct ModSetting: Sendable, Equatable, Identifiable {
    /// "file|$var", lowercased.
    public var id: String { ModControls.id(file: variable.file, variable: variable.name) }
    public let variable: ModPersistentVariable
    /// The value in use: the running game's, else the saved one, else the INI's.
    public let value: String
    /// Whether `value` came from saved settings (or the running game) rather
    /// than the INI's starting value.
    public let isSaved: Bool
    /// The values the mod sets or tests, in numeric order (at least the starting one).
    public let options: [String]
    /// The keys that change it in game.
    public let keys: [ModKeyBinding]
}

/// A mod's settings, and where a change to them goes.
public struct ModSettings: Sendable, Equatable {
    public let settings: [ModSetting]
    /// True when the values are the running game's and a change goes into it.
    public let isLive: Bool
    /// Settings saved under the ID of a mod that is no longer in the library
    /// (an earlier copy of this one, imported again) that this mod could use.
    public var adoptable: ModSettingsAdoption?
}

public struct ModSettingsAdoption: Sendable, Equatable {
    /// The earlier mod's ID, as its settings are saved.
    public let modID: String
    /// How many of this mod's settings it has values for.
    public let values: Int
}

/// Where a changed setting went.
public enum ModSettingWrite: Sendable, Equatable {
    /// Into the running game's settings file: it takes effect after F10.
    case live
    /// Into the saved settings, used from the next launch.
    case saved
}

/// The game has a session with mods that hasn't finished, and it isn't the
/// one named, so changing the saved settings now would be overwritten.
public struct ModSettingsSessionActive: Error, Sendable {}

extension ModSupportStore {
    /// A mod's settings. With `sessionDirectory` (the running game's, while it
    /// runs with mods) the values are read from the file the game uses.
    public func modSettings(modID: String, sessionDirectory: URL?) async throws -> ModSettings {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                let mod = state.mods[try Self.modIndex(modID, in: state)]
                let controls = Self.controls(for: mod, library: library)
                let live = try sessionDirectory.flatMap { try Self.liveUserConfigPath($0, layout: layout, fs: fs) }
                let data: Data?
                if let live {
                    data = (try? fs.itemType(at: live)) == .regularFile
                        ? try fs.readFile(at: live, maxBytes: ModSupportConstants.maximumSRMIUserConfigBytes) : nil
                } else {
                    data = try Self.savedUserConfig(layout: layout, fs: fs)
                }
                let values = Self.savedValues(data)
                var seen: Set<String> = []
                let settings = controls.persistent.compactMap { variable -> ModSetting? in
                    // A file that declares a variable twice still has one setting.
                    guard seen.insert(ModControls.id(file: variable.file, variable: variable.name)).inserted else {
                        return nil
                    }
                    let key = Self.savedValueKey(of: variable, mod: mod.id, namespace: controls.namespaces[variable.file])
                    return ModSetting(variable: variable, value: values[key] ?? variable.value, isSaved: values[key] != nil,
                        options: controls.options(for: variable), keys: controls.keys(changing: variable))
                }
                var result = ModSettings(settings: settings, isLive: live != nil)
                if live == nil {
                    let suffixes = Self.idSettingSuffixes(controls, mod: mod.id)
                    let missing = Set(settings.filter { !$0.isSaved }.map(\.id))
                    result.adoptable = Self.adoptableSettings(values, suffixes: suffixes.filter { missing.contains($0.value) },
                        library: Set(state.mods.map { $0.id.lowercased() }))
                }
                return result
            }
        }
    }

    /// Sets one of a mod's settings. While the game runs with mods
    /// (`sessionDirectory`), the value goes into the file the game uses: the
    /// player presses F10 to load it, and it is saved when the game closes.
    /// Otherwise it goes into the saved settings as a new revision, so the
    /// earlier settings can be restored.
    public func setModSetting(modID: String, settingID: String, to value: String,
        sessionDirectory: URL?) async throws -> ModSettingWrite {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard Double(trimmed) != nil, trimmed.count <= Self.maximumSettingValueLength,
            !trimmed.lowercased().contains("n") else {
            throw LauncherError.io("Settings are numbers")
        }
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                let mod = state.mods[try Self.modIndex(modID, in: state)]
                let controls = Self.controls(for: mod, library: library)
                guard let variable = controls.persistent.first(where: {
                    ModControls.id(file: $0.file, variable: $0.name) == settingID.lowercased()
                }) else { throw LauncherError.io("That setting is no longer in the mod") }
                let key = Self.savedValueKey(of: variable, mod: mod.id, namespace: controls.namespaces[variable.file])
                if let sessionDirectory {
                    guard let live = try Self.liveUserConfigPath(sessionDirectory, layout: layout, fs: fs) else {
                        throw LauncherError.io("The game has just closed. Change the setting again to save it.")
                    }
                    let current = (try? fs.itemType(at: live)) == .regularFile
                        ? try fs.readFile(at: live, maxBytes: ModSupportConstants.maximumSRMIUserConfigBytes) : nil
                    try fs.writeAtomically(ModUserConfigMerge.setting(current, key: key, to: trimmed), to: live)
                    return .live
                }
                guard try Self.activeSessionNames(layout: layout, fs: fs).isEmpty else {
                    throw ModSettingsSessionActive()
                }
                let stored = try Self.savedUserConfig(layout: layout, fs: fs)
                try Self.replaceUserConfig(ModUserConfigMerge.setting(stored, key: key, to: trimmed),
                    layout: layout, fs: fs)
                return .saved
            }
        }
    }

    /// Copies the settings saved under an earlier copy's ID (see
    /// `ModSettings.adoptable`) to this mod, as a new saved-settings revision.
    /// Returns how many values were copied.
    public func adoptModSettings(modID: String, from oldID: String) async throws -> Int {
        let layout = layout, fileOps = fileOps
        return try await gate.run {
            try await BlockingIO.run {
                let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
                let state = try Self.loadState(layout: layout, fs: fs)
                guard !state.mods.contains(where: { $0.id.lowercased() == oldID.lowercased() }) else {
                    throw LauncherError.io("That mod is still in the library")
                }
                guard try Self.activeSessionNames(layout: layout, fs: fs).isEmpty else {
                    throw ModSettingsSessionActive()
                }
                let library = try Self.libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
                let mod = state.mods[try Self.modIndex(modID, in: state)]
                let controls = Self.controls(for: mod, library: library)
                var data = try Self.savedUserConfig(layout: layout, fs: fs)
                let values = Self.savedValues(data)
                let oldPrefix = "$\\mods\\\(oldID.lowercased())\\"
                var copied = 0
                for (suffix, _) in Self.idSettingSuffixes(controls, mod: mod.id) {
                    guard let value = values[oldPrefix + suffix] else { continue }
                    data = ModUserConfigMerge.setting(data, key: "$\\mods\\\(mod.id.lowercased())\\" + suffix, to: value)
                    copied += 1
                }
                if copied > 0, let data { try Self.replaceUserConfig(data, layout: layout, fs: fs) }
                return copied
            }
        }
    }

    /// "file.ini\\var" → "file|$var" for the mod's settings saved under its
    /// ID (those of files without a namespace).
    static func idSettingSuffixes(_ controls: ModControls, mod id: String) -> [String: String] {
        let prefix = "$\\mods\\\(id.lowercased())\\"
        var suffixes: [String: String] = [:]
        for variable in controls.persistent where controls.namespaces[variable.file] == nil {
            let key = savedValueKey(of: variable, mod: id, namespace: nil)
            guard key.hasPrefix(prefix) else { continue }
            suffixes[String(key.dropFirst(prefix.count))] = ModControls.id(file: variable.file, variable: variable.name)
        }
        return suffixes
    }

    /// The mod ID, not in the library, with the most values for `suffixes`.
    static func adoptableSettings(_ values: [String: String], suffixes: [String: String],
        library: Set<String>) -> ModSettingsAdoption? {
        guard !suffixes.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for key in values.keys where key.hasPrefix("$\\mods\\") {
            let rest = key.dropFirst(7)
            guard let slash = rest.firstIndex(of: "\\") else { continue }
            let owner = String(rest[..<slash])
            guard !library.contains(owner), suffixes[String(rest[rest.index(after: slash)...])] != nil else { continue }
            counts[owner, default: 0] += 1
        }
        guard let best = counts.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }) else {
            return nil
        }
        return ModSettingsAdoption(modID: best.key, values: best.value)
    }

    /// The settings file of a session that is still running, or nil when it
    /// has finished (its marker is gone), so a closed game is never written.
    static func liveUserConfigPath(_ sessionDirectory: URL, layout: ModSupportLayout,
        fs: ContainedFileSystem) throws -> SafeRelativePath? {
        let name = try canonicalSessionName(for: sessionDirectory, layout: layout)
        guard let payload = try activeSessionPayload(name, layout: layout, fs: fs) else { return nil }
        return sessionUserConfigPath(name, layout: layout, payloadDirectory: payload)
    }

    /// Sessions prepared and not yet finished.
    static func activeSessionNames(layout: ModSupportLayout, fs: ContainedFileSystem) throws -> [String] {
        guard (try? fs.itemType(at: layout.sessionsRootPath)) == .directory else { return [] }
        return try fs.contentsOfDirectory(at: layout.sessionsRootPath).compactMap { path in
            guard let name = path.components.last, isCanonicalSessionName(name),
                (try? fs.itemType(at: layout.sessionMarkerPath(name))) == .regularFile else { return nil }
            return name
        }
    }
}

extension ModUserConfigMerge {
    /// The file with `key` set to `value`: its line is rewritten in place
    /// (keeping how the name is written and the line ending), or a line is
    /// added at the end of `[Constants]`, which is created when missing.
    static func setting(_ data: Data?, key: String, to value: String) -> Data {
        let parsed = parse(data ?? Data())
        var lines = parsed.lines
        let lowered = key.lowercased()
        if let index = parsed.keys.firstIndex(where: { $0 == lowered }) {
            let text = String(decoding: lines[index], as: UTF8.self)
            let name = text[..<(text.firstIndex(of: "=") ?? text.endIndex)].trimmingCharacters(in: .whitespaces)
            lines[index] = Array("\(name) = \(value)".utf8)
        } else {
            let header = lines.firstIndex {
                String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespaces).lowercased() == "[constants]"
            }
            if header == nil {
                if let last = lines.last, !last.isEmpty { lines.append([]) }
                lines.append(Array("[Constants]".utf8))
            }
            // After the last line of [Constants]: before the next section, or at the end.
            let start = (header ?? lines.count - 1) + 1
            var insert = lines.count
            for index in start..<lines.count where String(decoding: lines[index], as: UTF8.self)
                .trimmingCharacters(in: .whitespaces).hasPrefix("[") {
                insert = index
                break
            }
            while insert > start, lines[insert - 1].isEmpty { insert -= 1 }
            lines.insert(Array("\(lowered) = \(value)".utf8), at: insert)
        }
        var bytes: [UInt8] = []
        for line in lines {
            bytes += line
            bytes += parsed.newline
        }
        return Data(bytes)
    }
}
