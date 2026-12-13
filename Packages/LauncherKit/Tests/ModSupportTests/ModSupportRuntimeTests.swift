// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
@testable import ModSupport
import Testing

private let dxmtRuntime = "dxmt-wine11.22mg1.1-dxmt0.80"

@Test func dxmtBundlesAreExperimentalRuntimesForPackagesValidatedOnD3DMetal() {
    #expect(ModSupportConstants.isSupportedRuntime(fixtureRuntime))
    for id in ["dxmt-wine11.22mg1.1-dxmt0.80", "dxmt-wine11.22mg1.0-dxmt0.80", "dxmt-wine11.20mg1.0-dxmt0.80"] {
        #expect(ModSupportConstants.isSupportedRuntime(id))
        #expect(ModSupportConstants.package(supporting: [fixtureRuntime], allows: id))
        // A package that names neither is still refused.
        #expect(!ModSupportConstants.package(supporting: ["d3dmetal-wine11.22mg1.1-gptk4.0b3"], allows: id))
    }
    for id in ["dxmt-wine11.0-dxmt0.80", "dxmt-wine11.0cx-dxmt0.80", "d3dmetal-wine11.22mg1.1-gptk4.0b3"] {
        #expect(!ModSupportConstants.isSupportedRuntime(id))
        #expect(!ModSupportConstants.package(supporting: [fixtureRuntime], allows: id))
    }
    #expect(ModSupportProfile.genshin.experimentalRuntimeBundleIDs == ModSupportConstants.experimentalRuntimeBundleIDs)
}

@Test func prepareLaunchRunsOnDXMTWithItsOwnShaderCache() async throws {
    let root = try makeTestRoot(); defer { removeTestRoot(root) }
    let store = ModSupportStore(paths: appPaths(root))
    let package = try PackageFixture(root: root)
    try await store.install(manifest: package.manifest(), archive: package.archive)
    try await store.setInjectionEnabled(true, acknowledgingRisk: true)
    let backend = try makeBackend(root: root)

    let prepared = try #require(try await store.prepareLaunch(gameID: "starrail", runtimeBundleID: dxmtRuntime,
        backendD3D11: backend))
    let reportURL = prepared.sessionDirectory.appendingPathComponent(".macgacha-session-report.json")
    let report = try JSONDecoder().decode(ModSessionReport.self, from: Data(contentsOf: reportURL))
    // The shader cache is keyed by runtime, so DXMT never reuses D3DMetal's.
    #expect(report.shaderCacheKey?.hasSuffix("_" + dxmtRuntime) == true)

    do {
        _ = try await store.prepareLaunch(gameID: "starrail", runtimeBundleID: "dxmt-wine11.0-dxmt0.80",
            backendD3D11: backend)
        Issue.record("An unlisted DXMT bundle was accepted")
    } catch let error as LauncherError {
        guard case .io = error else { throw error }
    }
}
