// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation

/// Edits for launch copies of mods that run on DXMT (the experimental
/// runtimes in `ModSupportConstants.experimentalRuntimeBundleIDs`). Windows
/// and D3DMetal accept both patterns as written; DXMT 0.80 does not. Only
/// session copies are rewritten, and only for a DXMT launch.
///
/// 1. Compute output drawn as a vertex buffer. Shape-key mods (Shapes.hlsl)
///    copy a mesh into a compute shader's UAV slot, keep it with
///    `ResourceX = ref cs-u5`, run the shader and draw `vb0 = ResourceX`.
///    3DMigoto creates that UAV copy for unordered access only, and DXMT's
///    IASetVertexBuffers drops any buffer not created for vertex use, so the
///    mesh is drawn from stale data (long stretched triangles). After the
///    section's last `Dispatch` the copy gets `ResourceX = copy cs-u5`: the
///    shader's output is copied into a buffer created with ResourceX's own
///    flags, which include vertex-buffer use because the mod binds it to `vb`.
///
/// 2. Short swizzles in ShaderRegex replacements. A source operand written
///    with two or three swizzle letters (`r1.xw`, `-r0.yyy`) is assembled by
///    3DMigoto as a mask-mode operand, which DXMT's shader converter cannot
///    read: the game aborts when the shader is first used. Each is written out
///    to the four letters it means, as `scripts/xxmi-gimi-payload.py` does for
///    the GIMI package.
enum ModSupportDXMTCompat {
    struct Rewrite: Equatable {
        /// The rewritten INI, or nil when nothing changed.
        var data: Data?
        /// Sections that got a vertex-buffer copy, as written.
        var vertexBufferCopies: [String] = []
        /// Short source swizzles written out to four letters.
        var swizzles = 0
    }

    static let note = "; MacGacha (DXMT): copy the compute output into a buffer DXMT can bind as a vertex buffer"

