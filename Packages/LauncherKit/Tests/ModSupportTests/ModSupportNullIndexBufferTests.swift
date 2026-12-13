// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
@testable import ModSupport
import Testing

private func text(_ data: Data?) -> String? { data.flatMap { String(data: $0, encoding: .utf8) } }

@Test func nullIndexBufferRewriteKeepsIndentationAndCRLF() throws {
    let input = "[TextureOverrideDress]\r\nhash = f6e9af7d\r\n\tib = null\r\n  IB=NULL  \r\nps-t0 = ResourceDress\r\n"
    let output = try #require(text(ModSupportNullIndexBuffer.rewritten(Data(input.utf8))))
    #expect(output.hasPrefix("[TextureOverrideDress]\r\nhash = f6e9af7d\r\n\tib = ResourceMacGachaHiddenIB\r\n"
        + "  ib = ResourceMacGachaHiddenIB\r\nps-t0 = ResourceDress\r\n"))
    #expect(output.hasSuffix("[ResourceMacGachaHiddenIB]\r\ntype = Buffer\r\nformat = DXGI_FORMAT_R32_UINT\r\ndata = 0 0 0\r\n"))
    #expect(!output.contains("ib = null\r"))
    #expect(!output.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
}

@Test func nullIndexBufferRewriteIgnoresCommentsOtherKeysAndRewrittenFiles() throws {
    let untouched = "; ib = null\nvb0 = null\nib = ResourceBody\nibx = null\nib = nullish\n"
    #expect(ModSupportNullIndexBuffer.rewritten(Data(untouched.utf8)) == nil)

    let once = try #require(ModSupportNullIndexBuffer.rewritten(Data("ib = null".utf8)))
    let onceText = try #require(text(once))
    #expect(onceText.hasPrefix("ib = ResourceMacGachaHiddenIB\n"))
    #expect(ModSupportNullIndexBuffer.rewritten(once) == nil)
    #expect(ModSupportNullIndexBuffer.rewritten(Data("[resourcemacgachahiddenib]\nib = null\n".utf8)) == nil)
}

@Test func nullIndexBufferRewritePreservesNonUTF8Bytes() throws {
    var input = Data("; caf".utf8); input.append(0xE9); input.append(contentsOf: Array("\nib = null\n".utf8))
    let output = try #require(ModSupportNullIndexBuffer.rewritten(input))
    #expect(output.prefix(6) == input.prefix(6))
    #expect(output.range(of: Data("\nib = ResourceMacGachaHiddenIB\n".utf8)) != nil)
}

@Test func prepareLaunchRewritesNullIndexBuffersOnlyInTheSessionCopy() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = ModSupportStore(paths: appPaths(root))
    let package = try PackageFixture(root: root)
    try await store.install(manifest: package.manifest(), archive: package.archive)
    let original = Data("[TextureOverrideDress]\nhash = fixture\nib = null\n".utf8)
    let folder = try makeModFolder(root: root, name: "Hidden Part",
        extra: ["mod.ini": original, "parts/Extra.INI": Data("ib = null\n".utf8)])
    try await store.importMod(from: folder)
    let snapshot = try await store.snapshot()
    let id = try #require(snapshot.mods.first { $0.name == "Hidden Part" }?.id)
    try await store.setInjectionEnabled(true, acknowledgingRisk: true)
    let prepared = try #require(try await store.prepareLaunch(gameID: "starrail",
        runtimeBundleID: fixtureRuntime, backendD3D11: try makeBackend(root: root)))

    let copy = prepared.sessionDirectory.appendingPathComponent("payload/Mods").appendingPathComponent(id)
    let session = try String(contentsOf: copy.appendingPathComponent("mod.ini"), encoding: .utf8)
    #expect(session.contains("\nib = ResourceMacGachaHiddenIB\n"))
    #expect(session.contains("[ResourceMacGachaHiddenIB]"))
    let nested = try String(contentsOf: copy.appendingPathComponent("parts/Extra.INI"), encoding: .utf8)
    #expect(nested.hasPrefix("ib = ResourceMacGachaHiddenIB\n"))
    #expect(try Data(contentsOf: copy.appendingPathComponent("textures/body.dds")) == Data("DDS fixture".utf8))

    let library = try await store.modsDirectoryURL().appendingPathComponent(id)
    #expect(try Data(contentsOf: library.appendingPathComponent("mod.ini")) == original)
}
