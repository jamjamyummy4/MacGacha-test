// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// Fixes for specific mods' custom vertex shaders whose outputs only line up
/// with the game's pixel shader by register.
///
/// A mod that redraws a game draw with its own vertex shader (`draw =
/// from_caller` in a CustomShader) keeps the game's pixel shader. D3D11 on
/// Windows links the two by register, so a shader that writes `o2` as one
/// float4 TEXCOORD0 feeds a pixel shader expecting TEXCOORD0 in `o2.xy` and
/// TEXCOORD1 in `o2.zw`. D3DMetal links by semantic name, finds no TEXCOORD1
/// and the draw is lost. Each patch splits the output into the semantics the
/// game's own vertex shader declares (read from its signature).
///
/// Only the session copy is changed. The patched source then no longer
/// matches the mod's prebuilt `.bin`, which is removed from the copy so
/// 3DMigoto compiles the fixed source (and ModCompiledShaders keeps the result).
enum ModSupportShaderPatches {
    static let maximumSourceBytes = 1 << 20

    struct Patch: Sendable {
        /// Lowercased file name the patch applies to.
        let fileName: String
        /// Lines (whitespace-insensitive) that must each appear exactly once,
        /// and what replaces them. `\n` in a replacement starts a new line
        /// with the original line's indent and line ending.
        let replacements: [(line: String, with: String)]
    }

    static let patches: [Patch] = [
        // HSR "Cellphone texture mod" V1.4: the wallpaper redraw over game VS
        // eec35f974a28be87, whose o2.zw is TEXCOORD1.
        Patch(fileName: "phone_vs.hlsl", replacements: [
            ("out float4 o2 : TEXCOORD0,", "out float2 o2 : TEXCOORD0,\nout float2 o4 : TEXCOORD1,"),
            ("o2.zw = cb0[9].xy * v0.ww + r0.xy;", "o4.xy = cb0[9].xy * v0.ww + r0.xy;"),
        ]),
        // The same mod's UI redraw over game VS 190e1e92c52cdb3c, whose o2.zw
        // is TEXCOORD3. Without it the phone's top buttons and other dialog
        // buttons disappear.
        Patch(fileName: "phonebar_vs.hlsl", replacements: [
            ("out float4 o2 : TEXCOORD0)", "out float2 o2 : TEXCOORD0,\nout float2 o4 : TEXCOORD3)"),
            ("o2.zw = v3.xy;", "o4.xy = v3.xy;"),
        ]),
    ]

    /// The patched source, or nil when the file is not one a patch matches
    /// exactly (already fixed, a different version, or `o4` already used).
    static func patched(_ data: Data, fileName: String) -> Data? {
        guard let patch = patches.first(where: { $0.fileName == fileName.lowercased() }),
            let text = String(data: data, encoding: .isoLatin1) else { return nil }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: "\n")
        guard !lines.contains(where: { $0.range(of: #"\bo4\b"#, options: .regularExpression) != nil }) else {
            return nil
        }
        for (anchor, replacement) in patch.replacements {
            let wanted = normalized(anchor)
            let hits = lines.indices.filter { normalized(lines[$0]) == wanted }
            guard hits.count == 1, let index = hits.first else { return nil }
            let line = lines[index]
            let carriageReturn = line.hasSuffix("\r") ? "\r" : ""
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            lines[index] = replacement.components(separatedBy: "\n")
                .map { indent + $0 }
                .joined(separator: newline) + carriageReturn
        }
        return lines.joined(separator: "\n").data(using: .isoLatin1)
    }

    /// True for a prebuilt 3DMigoto shader of `source`:
    /// `<stem>.<type>s_<model>.<flags hex>.bin`, e.g. `phone_vs.vs_5_0.8000.bin`.
    static func isPrebuilt(_ name: String, of source: String) -> Bool {
        let stem = (source as NSString).deletingPathExtension.lowercased()
        let parts = name.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == stem, parts[3] == "bin", parts[1].contains("_"),
            !parts[2].isEmpty, parts[2].allSatisfy(\.isHexDigit) else { return false }
        return true
    }

    private static func normalized(_ line: String) -> String {
        line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }).joined(separator: " ")
    }

    /// Patches the matching shader sources among `entries` (paths relative to
    /// `modDirectory`) and, when `rewrite` is set, writes them and removes
    /// their prebuilt `.bin` files. Returns the mod-relative paths patched.
    static func apply(fs: ContainedFileSystem, modDirectory: SafeRelativePath,
        entries: [ContainedFileSystem.TreeEntry], rewrite: Bool) throws -> [String] {
        let names = Set(patches.map(\.fileName))
        var patchedPaths: [String] = []
        for entry in entries where entry.type == .regularFile {
            let components = entry.path.components
            guard let name = components.last, names.contains(name.lowercased()),
                !components.contains(where: { $0.lowercased().hasPrefix("disabled") }),
                entry.size <= Int64(maximumSourceBytes) else { continue }
            let path = try SafeRelativePath(modDirectory.description + "/" + entry.path.description)
            guard let updated = patched(try fs.readFile(at: path, maxBytes: maximumSourceBytes),
                fileName: name) else { continue }
            patchedPaths.append(entry.path.description)
            guard rewrite else { continue }
            try fs.writeAtomically(updated, to: path)
            let parent = Array(components.dropLast())
            for sibling in entries where sibling.type == .regularFile {
                let siblingComponents = sibling.path.components
                guard Array(siblingComponents.dropLast()) == parent, let siblingName = siblingComponents.last,
                    isPrebuilt(siblingName, of: name) else { continue }
                try fs.removeItem(at: try SafeRelativePath(modDirectory.description + "/" + sibling.path.description))
            }
        }
        return patchedPaths
    }
}
