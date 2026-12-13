// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// One supported game's XXMI identity. Storage, package and launch settings stay
/// separate so installing or enabling one game can never touch another.
public struct ModSupportProfile: Sendable, Hashable {
    public let gameID: String
    public let packageID: String
    public let archiveName: String
    /// The bundled manifest must not collide with another game's `manifest.json`
    /// after Xcode flattens the resources directory.
    public let manifestName: String
    public let runnerTarget: String
    public let bundledSubdirectory: String
    public let suggestedLibraryFolderName: String
    /// How this game's prepared snapshot is loaded. HSR keeps the established
    /// hook runner; ZZZ and Genshin Impact load the session payload as an
    /// ordinary native DLL.
    public let loadingMode: ModLoadingMode
    /// The model importer folder under `Core/` that the package's d3dx.ini
    /// includes (`Core/<coreName>/main.ini`).
    public let coreName: String
    /// The only runtime bundle injection is verified on. A newer recommended
    /// catalog bundle never inherits this authorization.
    public var verifiedRuntimeBundleID: String { ModSupportConstants.runtimeBundleID }
    /// DXMT bundles mods also load on, experimentally (see ModSupportConstants).
    public var experimentalRuntimeBundleIDs: Set<String> { ModSupportConstants.experimentalRuntimeBundleIDs }
    /// The bundled HSR package predates the stricter id check; imported HSR
    /// packages keep working exactly as before.
    let requiresExactPackageID: Bool

    public static let starRail = ModSupportProfile(gameID: "starrail", packageID: "hsr-srmi",
        archiveName: "hsr-srmi.zip", manifestName: "manifest.json",
        runnerTarget: "StarRail.exe", bundledSubdirectory: "XXMI",
        suggestedLibraryFolderName: "MacGacha-HSR-Mods", loadingMode: .hookRunner,
        coreName: "SRMI", requiresExactPackageID: false)
    public static let zzz = ModSupportProfile(gameID: "zzz", packageID: "zzz-zzmi",
        archiveName: "zzz-zzmi.zip", manifestName: "zzz-zzmi.manifest.json",
        runnerTarget: "ZenlessZoneZero.exe", bundledSubdirectory: "XXMI",
        suggestedLibraryFolderName: "MacGacha-ZZZ-Mods", loadingMode: .nativeProxy,
        coreName: "ZZMI", requiresExactPackageID: true)
    /// Genshin Impact uses the ZZZ route: GIMI is placed as the prefix's native
    /// d3d11.dll for one session and chains to the D3DMetal backend.
    public static let genshin = ModSupportProfile(gameID: "genshin", packageID: "genshin-gimi",
        archiveName: "genshin-gimi.zip", manifestName: "genshin-gimi.manifest.json",
        runnerTarget: "GenshinImpact.exe", bundledSubdirectory: "XXMI",
        suggestedLibraryFolderName: "MacGacha-GI-Mods", loadingMode: .nativeProxy,
        coreName: "GIMI", requiresExactPackageID: true)

    public static let all = [starRail, zzz, genshin]

    public static func find(gameID: String) -> ModSupportProfile? {
        all.first { $0.gameID == gameID }
    }

    func accepts(packageID: String) -> Bool {
        !requiresExactPackageID || packageID == self.packageID
    }
}
