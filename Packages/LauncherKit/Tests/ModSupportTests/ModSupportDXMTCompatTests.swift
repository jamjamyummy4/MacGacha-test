// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
@testable import ModSupport
import Testing

/// The shape-key pattern (Shapes.hlsl): the compute output is kept by
/// reference before the dispatch and drawn as a vertex buffer.
private let shapesINI = [
    "[TextureOverrideBody]",
    "hash = 1234abcd",
    "vb0 = ResourceBodyPosition",
    "",
    "[CustomShaderComputeShapes]",
    "x88 = $size",
    "cs-t50 = copy ResourceBodyPosition.1",
    "cs = Shapes.hlsl",
    "cs-u5 = copy ResourceBodyPosition.1",
    "ResourceBodyPosition = ref cs-u5",
    "Dispatch = 19157, 1, 1",
    "cs-u5 = null",
    "cs-t50 = null",
    "",
    "[ResourceBodyPosition]",
    "type = Buffer",
    "stride = 40",
    "filename = BodyPosition.buf",
]

@Test func dxmtComputeOutputIsCopiedAfterTheDispatch() throws {
    let input = Data(shapesINI.joined(separator: "\r\n").utf8)
    let result = ModSupportDXMTCompat.rewrite(input)
    #expect(result.vertexBufferCopies == ["CustomShaderComputeShapes"])
    #expect(result.swizzles == 0)
    let output = try #require(result.data.flatMap { String(data: $0, encoding: .utf8) })
    #expect(output.contains("ResourceBodyPosition = ref cs-u5\r\nDispatch = 19157, 1, 1\r\n"
        + ModSupportDXMTCompat.note + "\r\nResourceBodyPosition = copy cs-u5\r\ncs-u5 = null\r\n"))
    // The last line had no ending and still has none.
    #expect(output.hasSuffix("filename = BodyPosition.buf"))
    #expect(!output.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
}

@Test func dxmtComputeCopyNeedsAVertexBufferUseAndADispatch() {
    // Not drawn as a vertex buffer.
    var lines = shapesINI
    lines[2] = "ps-t0 = ResourceBodyPosition"
    #expect(ModSupportDXMTCompat.rewrite(Data(lines.joined(separator: "\n").utf8)).data == nil)
    // Drawn from its own copy: already a vertex buffer.
    lines[2] = "vb0 = copy ResourceBodyPosition"
    #expect(ModSupportDXMTCompat.rewrite(Data(lines.joined(separator: "\n").utf8)).data == nil)
    // No dispatch in the section.
    lines = shapesINI.filter { !$0.hasPrefix("Dispatch") }
    #expect(ModSupportDXMTCompat.rewrite(Data(lines.joined(separator: "\n").utf8)).data == nil)
    // The slot is rebound before the dispatch.
    lines = shapesINI
    lines.insert("cs-u5 = ResourceOther", at: 10)
    #expect(ModSupportDXMTCompat.rewrite(Data(lines.joined(separator: "\n").utf8)).data == nil)
    // A commented-out binding does not count.
    lines = shapesINI
    lines[2] = "; vb0 = ResourceBodyPosition"
    #expect(ModSupportDXMTCompat.rewrite(Data(lines.joined(separator: "\n").utf8)).data == nil)
}

@Test func dxmtComputeCopyAfterAnEarlierDispatchFollowsTheReference() throws {
    let lines = [
        "[TextureOverrideBody]", "vb1 = ref ResourceMesh", "",
        "[CustomShaderMesh]", "cs-u2 = copy ResourceMesh.1", "dispatch = 10, 1, 1",
        "  ResourceMesh = ref cs-u2", "cs-u2 = null",
    ]
    let result = ModSupportDXMTCompat.rewrite(Data(lines.joined(separator: "\n").utf8))
    let output = try #require(result.data.flatMap { String(data: $0, encoding: .utf8) })
    #expect(output.contains("  ResourceMesh = ref cs-u2\n" + ModSupportDXMTCompat.note
        + "\n  ResourceMesh = copy cs-u2\ncs-u2 = null"))
}

