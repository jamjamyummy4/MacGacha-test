// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation

/// The game saves `d3dx_user.ini` with persistent variables of the INIs it
/// loaded only. Storing that file as is dropped the saved settings (outfit
/// toggles and so on) of every mod that was switched off for a launch.
///
/// Each variable is attributed to a mod: `$\mods\<id>\…` names the mod's
/// session folder, and `$\<namespace>\…` matches a `namespace =` that one of
/// the session's mods declares. A session is seeded only with the variables of
/// the mods it loads plus every unattributed one (the core and libraries),
/// so the game never reports the others as unknown. When the session ends, the
/// stored variables of mods it did not load are added back to what it saved.
/// The game stays the authority for everything it loaded.
enum ModUserConfigMerge {
    struct Parsed {
        /// Lines without their line ending.
        var lines: [[UInt8]]
        var newline: [UInt8]
        /// Lowercased variable name for each line that assigns one.
        var keys: [String?]
    }

    static func parse(_ data: Data) -> Parsed {
        let bytes = [UInt8](data)
        var lines: [[UInt8]] = []
        var newline: [UInt8] = [0x0A]
        var sawNewline = false
        var start = 0
        while start < bytes.count {
            var end = start
            while end < bytes.count && bytes[end] != 0x0A { end += 1 }
            var contentEnd = end
            if contentEnd > start && bytes[contentEnd - 1] == 0x0D { contentEnd -= 1 }
            if !sawNewline && end < bytes.count {
                newline = contentEnd < end ? [0x0D, 0x0A] : [0x0A]
                sawNewline = true
            }
            lines.append(Array(bytes[start..<contentEnd]))
            start = end + 1
        }
        return Parsed(lines: lines, newline: newline, keys: lines.map(key(of:)))
    }

    /// `$\mods\x\a.ini\swapvar = 1` → `$\mods\x\a.ini\swapvar`, lowercased.
    static func key(of line: [UInt8]) -> String? {
        let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("$"), let equals = text.firstIndex(of: "=") else { return nil }
        let key = text[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
        return key.count > 1 ? key : nil
    }

    /// The mod a variable belongs to, or nil for the core, libraries and
    /// anything that cannot be attributed.
    static func owner(of key: String, namespaceOwners: [String: String]) -> String? {
        guard key.hasPrefix("$\\") else { return nil }
        let path = key.dropFirst(2)
        if path.hasPrefix("mods\\") {
            let id = path.dropFirst(5).prefix { $0 != "\\" }
            return id.isEmpty ? nil : String(id)
        }
        guard let slash = path.lastIndex(of: "\\") else { return nil }
        return namespaceOwners[String(path[..<slash])]
    }

    /// Namespace → mod ID, both lowercased, from a session report.
    static func namespaceOwners(_ report: ModSessionReport?) -> [String: String] {
        var owners: [String: String] = [:]
        for mod in report?.mods ?? [] {
            for namespace in mod.namespaces where owners[namespace] == nil { owners[namespace] = mod.id.lowercased() }
        }
        return owners
    }

    /// The stored file without the variables of mods this session does not load.
    static func seed(_ stored: Data, loaded: Set<String>, namespaceOwners: [String: String]) -> Data {
        let parsed = parse(stored)
        var kept: [[UInt8]] = []
        for (line, key) in zip(parsed.lines, parsed.keys) {
            if let key, let owner = owner(of: key, namespaceOwners: namespaceOwners), !loaded.contains(owner) {
                continue
            }
            kept.append(line)
        }
        guard kept.count != parsed.lines.count else { return stored }
        return render(kept, newline: parsed.newline)
    }

    /// What to store after a session: the file the game saved plus the stored
    /// variables of mods that session did not load. A session that left no
    /// file cleared the settings of everything it loaded; nil means nothing
    /// is left to store.
    static func merged(stored: Data?, harvested: Data?, loaded: Set<String>,
        namespaceOwners: [String: String]) -> Data? {
        guard let stored else { return harvested }
        var saved = parse(harvested ?? Data())
        let savedKeys = Set(saved.keys.compactMap { $0 })
        let previous = parse(stored)
        var preserved: [[UInt8]] = []
        for (line, key) in zip(previous.lines, previous.keys) {
            guard let key, !savedKeys.contains(key),
                let owner = owner(of: key, namespaceOwners: namespaceOwners), !loaded.contains(owner) else { continue }
            preserved.append(line)
        }
        guard !preserved.isEmpty else { return harvested }
        if harvested == nil { saved.newline = previous.newline }
        var lines = saved.lines
        while let last = lines.last, last.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) { lines.removeLast() }
        if let header = lines.firstIndex(where: { sectionName($0) == "constants" }) {
            var insert = header + 1
            while insert < lines.count, sectionName(lines[insert]) == nil { insert += 1 }
            lines.insert(contentsOf: preserved, at: insert)
        } else {
            lines.append(Array("[Constants]".utf8))
            lines.append(contentsOf: preserved)
        }
        return render(lines, newline: saved.newline)
    }

    static func sectionName(_ line: [UInt8]) -> String? {
        let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("["), let close = text.firstIndex(of: "]") else { return nil }
        return text[text.index(after: text.startIndex)..<close].trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func render(_ lines: [[UInt8]], newline: [UInt8]) -> Data {
        var output: [UInt8] = []
        for line in lines {
            output.append(contentsOf: line)
            output.append(contentsOf: newline)
        }
        return Data(output)
    }
}