    static func rewrite(_ data: Data) -> Rewrite {
        var lines = splitLines(data)
        var result = Rewrite()
        let vertexBuffers = vertexBufferResources(lines)
        var insertions: [(after: Int, line: Line)] = []
        var section = "", sectionName = ""
        var sectionLines: [Int] = []
        func finishSection() {
            let found = vertexBufferCopies(lines, indices: sectionLines, resources: vertexBuffers)
            if !found.isEmpty { result.vertexBufferCopies.append(sectionName) }
            insertions += found
        }
        for index in lines.indices {
            guard let text = lines[index].text else { continue }
            var trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("\u{FEFF}") { trimmed.removeFirst() }
            if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
                finishSection()
                sectionName = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
                section = sectionName.lowercased()
                sectionLines = []
                continue
            }
            if trimmed.isEmpty || trimmed.hasPrefix(";") { continue }
            sectionLines.append(index)
            if section.hasPrefix("shaderregex"), section.hasSuffix(".replace") {
                let (normalized, changed) = normalizeSwizzles(text)
                if changed > 0 {
                    lines[index].replace(with: normalized)
                    result.swizzles += changed
                }
            }
        }
        finishSection()
        guard !insertions.isEmpty || result.swizzles > 0 else { return Rewrite() }
        for insertion in insertions.sorted(by: { $0.after > $1.after }) {
            // The last line may have no ending of its own.
            if lines[insertion.after].newline.isEmpty { lines[insertion.after].newline = insertion.line.newline }
            lines.insert(insertion.line, at: insertion.after + 1)
            lines.insert(Line(text: note, newline: insertion.line.newline), at: insertion.after + 1)
        }
        var output = Data()
        output.reserveCapacity(data.count + insertions.count * 160)
        for line in lines { output.append(line.bytes); output.append(line.newline) }
        result.data = output
        return result
    }

    // MARK: - Lines

    /// One line with its original ending. `text` is nil when the line is not
    /// UTF-8; such lines are copied through unchanged.
    struct Line {
        var bytes: Data
        var newline: Data
        var text: String?

        init(bytes: Data, newline: Data) {
            self.bytes = bytes
            self.newline = newline
            text = String(data: bytes, encoding: .utf8)
        }

        init(text: String, newline: Data) {
            self.init(bytes: Data(text.utf8), newline: newline)
        }

        mutating func replace(with text: String) {
            bytes = Data(text.utf8)
            self.text = text
        }
    }

    static func splitLines(_ data: Data) -> [Line] {
        let bytes = [UInt8](data)
        var lines: [Line] = []
        var start = 0
        while start < bytes.count {
            var end = start
            while end < bytes.count && bytes[end] != 0x0A { end += 1 }
            var contentEnd = end
            if contentEnd > start && bytes[contentEnd - 1] == 0x0D { contentEnd -= 1 }
            lines.append(Line(bytes: Data(bytes[start..<contentEnd]),
                newline: Data(bytes[contentEnd..<min(end + 1, bytes.count)])))
            start = end + 1
        }
        return lines
    }

    /// The file's line ending (CRLF or LF), from its first line that has one.
    static func lineEnding(_ lines: [Line]) -> Data {
        lines.first(where: { !$0.newline.isEmpty })?.newline ?? Data([0x0A])
    }

    /// `key = value` with the `pre`/`post` prefix dropped from the key, both
    /// trimmed; the key lowercased.
    static func assignment(_ text: String) -> (key: String, value: String)? {
        guard let equals = text.firstIndex(of: "=") else { return nil }
        var key = text[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["pre ", "post "] where key.hasPrefix(prefix) {
            key = String(key.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return (key, text[text.index(after: equals)...].trimmingCharacters(in: .whitespaces))
    }

    // MARK: - Compute output as a vertex buffer

    /// Lowercased resources the INI binds to a vertex-buffer slot by
    /// reference (`vb0 = ResourceX`, `vb1 = ref ResourceX`).
    static func vertexBufferResources(_ lines: [Line]) -> Set<String> {
        var result: Set<String> = []
        for line in lines {
            guard let text = line.text, !text.trimmingCharacters(in: .whitespaces).hasPrefix(";"),
                let pair = assignment(text), isSlot(pair.key, prefix: "vb") else { continue }
            let words = pair.value.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let target = words.last, target.hasPrefix("resource"), !words.contains("copy") else { continue }
            result.insert(String(target))
        }
        return result
    }

    /// `ResourceX = ref <stage>-u<n>` lines in one section whose resource is
    /// drawn as a vertex buffer, each with the line to add: after the last
    /// `Dispatch` that follows it before the slot is rebound, or right after
    /// it when the section dispatched before it.
    static func vertexBufferCopies(_ lines: [Line], indices: [Int], resources: Set<String>)
        -> [(after: Int, line: Line)] {
        guard !resources.isEmpty else { return [] }
        var result: [(after: Int, line: Line)] = []
        for (position, index) in indices.enumerated() {
            guard let text = lines[index].text, let pair = assignment(text),
                resources.contains(pair.key) else { continue }
            let words = pair.value.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard words.count == 2, words[0] == "ref", isUAVSlot(words[1]) else { continue }
            let slot = words[1]
            var dispatch: Int?
            for later in indices[(position + 1)...] {
                guard let laterText = lines[later].text else { continue }
                if assignment(laterText)?.key == slot { break }
                if isDispatch(laterText) { dispatch = later }
            }
            if dispatch == nil, indices[..<position].contains(where: { lines[$0].text.map(isDispatch) == true }) {
                dispatch = index
            }
            guard let after = dispatch else { continue }
            let indent = String(text.prefix { $0 == " " || $0 == "\t" })
            let name = text[..<text.firstIndex(of: "=")!].trimmingCharacters(in: .whitespaces)
            let line = Line(text: "\(indent)\(name) = copy \(slot)", newline: lineEnding(lines))
            result.append((after, line))
        }
        return result
    }

    static func isDispatch(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        let key = assignment(trimmed)?.key ?? trimmed
        return key == "dispatch" || key == "dispatch_indirect"
    }

    /// `vb0`…`vb31` style keys.
    static func isSlot(_ key: String, prefix: String) -> Bool {
        guard key.hasPrefix(prefix) else { return false }
        let number = key.dropFirst(prefix.count)
        return !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// `cs-u5`, `ps-u1`: a shader stage's unordered-access slot.
    static func isUAVSlot(_ word: String) -> Bool {
        let parts = word.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, ["vs", "hs", "ds", "gs", "ps", "cs"].contains(String(parts[0])) else { return false }
        return isSlot(String(parts[1]), prefix: "u")
    }

    // MARK: - Short swizzles

    static let conditionOps: Set<String> = ["if_nz", "if_z", "breakc_nz", "breakc_z", "continuec_nz",
        "continuec_z", "discard_nz", "discard_z", "retc_nz", "retc_z"]
    static let twoDestinationOps: Set<String> = ["imul", "udiv", "umul", "sincos", "swapc", "uaddc", "usubb"]

    /// One assembly line of a ShaderRegex replacement with each two- or
    /// three-letter source swizzle written out to four letters, and how many
    /// changed. Repeated letters broadcast (`.yyy` to `.yyyy`); otherwise each
    /// lane reads itself and unused lanes repeat the first letter (`.xw` under
    /// `.xyw` to `.xyxw`). A condition keeps its first letter.
    static func normalizeSwizzles(_ line: String) -> (String, Int) {
        var body = Substring(line)
        let indent = body.prefix { $0 == " " || $0 == "\t" }
        body = body.dropFirst(indent.count)
        var trailing = ""
        while let last = body.last, last == " " || last == "\t" { body.removeLast() }
        if body.hasSuffix("\\n") { trailing = "\\n"; body.removeLast(2) }
        // The opcode, with any `(texture2d)(float,…)` modifiers attached.
        var opcodeEnd = body.startIndex
        var depth = 0
        while opcodeEnd < body.endIndex {
            let ch = body[opcodeEnd]
            if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }
            else if depth == 0, ch == " " || ch == "\t" { break }
            opcodeEnd = body.index(after: opcodeEnd)
        }
        let opcode = String(body[..<opcodeEnd])
        let base = String(opcode.prefix { $0 != "(" })
        guard let first = base.first, first.isLetter, first.isLowercase, !base.hasPrefix("dcl_"),
            base.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), opcodeEnd < body.endIndex else {
            return (line, 0)
        }
        var operands = splitOperands(String(body[opcodeEnd...]))
        let destinations = conditionOps.contains(base) ? 0 : twoDestinationOps.contains(base) ? 2 : 1
        guard operands.count > destinations else { return (line, 0) }
        var mask = ""
        if destinations > 0 {
            let destination = operands[0].trimmingCharacters(in: .whitespaces)
            mask = trailingSwizzle(destination).map { $0.count <= 4 ? $0 : "xyzw" } ?? "xyzw"
        }
        var changed = 0
        for i in destinations..<operands.count {
            let operand = operands[i]
            let lead = operand.prefix { $0 == " " || $0 == "\t" }
            var core = Substring(operand.trimmingCharacters(in: .whitespaces))
            var prefix = "", suffix = ""
            if core.hasPrefix("-") { prefix += "-"; core.removeFirst() }
            if core.hasPrefix("|") { prefix += "|"; core.removeFirst() }
            if core.hasSuffix("|") { suffix = "|"; core.removeLast() }
            guard !core.hasPrefix("l("), !core.hasPrefix("d("), let letters = trailingSwizzle(String(core)),
                letters.count == 2 || letters.count == 3 else { continue }
            let register = core.dropLast(letters.count + 1)
            guard !register.isEmpty else { continue }
            let swizzle = destinations == 0 ? String(letters.first!) : fourLetters(letters, mask: mask)
            operands[i] = "\(lead)\(prefix)\(register).\(swizzle)\(suffix)"
            changed += 1
        }
        guard changed > 0 else { return (line, 0) }
        let joined = operands.joined(separator: ",").trimmingCharacters(in: .whitespaces)
        return ("\(indent)\(opcode) \(joined)\(trailing)", changed)
    }

    /// The letters after the last `.` when they are all swizzle letters.
    static func trailingSwizzle(_ operand: String) -> String? {
        guard let dot = operand.lastIndex(of: ".") else { return nil }
        let letters = operand[operand.index(after: dot)...]
        guard !letters.isEmpty, letters.allSatisfy({ "xyzw".contains($0) }) else { return nil }
        return String(letters)
    }

    static func fourLetters(_ letters: String, mask: String) -> String {
        if Set(letters).count == 1 { return String(repeating: letters.first!, count: 4) }
        let keep = Set(letters).union(mask)
        return String("xyzw".map { keep.contains($0) ? $0 : letters.first! })
    }

    static func splitOperands(_ text: String) -> [String] {
        var operands: [String] = []
        var depth = 0
        var current = ""
        for ch in text {
            if ch == "(" || ch == "[" { depth += 1 } else if ch == ")" || ch == "]" { depth -= 1 }
            if ch == ",", depth == 0 {
                operands.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        operands.append(current)
        return operands
    }
}
