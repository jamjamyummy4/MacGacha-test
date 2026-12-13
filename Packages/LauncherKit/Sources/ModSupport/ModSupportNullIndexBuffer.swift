// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// Mods commonly hide a model part with `ib = null`. On Windows the engine
/// then finds no index buffer bound and draws nothing for that part. Under
/// D3DMetal the unbind does not take effect, so the part is redrawn with a
/// previously bound part's triangles and its own textures, which shows up as
/// textures stretched across the wrong part of the body. An `ib =` line naming
/// a resource whose file is missing binds nothing on Windows too, so it fails
/// the same way.
///
/// Each launch session's copy of an enabled mod gets those lines replaced with
/// a three-index all-zero buffer. Its one triangle is degenerate, so the part
/// stays hidden exactly as on Windows. The mod library is never changed: only
/// the session copies are rewritten (see ModSupportSessionCompat).
enum ModSupportNullIndexBuffer {
    static let resourceName = "ResourceMacGachaHiddenIB"
    /// Merged multi-outfit INIs reach a few MB; anything far larger is not a
    /// hand-written mod INI and is left alone.
    static let maximumINIBytes = 32 << 20

    struct Rewrite: Equatable {
        /// The rewritten INI, or nil when nothing changed.
        var data: Data?
        var nullLines = 0
        var missingLines = 0
    }

    /// The rewritten INI, or nil when it has no active `ib = null` line or
    /// already defines the replacement resource.
    static func rewritten(_ data: Data) -> Data? { rewrite(data).data }

    /// Replaces `ib = null` and `ib = <name>` for every resource section name
    /// in `missing` (lowercased). Works on raw bytes so any encoding and line
    /// ending survive untouched.
    static func rewrite(_ data: Data, hiding missing: Set<String> = []) -> Rewrite {
        let bytes = [UInt8](data)
        guard !containsASCIICaseInsensitive(bytes, "[" + resourceName.lowercased() + "]") else { return Rewrite() }
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count + 256)
        var result = Rewrite()
        var start = 0
        var newline: [UInt8] = [0x0A]
        var sawNewline = false
        while start < bytes.count {
            var end = start
            while end < bytes.count && bytes[end] != 0x0A { end += 1 }
            var contentEnd = end
            if contentEnd > start && bytes[contentEnd - 1] == 0x0D { contentEnd -= 1 }
            if !sawNewline && end < bytes.count {
                newline = contentEnd < end ? [0x0D, 0x0A] : [0x0A]
                sawNewline = true
            }
            let line = bytes[start..<contentEnd]
            let value = indexBufferValue(line)
            if value == "null" || value.map({ missing.contains($0) }) == true {
                if value == "null" { result.nullLines += 1 } else { result.missingLines += 1 }
                let indent = line.prefix { $0 == 0x20 || $0 == 0x09 }
                output.append(contentsOf: indent)
                output.append(contentsOf: Array("ib = \(resourceName)".utf8))
            } else {
                output.append(contentsOf: line)
            }
            output.append(contentsOf: bytes[contentEnd..<min(end + 1, bytes.count)])
            start = end + 1
        }
        let replaced = result.nullLines + result.missingLines
        guard replaced > 0 else { return Rewrite() }
        if let last = output.last, last != 0x0A { output.append(contentsOf: newline) }
        for text in ["",
            "; MacGacha (D3DMetal): \(replaced) \"ib =\" line(s) above that bound no index buffer",
            "; (\"null\" or a missing file) now bind this all-zero one. Its one triangle is",
            "; degenerate, so the part stays hidden as on Windows.",
            "[\(resourceName)]",
            "type = Buffer",
            "format = DXGI_FORMAT_R32_UINT",
            "data = 0 0 0"] {
            output.append(contentsOf: Array(text.utf8))
            output.append(contentsOf: newline)
        }
        result.data = Data(output)
        return result
    }

    /// `ib = null` with any spacing and letter case, alone on its line.
    /// 3DMigoto has no trailing comments, and `;` lines are never matched.
    static func isNullIndexBufferLine(_ line: ArraySlice<UInt8>) -> Bool {
        indexBufferValue(line) == "null"
    }

    /// The lowercased value of an `ib = <value>` line, or nil for any other line.
    static func indexBufferValue(_ line: ArraySlice<UInt8>) -> String? {
        let isSpace: (UInt8) -> Bool = { $0 == 0x20 || $0 == 0x09 }
        guard let equals = line.firstIndex(of: 0x3D) else { return nil }
        let key = Array(line[line.startIndex..<equals].drop(while: isSpace).reversed().drop(while: isSpace).reversed())
        guard lowercasedASCII(key) == Array("ib".utf8) else { return nil }
        let value = Array(line[(equals + 1)...].drop(while: isSpace).reversed().drop(while: isSpace).reversed())
        guard !value.isEmpty else { return nil }
        return String(decoding: lowercasedASCII(value), as: UTF8.self)
    }

    static func lowercasedASCII(_ bytes: [UInt8]) -> [UInt8] {
        bytes.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }
    }

    private static func containsASCIICaseInsensitive(_ bytes: [UInt8], _ needle: String) -> Bool {
        let pattern = Array(needle.utf8)
        guard !pattern.isEmpty, bytes.count >= pattern.count else { return false }
        let lowered = lowercasedASCII(bytes)
        outer: for i in 0...(lowered.count - pattern.count) {
            for j in 0..<pattern.count where lowered[i + j] != pattern[j] { continue outer }
            return true
        }
        return false
    }
}
