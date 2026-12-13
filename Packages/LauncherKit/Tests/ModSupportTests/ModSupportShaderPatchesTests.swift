// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
@testable import ModSupport
import Testing

private let phoneVS = [
    "void main(",
    "  float4 v0 : POSITION0,",
    "  float2 v3 : TEXCOORD7,",
    "  out float4 o0 : SV_POSITION0,",
    "  out float4 o1 : COLOR0,",
    "  out float4 o2 : TEXCOORD0,",
    "  out float2 o3 : TEXCOORD3)",
    "{",
    "  o2.xy = v2.xy;",
    "  o2.zw = cb0[9].xy * v0.ww + r0.xy;",
    "  o3.xy = v3.xy;",
    "}",
    "",
]

private let phoneBarVS = [
    "void main(",
    "\tout float4 o1 : COLOR0,",
    "\tout float4 o2 : TEXCOORD0)",
    "{",
    "\to2.xy = v2.xy;",
    "\to2.zw = v3.xy;",
    "}",
    "",
]

@Test func phoneShadersGetTheGameSemanticsKeepingLineEndings() throws {
    let source = Data(phoneVS.joined(separator: "\r\n").utf8)
    let patched = try #require(ModSupportShaderPatches.patched(source, fileName: "Phone_VS.hlsl"))
    let text = try #require(String(data: patched, encoding: .utf8))
    #expect(text.contains("  out float2 o2 : TEXCOORD0,\r\n  out float2 o4 : TEXCOORD1,\r\n  out float2 o3 : TEXCOORD3)\r\n"))
    #expect(text.contains("  o4.xy = cb0[9].xy * v0.ww + r0.xy;\r\n"))
    #expect(!text.contains("o2.zw"))
    #expect(!text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    // Patching again changes nothing: o4 is already there.
    #expect(ModSupportShaderPatches.patched(patched, fileName: "phone_vs.hlsl") == nil)

    let bar = try #require(ModSupportShaderPatches.patched(Data(phoneBarVS.joined(separator: "\n").utf8),
        fileName: "phonebar_vs.hlsl"))
    let barText = try #require(String(data: bar, encoding: .utf8))
    #expect(barText.contains("\tout float2 o2 : TEXCOORD0,\n\tout float2 o4 : TEXCOORD3)\n{"))
    #expect(barText.contains("\to4.xy = v3.xy;\n"))
}

@Test func otherShadersAndOtherVersionsAreLeftAlone() {
    let source = Data(phoneVS.joined(separator: "\n").utf8)
    #expect(ModSupportShaderPatches.patched(source, fileName: "body_vs.hlsl") == nil)
    let changed = Data(phoneVS.filter { !$0.contains("o2.zw") }.joined(separator: "\n").utf8)
    #expect(ModSupportShaderPatches.patched(changed, fileName: "phone_vs.hlsl") == nil)
    let twice = Data((phoneVS + ["  o2.zw = cb0[9].xy * v0.ww + r0.xy;"]).joined(separator: "\n").utf8)
    #expect(ModSupportShaderPatches.patched(twice, fileName: "phone_vs.hlsl") == nil)
}

@Test func prebuiltShaderNames() {
    #expect(ModSupportShaderPatches.isPrebuilt("phone_vs.vs_5_0.8000.bin", of: "phone_vs.hlsl"))
    #expect(ModSupportShaderPatches.isPrebuilt("PHONE_VS.vs_5_0.0.bin", of: "phone_vs.hlsl"))
    #expect(!ModSupportShaderPatches.isPrebuilt("phonebar_vs.vs_5_0.8000.bin", of: "phone_vs.hlsl"))
    #expect(!ModSupportShaderPatches.isPrebuilt("phone_vs.vs_5_0.8000.bin.bak", of: "phone_vs.hlsl"))
    #expect(!ModSupportShaderPatches.isPrebuilt("phone_vs.bin", of: "phone_vs.hlsl"))
}

@Test func theLaunchCopyIsPatchedAndItsPrebuiltShaderRemoved() throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let fs = try ContainedFileSystem(root: root)
    let source = Data(phoneVS.joined(separator: "\r\n").utf8)
    try writeFile(Data("[TextureOverrideX]\nhash = 1\n".utf8), to: root.appendingPathComponent("mod/Cellphone.ini"))
    try writeFile(source, to: root.appendingPathComponent("mod/phone_vs.hlsl"))
    try writeFile(Data("old".utf8), to: root.appendingPathComponent("mod/phone_vs.vs_5_0.8000.bin"))
    try writeFile(Data("keep".utf8), to: root.appendingPathComponent("mod/phonebar_vs.vs_5_0.8000.bin"))
    try writeFile(source, to: root.appendingPathComponent("mod/DISABLED_old/phone_vs.hlsl"))

    let checked = try ModSupportSessionCompat.analyze(fs: fs, modDirectory: SafeRelativePath("mod"),
        id: "mod", name: "Phone", rewrite: false)
    #expect(checked.mod.patchedShaders == ["phone_vs.hlsl"])
    #expect(try Data(contentsOf: root.appendingPathComponent("mod/phone_vs.hlsl")) == source)

    let mod = try ModSupportSessionCompat.apply(fs: fs, modDirectory: SafeRelativePath("mod"), id: "mod", name: "Phone")
    #expect(mod.patchedShaders == ["phone_vs.hlsl"])
    let patched = try String(contentsOf: root.appendingPathComponent("mod/phone_vs.hlsl"), encoding: .utf8)
    #expect(patched.contains("out float2 o4 : TEXCOORD1,"))
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("mod/phone_vs.vs_5_0.8000.bin").path))
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("mod/phonebar_vs.vs_5_0.8000.bin").path))
    #expect(try Data(contentsOf: root.appendingPathComponent("mod/DISABLED_old/phone_vs.hlsl")) == source)
}