@Test func dxmtShortSwizzlesAreWrittenOutInShaderRegexReplacements() throws {
    let lines = [
        "[ShaderRegexOutline]", "shader_model = ps_5_0", "",
        "[ShaderRegexOutline.Pattern]", "mul r0.xy, r1.xy, r2.xy\\n", "",
        "[ShaderRegexOutline.Pattern.Replace]",
        "add r10.xyw, r10.xyw, r11.xw\\n",
        "  mul r0.xyz, -r1.yyy, cb0[2].xyzx\\n",
        "if_nz r3.xy\\n",
        "mov r0.xy, l(1.000000, 2.000000, 0, 0)\\n",
        "; mov r0.xy, r1.xy\\n",
        "",
        "[TextureOverrideX]", "run = CommandListX", "x = r1.xy",
    ]
    let result = ModSupportDXMTCompat.rewrite(Data(lines.joined(separator: "\n").utf8))
    #expect(result.swizzles == 4)
    let output = try #require(result.data.flatMap { String(data: $0, encoding: .utf8) })
    #expect(output.contains("\nadd r10.xyw, r10.xyxw, r11.xyxw\\n\n"))
    #expect(output.contains("\n  mul r0.xyz, -r1.yyyy, cb0[2].xyzx\\n\n"))
    #expect(output.contains("\nif_nz r3.x\\n\n"))
    #expect(output.contains("\nmov r0.xy, l(1.000000, 2.000000, 0, 0)\\n\n"))
    #expect(output.contains("\n; mov r0.xy, r1.xy\\n\n"))
    #expect(output.contains("[ShaderRegexOutline.Pattern]\nmul r0.xy, r1.xy, r2.xy\\n\n"))
}

@Test func dxmtEditsOnlyTheDXMTLaunchCopy() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let fs = try ContainedFileSystem(root: root)
    let source = Data(shapesINI.joined(separator: "\n").utf8)
    try writeFile(source, to: root.appendingPathComponent("mod/Body.ini"))
    try writeFile(Data(repeating: 1, count: 80), to: root.appendingPathComponent("mod/BodyPosition.buf"))

    let plain = try ModSupportSessionCompat.apply(fs: fs, modDirectory: SafeRelativePath("mod"), id: "mod", name: "Body")
    #expect(plain.dxmtVertexBufferCopies.isEmpty)
    #expect(try Data(contentsOf: root.appendingPathComponent("mod/Body.ini")) == source)

    let checked = try ModSupportSessionCompat.analyze(fs: fs, modDirectory: SafeRelativePath("mod"),
        id: "mod", name: "Body", rewrite: false, dxmt: true)
    #expect(checked.mod.dxmtVertexBufferCopies == ["Body.ini: [CustomShaderComputeShapes]"])
    #expect(try Data(contentsOf: root.appendingPathComponent("mod/Body.ini")) == source)

    let dxmt = try ModSupportSessionCompat.apply(fs: fs, modDirectory: SafeRelativePath("mod"), id: "mod",
        name: "Body", dxmt: true)
    #expect(dxmt.dxmtVertexBufferCopies == ["Body.ini: [CustomShaderComputeShapes]"])
    let written = try String(contentsOf: root.appendingPathComponent("mod/Body.ini"), encoding: .utf8)
    #expect(written.contains("Dispatch = 19157, 1, 1\n" + ModSupportDXMTCompat.note
        + "\nResourceBodyPosition = copy cs-u5\n"))
}

@Test func dxmtReportFieldsDecodeFromOlderReports() throws {
    let old = #"{"schemaVersion":1,"mods":[{"id":"a","name":"A"}]}"#
    let report = try JSONDecoder().decode(ModSessionReport.self, from: Data(old.utf8))
    #expect(report.runtimeBundleID == nil)
    #expect(report.timing == nil)
    #expect(report.mods.first?.dxmtVertexBufferCopies == [])
    #expect(report.mods.first?.dxmtSwizzles == 0)
}
