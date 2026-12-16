// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import Testing
import LauncherCore
import RuntimeManager
import Launch

private let installRoot = URL(fileURLWithPath: "/Users/x/Games/MacGacha/Honkai: Star Rail", isDirectory: true)
private let prefix = URL(fileURLWithPath: "/Prefixes/game-bundle", isDirectory: true)
private let wine = URL(fileURLWithPath: "/Runtimes/bundle/bin/wine")
private let roots: [ComponentKind: URL] = [.jadeite: URL(fileURLWithPath: "/Components/jadeite 4.1.0"),
    .steamShim: URL(fileURLWithPath: "/Components/steam-shim"), .genshinFps: URL(fileURLWithPath: "/Components/genshin-fps")]

private func resolve(_ game: String, settings: LaunchSettings? = nil, components: [ComponentKind: URL] = roots,
    base: [String: String] = [:]) throws -> ResolvedLaunch {
    try LaunchResolver.resolve(recipe: #require(Recipes.recipe(for: game)), settings: settings ?? .defaults(for: game),
        installRoot: installRoot, prefix: prefix, wineBinary: wine, proxyPort: 12345,
        componentRoots: components, baseEnvironment: base)
}

@Test(arguments: [RuntimeBackend.dxmt, .d3dmetal], [false, true])
func metalHUDEnvironmentIsExplicitForEveryEdition(backend: RuntimeBackend, enabled: Bool) throws {
    for game in GameDefinition.all.map(\.id) {
        var settings = LaunchSettings.defaults(for: game)
        settings.backend = backend; settings.compatibilityPatches = false; settings.metalHUD = enabled
        let value = try resolve(game, settings: settings, base: ["MTL_HUD_ENABLED": "inherited"])
        #expect(value.environment["MTL_HUD_ENABLED"] == (enabled ? "1" : nil))
    }
}

@Test(arguments: [RuntimeBackend.dxmt, .d3dmetal], [false, true])
func metalHUDOptionsResolveExactly(backend: RuntimeBackend, enabled: Bool) throws {
    let positions: [(MetalHUDPosition, String?)] = [
        (.topLeft, "topleft"), (.topCenter, "topcenter"), (.topRight, nil),
        (.centerLeft, "centerleft"), (.centered, "centered"), (.centerRight, "centerright"),
        (.bottomLeft, "bottomleft"), (.bottomCenter, "bottomcenter"), (.bottomRight, "bottomright")]
    let sizes: [(MetalHUDSize, String?)] = [(.small, "0.15"), (.standard, nil), (.large, "0.3")]
    let contents: [(MetalHUDContents, String?)] = [(.standard, nil), (.fpsOnly, "fps"),
        (.full, "device,layersize,memory,refreshrate,thermal,gamemode,fps,frameinterval,frameintervalgraph,gputime,presentdelay"),
        (.custom, "device,rosetta,fps,fpsgraph,gputime,presentdelay")]
    let inherited = ["MTL_HUD_ENABLED": "inherited", "MTL_HUD_ELEMENTS": "inherited",
        "MTL_HUD_ALIGNMENT": "inherited", "MTL_HUD_SCALE": "inherited", "MTL_HUD_UNKNOWN": "inherited"]
    for game in GameDefinition.all.map(\.id) {
        for (content, elements) in contents {
            for (position, alignment) in positions {
                for (size, scale) in sizes {
                    var settings = LaunchSettings.defaults(for: game)
                    settings.backend = backend
                    settings.compatibilityPatches = false
                    settings.metalHUD = enabled
                    settings.metalHUDContents = content
                    settings.metalHUDElements = [.presentdelay, .fpsgraph, .fps, .rosetta, .gputime, .device, .fps]
                    settings.metalHUDPosition = position
                    settings.metalHUDSize = size
                    var expected: [String: String] = [:]
                    if enabled {
                        expected["MTL_HUD_ENABLED"] = "1"
                        expected["MTL_HUD_ELEMENTS"] = elements
                        expected["MTL_HUD_ALIGNMENT"] = alignment
                        expected["MTL_HUD_SCALE"] = scale
                    }
                    let resolved = try resolve(game, settings: settings, base: inherited)
                    #expect(resolved.environment.filter { $0.key.hasPrefix("MTL_HUD_") } == expected)
                }
            }
        }
    }
}

@Test func genshinDefaultsD3DMetal() throws {
    let value = try resolve("genshin")
    #expect(value.executable == wine)
    #expect(value.currentDirectory == installRoot)
    #expect(value.arguments == [#"C:\windows\system32\steam.exe"#, #"Z:\Users\x\Games\MacGacha\Honkai: Star Rail\GenshinImpact.exe"#])
    #expect(value.environment == ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "WINEPREFIX": prefix.path,
        "D3DM_MAX_FPS": "60", "WINE_ENABLE_TIMEOUT_FIX": "1", "WINEESYNC": "1", "WINEDLLOVERRIDES": "", "WINEDEBUG": "fixme-all",
        "HTTP_PROXY": "http://127.0.0.1:12345", "HTTPS_PROXY": "http://127.0.0.1:12345",
        "http_proxy": "http://127.0.0.1:12345", "https_proxy": "http://127.0.0.1:12345"])
    #expect(value.hidden.map(\.description) == ["GenshinImpact_Data/upload_crash.exe", "GenshinImpact_Data/Plugins/crashreport.exe", "GenshinImpact_Data/Plugins/vulkan-1.dll"])
    #expect(value.blockedHosts.isEmpty)
    #expect(value.copyIfPresent.count == 1)
    #expect(value.copyIfPresent.first?.source.description == "HoYoKProtect.sys")
    #expect(value.copyIfPresent.first?.toSystem32 == "HoYoKProtect.sys")
    #expect(value.requiredComponents == [.steamShim])
    #expect(value.preparation == PreparationRequest(retina: false, steamShim: roots[.steamShim], dxmtExtras: [], nvidiaKeys: false,
        windowsVersion: .win11, wpfSoftwareRendering: true))
}

@Test func starRailDefaults() throws {
    let value = try resolve("starrail")
    #expect(value.arguments == [#"Z:\Components\jadeite 4.1.0\jadeite.exe"#, #"Z:\Users\x\Games\MacGacha\Honkai: Star Rail\StarRail.exe"#])
    #expect(value.blockedHosts == ["globaldp-prod-os01.starrails.com"])
    #expect(value.hidden.map(\.description) == ["StarRail_Data/Plugins/x86_64/crashreport.exe", "StarRail_Data/Plugins/x86_64/vulkan-1.dll"])
    #expect(value.environment["D3DM_MAX_FPS"] == "60")
    #expect(value.environment["WINE_ENABLE_TIMEOUT_FIX"] == nil)
    #expect(value.requiredComponents == [.jadeite])
    #expect(value.copyIfPresent.isEmpty)
}

@Test(arguments: [RuntimeBackend.d3dmetal, .dxmt]) func zzzDirectX12(backend: RuntimeBackend) throws {
    var settings = LaunchSettings.defaults(for: "zzz"); settings.backend = backend
    let value = try resolve("zzz", settings: settings)
    #expect(value.arguments == [#"C:\windows\system32\steam.exe"#, #"Z:\Users\x\Games\MacGacha\Honkai: Star Rail\ZenlessZoneZero.exe"#]
        + (backend == .d3dmetal ? ["-use-d3d12"] : []))
    #expect(value.environment["WINE_ENABLE_TIMEOUT_FIX"] == "1")
    #expect(value.hidden.map(\.description) == ["ZenlessZoneZero_Data/Plugins/x86_64/vulkan-1.dll"])
    #expect(value.copyIfPresent.first?.source.description == "HoYoKProtect.sys")
    #expect(value.blockedHosts.isEmpty)
    settings.directX12 = false
    #expect(try !resolve("zzz", settings: settings).arguments.contains("-use-d3d12"))
}

@Test(arguments: ["genshin", "starrail", "zzz", "genshin-cn", "starrail-cn", "zzz-cn"]) func onlyZZZCNClearsItsWebViewRenderMethod(game: String) throws {
    let expected: Region? = game == "zzz-cn" ? .mainlandChina : nil
    #expect(try resolve(game).preparation.webViewRenderReset == expected)
}

@Test(arguments: [RuntimeBackend.dxmt, .d3dmetal], [false, true])
func onlyGenshinEditionsRequireWPFSoftwareRendering(backend: RuntimeBackend, compatibilityPatches: Bool) throws {
    for game in GameDefinition.all.map(\.id) {
        var settings = LaunchSettings.defaults(for: game)
        settings.backend = backend
        settings.compatibilityPatches = compatibilityPatches
        #expect(try resolve(game, settings: settings).preparation.wpfSoftwareRendering == (game == "genshin" || game == "genshin-cn"))
    }
}

@Test(arguments: ["genshin", "starrail", "zzz"], [Int?.none, 30, 60, 90, 120]) func dxmtFrameLimit(game: String, limit: Int?) throws {
    var settings = LaunchSettings.defaults(for: game); settings.backend = .dxmt; settings.frameLimit = limit; settings.retina = true
    let value = try resolve(game, settings: settings)
    let config = value.environment["DXMT_CONFIG"] ?? ""
    #expect(config.contains("d3d11.preferredMaxFrameRate=") == (limit != nil))
    if let limit { #expect(config.contains("d3d11.preferredMaxFrameRate=\(limit)")) }
    #expect(value.environment["D3DM_MAX_FPS"] == nil)
    #expect(value.environment["WINEESYNC"] == nil)
    #expect(value.environment["WINEMSYNC"] == "1")
    #expect(value.environment["GST_PLUGIN_FEATURE_RANK"] == "atdec:MAX,avdec_h264:MAX")
    #expect(value.preparation.retina)
    #expect(value.preparation.dxmtExtras == (game == "starrail" ? ["winemetal.dll", "nvngx.dll"] : ["winemetal.dll"]))
    #expect(value.preparation.nvidiaKeys == (game == "starrail"))
    #expect(value.environment["DXMT_ENABLE_NVEXT"] == (game == "starrail" ? "1" : nil))
    #expect(config.contains("dxgi.customVendorId=10de;dxgi.customDeviceId=2684") == (game == "starrail"))
}

private let retinaScreen = DisplayPointSize(width: 1512, height: 982, scale: 2)

private func resolveUpscaled(_ game: String, backend: RuntimeBackend = .dxmt, retina: Bool = true,
    display: DisplayPointSize? = retinaScreen, upscaling: Bool = true, scale: Int = 50,
    wineFitsAnyRatio: Bool = false) throws -> ResolvedLaunch {
    var settings = LaunchSettings.defaults(for: game)
    settings.backend = backend; settings.retina = retina; settings.metalFXUpscaling = upscaling
    settings.metalFXRenderScale = scale
    let main = "00000000-0000-0000-0000-000000000001"
    return try LaunchResolver.resolve(recipe: #require(Recipes.recipe(for: game)), settings: settings,
        installRoot: installRoot, prefix: prefix, wineBinary: wine, proxyPort: 12345,
        componentRoots: roots, baseEnvironment: [:], displays: [main, "00000000-0000-0000-0000-000000000002"],
        displaySizes: display.map { [main: $0] } ?? [:], wineFitsAnyRatio: wineFitsAnyRatio)
}

@Test(arguments: ["genshin", "genshin-cn"]) func metalFXUpscalingFillsTheScreenAtHalfResolution(game: String) throws {
    let value = try resolveUpscaled(game)
    #expect(value.metalFXUpscale == MetalFXUpscaling.Plan(display: retinaScreen, step: nil))
    #expect(value.preparation.emulateModeset == false)
    #expect(value.environment["DXMT_METALFX_SPATIAL_SWAPCHAIN"] == "1")
    #expect(value.environment["DXMT_CONFIG"]?.contains("d3d11.metalSpatialUpscaleFactor=2.00") == true)
    #expect(value.environment["DXMT_CONFIG"]?.contains("d3d11.preferredMaxFrameRate=60") == true)
    // Retina would make DXMT's output 4x the window; it is off for this launch only.
    #expect(!value.preparation.retina)
    let tail = Array(value.arguments.suffix(9))
    #expect(tail == ["-monitor", "1", "-screen-fullscreen", "0", "-popupwindow",
        "-screen-width", "1512", "-screen-height", "982"])
}

@Test func metalFXUpscalingUsesTheScreensOwnScale() throws {
    let value = try resolveUpscaled("genshin", display: DisplayPointSize(width: 1280, height: 720, scale: 1.5))
    #expect(value.environment["DXMT_CONFIG"]?.contains("d3d11.metalSpatialUpscaleFactor=1.50") == true)
    #expect(Array(value.arguments.suffix(4)) == ["-screen-width", "1280", "-screen-height", "720"])
}

@Test func metalFXUpscalingIsLeftOutWhereItCantWork() throws {
    var cases: [ResolvedLaunch] = []
    cases.append(try resolveUpscaled("genshin", upscaling: false))
    cases.append(try resolveUpscaled("genshin", backend: .d3dmetal))
    cases.append(try resolveUpscaled("starrail"))
    cases.append(try resolveUpscaled("zzz"))
    // No more pixels than points, or no size: nothing to gain, nothing to size the window by.
    cases.append(try resolveUpscaled("genshin", display: DisplayPointSize(width: 1920, height: 1080, scale: 1)))
    cases.append(try resolveUpscaled("genshin", display: nil))
    for value in cases {
        #expect(value.metalFXUpscale == nil)
        #expect(value.environment["DXMT_METALFX_SPATIAL_SWAPCHAIN"] == nil)
        #expect(value.environment["DXMT_CONFIG"]?.contains("metalSpatialUpscaleFactor") != true)
        #expect(!value.arguments.contains("-popupwindow"))
        #expect(value.preparation.retina)
    }
}

// A MacBook Pro 14" at its default "looks like 1512 × 982" and a 4K screen at "looks like 1920 × 1080".
// The laptop's larger mode sizes are the ones a tester's 3024x1964 display offered (60, 68, 76 and 89%).
private let laptop = DisplayPointSize(width: 1512, height: 982, scale: 2, modes: [
    DisplayModeSize(width: 1147, height: 745), DisplayModeSize(width: 1352, height: 878),
    DisplayModeSize(width: 1512, height: 982), DisplayModeSize(width: 1800, height: 1169),
    DisplayModeSize(width: 2048, height: 1330), DisplayModeSize(width: 2294, height: 1490),
    DisplayModeSize(width: 2704, height: 1756)])
private let fourK = DisplayPointSize(width: 1920, height: 1080, scale: 2, modes: [
    DisplayModeSize(width: 1920, height: 1080), DisplayModeSize(width: 2560, height: 1440)])

@Test func metalFXStepsAreWineSizesWithTheScreensShape() {
    // 1800x1169, 2048x1330 and 2294x1490 have the shape but abort Wine (see the next test).
    #expect(MetalFXUpscaling.steps(for: laptop) == [MetalFXUpscaling.Step(percent: 89, width: 2704, height: 1756)])
    #expect(MetalFXUpscaling.steps(for: fourK).map(\.percent) == [67, 75, 83])
    #expect(MetalFXUpscaling.steps(for: fourK).map(\.width) == [2560, 2880, 3200])
    // A portrait screen gets the same sizes turned on their side.
    let portrait = DisplayPointSize(width: 1080, height: 1920, scale: 2)
    #expect(MetalFXUpscaling.steps(for: portrait).first == MetalFXUpscaling.Step(percent: 67, width: 1440, height: 2560))
    #expect(MetalFXUpscaling.steps(for: DisplayPointSize(width: 1920, height: 1080, scale: 1)).isEmpty)
    let steps = MetalFXUpscaling.steps(for: fourK)
    #expect(MetalFXUpscaling.step(nearest: 50, in: steps) == nil)
    #expect(MetalFXUpscaling.step(nearest: 70, in: steps)?.percent == 67)
    #expect(MetalFXUpscaling.step(nearest: 71, in: steps)?.percent == 75)
    #expect(MetalFXUpscaling.step(nearest: 95, in: steps)?.percent == 83)
}

// win32u's make_ratio asserts that dpi × real / mode, reduced, has both parts below 65536.
@Test func metalFXStepsLeaveOutSizesWhoseRatioAbortsWine() {
    func step(_ width: Int, _ height: Int) -> MetalFXUpscaling.Step { .init(percent: 0, width: width, height: height) }
    func fits(_ width: Int, _ height: Int, dpi: Int = 96) -> Bool {
        MetalFXUpscaling.wineCanEmulate(step(width, height), displayWidth: 3024, displayHeight: 1964, dpi: dpi)
    }
    // The tester's crash: 2294x1490 reduces to 145152/1147 and 94272/745.
    #expect(!fits(2294, 1490))
    #expect(!fits(1800, 1169))  // 188544/1169 on the height
    #expect(!fits(2048, 1330))  // 94272/665
    #expect(fits(2704, 1756))   // 18144/169 and 47136/439
    #expect(!fits(2704, 1756, dpi: 192))
    #expect(fits(1512, 982) && fits(1512, 982, dpi: 192))
    // Every step on a 4K screen divides evenly enough.
    for size in MetalFXUpscaling.steps(for: fourK) {
        #expect(MetalFXUpscaling.wineCanEmulate(size, displayWidth: 3840, displayHeight: 2160))
    }
}

@Test func theTestersCrashingScaleNowUsesAStepWineAccepts() throws {
    let value = try resolveUpscaled("genshin", display: laptop, scale: 76)
    #expect(value.metalFXUpscale?.step == MetalFXUpscaling.Step(percent: 89, width: 2704, height: 1756))
    #expect(Array(value.arguments.suffix(4)) == ["-screen-width", "2704", "-screen-height", "1756"])
    #expect(value.environment["DXMT_CONFIG"]?.contains("d3d11.metalSpatialUpscaleFactor=1.1184") == true)
}

@Test func aWineWithTheRatioFixOffersEveryStep() throws {
    #expect(MetalFXUpscaling.steps(for: laptop, wineFitsAnyRatio: true).map(\.percent) == [60, 68, 76, 89])
    #expect(MetalFXUpscaling.wineFitsAnyRatio(componentIDs: ["wine-11.22-macgacha-1.2", "dxmt-0.80"]))
    #expect(!MetalFXUpscaling.wineFitsAnyRatio(componentIDs: ["wine-11.22-macgacha-1.1", "dxmt-0.80"]))
    #expect(!MetalFXUpscaling.wineFitsAnyRatio(componentIDs: ["wine-11.22-macgacha-1.0", "d3dmetal-4.0b3"]))
    let value = try resolveUpscaled("genshin", display: laptop, scale: 76, wineFitsAnyRatio: true)
    #expect(value.metalFXUpscale?.step == MetalFXUpscaling.Step(percent: 76, width: 2294, height: 1490))
    #expect(Array(value.arguments.suffix(4)) == ["-screen-width", "2294", "-screen-height", "1490"])
}

@Test func metalFXAboveHalfGoesFullScreenAtAnEmulatedMode() throws {
    let value = try resolveUpscaled("genshin", display: fourK, scale: 75)
    #expect(value.metalFXUpscale?.step == MetalFXUpscaling.Step(percent: 75, width: 2880, height: 1620))
    #expect(Array(value.arguments.suffix(10)) == ["-monitor", "1", "-screen-fullscreen", "1",
        "-window-mode", "exclusive", "-screen-width", "2880", "-screen-height", "1620"])
    #expect(!value.arguments.contains("-popupwindow"))
    #expect(value.environment["DXMT_CONFIG"]?.contains("d3d11.metalSpatialUpscaleFactor=1.3334") == true)
    // Wine sizes the window in pixels and only pretends to change the mode.
    #expect(value.preparation.retina)
    #expect(value.preparation.emulateModeset == true)
}

@Test func metalFXFallsBackToHalfWithoutAStep() throws {
    let value = try resolveUpscaled("genshin", display: retinaScreen, scale: 75)
    #expect(value.metalFXUpscale == MetalFXUpscaling.Plan(display: retinaScreen, step: nil))
    #expect(value.arguments.contains("-popupwindow"))
    #expect(value.preparation.emulateModeset == false)
    // Only Genshin on DXMT touches the setting.
    #expect(try resolveUpscaled("genshin", backend: .d3dmetal).preparation.emulateModeset == nil)
    #expect(try resolveUpscaled("starrail").preparation.emulateModeset == nil)
}

@Test(arguments: ["genshin", "starrail", "zzz"], [RuntimeBackend.dxmt, .d3dmetal]) func patchesOffIsDirectLaunch(game: String, backend: RuntimeBackend) throws {
    var settings = LaunchSettings.defaults(for: game); settings.compatibilityPatches = false; settings.backend = backend; settings.frameLimit = 30
    let value = try resolve(game, settings: settings, components: [:])
    let exe = ["genshin": "GenshinImpact.exe", "starrail": "StarRail.exe", "zzz": "ZenlessZoneZero.exe"][game]!
    #expect(value.arguments == [WinePath.windowsPath(for: installRoot.appendingPathComponent(exe))]
        + (game == "zzz" && backend == .d3dmetal ? ["-use-d3d12"] : []))
    #expect(value.hidden.isEmpty && value.copyIfPresent.isEmpty && value.blockedHosts.isEmpty)
    #expect(value.environment["WINE_ENABLE_TIMEOUT_FIX"] == nil)
    #expect(value.requiredComponents.isEmpty && value.preparation.steamShim == nil)
    if backend == .d3dmetal { #expect(value.environment["D3DM_MAX_FPS"] == "30") }
    else { #expect(value.environment["DXMT_CONFIG"]?.contains("d3d11.preferredMaxFrameRate=30") == true) }
}

@Test(arguments: [RuntimeBackend.dxmt, .d3dmetal]) func environmentIsAllowlistedAndBackendExclusive(backend: RuntimeBackend) throws {
    let base = ["HOME": "/Users/x", "USER": "x", "LOGNAME": "x", "TMPDIR": "/tmp/private", "LANG": "en_US.UTF-8", "LC_ALL": "C", "LC_TIME": "ja_JP",
        "PATH": "/untrusted", "HTTP_PROXY": "bad", "HTTPS_PROXY": "bad", "http_proxy": "bad", "https_proxy": "bad",
        "ALL_PROXY": "bad", "all_proxy": "bad", "NO_PROXY": "*", "no_proxy": "*", "D3DM_EVIL": "bad", "D3DM_MAX_FPS": "999",
        "DXMT_EVIL": "bad", "DXMT_CONFIG": "bad", "DXMT_ENABLE_NVEXT": "bad", "WINEPREFIX": "bad", "WINEDEBUG": "bad", "WINEEVIL": "bad",
        "WINEMSYNC": "bad", "WINEESYNC": "bad", "WINEDLLOVERRIDES": "bad", "GST_PLUGIN_FEATURE_RANK": "bad", "SECRET": "bad"]
    var settings = LaunchSettings.defaults(for: "genshin"); settings.backend = backend
    let value = try resolve("genshin", settings: settings, base: base)
    let clean = try resolve("genshin", settings: settings)
    var expected = clean.environment
    for key in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_TIME"] { expected[key] = base[key] }
    #expect(value.environment == expected)
    #expect(!value.environment.values.contains("bad"))
    if backend == .d3dmetal { #expect(!value.environment.keys.contains { $0.hasPrefix("DXMT_") }) }
    else { #expect(!value.environment.keys.contains { $0.hasPrefix("D3DM_") }) }
}

@Test(arguments: ["genshin", "starrail", "zzz"]) func missingRequiredComponentThrows(game: String) throws {
    let kind = game == "starrail" ? "jadeite" : "steamShim"
    #expect(throws: LauncherError.io("Missing required component: \(kind)")) { try resolve(game, components: [:]) }
}

@Test(arguments: [0, -1, 59, 144]) func invalidFrameLimitThrows(limit: Int) throws {
    var settings = LaunchSettings.defaults(for: "genshin"); settings.frameLimit = limit
    #expect(throws: LauncherError.io("Frame limit must be Off, 30, 60, 90 or 120")) { try resolve("genshin", settings: settings) }
}

@Test func unknownGameThrows() throws {
    #expect(Recipes.recipe(for: "unknown") == nil)
    let recipe = LaunchRecipe(game: "unknown", recipeVersion: 1, verifiedBuilds: [], executable: try SafeRelativePath("game.exe"),
        wrapper: .none, blockedHosts: [], hidden: [], copyIfPresent: [], timeoutFix: false, supportsDirectX12: false)
    #expect(throws: LauncherError.io("Unknown launch game: unknown")) {
        try LaunchResolver.resolve(recipe: recipe, settings: .defaults(for: "unknown"), installRoot: installRoot,
            prefix: prefix, wineBinary: wine, proxyPort: 1, componentRoots: [:], baseEnvironment: [:])
    }
}

@Test func recipeVersionsAndVerifiedBuildsMatchSpec() throws {
    #expect(try #require(Recipes.recipe(for: "genshin")).verifiedBuilds == ["7.1.0"])
    #expect(try #require(Recipes.recipe(for: "starrail")).verifiedBuilds == ["4.6.0"])
    #expect(try #require(Recipes.recipe(for: "zzz")).verifiedBuilds == ["3.3.0"])
    for game in ["genshin", "starrail", "zzz"] { #expect(try #require(Recipes.recipe(for: game)).recipeVersion == 1) }
}

@Test func d3dmetalFrameLimitOffOmitsVariable() throws {
    var settings = LaunchSettings.defaults(for: "genshin"); settings.frameLimit = nil
    #expect(try resolve("genshin", settings: settings).environment["D3DM_MAX_FPS"] == nil)
}

@Test func gameModeUsesMirroredWrapperLoaderAndServerOnlyWhenEnabled() throws {
    let root = URL(fileURLWithPath: "/Runtimes/GameMode/bundle/MacGacha Game.app/Contents")
    let helper = GameModeRuntime(game: GameDefinition.find("starrail")!, root: root, wineBinary: root.appendingPathComponent("MacOS/wine-wrapper"), wineserver: root.appendingPathComponent("bin/wineserver"))
    let recipe = try #require(Recipes.recipe(for: "starrail"))
    for enabled in [true, false] {
        let result = try LaunchResolver.resolve(recipe: recipe, settings: .defaults(for: "starrail"), installRoot: installRoot,
            prefix: prefix, wineBinary: wine, proxyPort: 1, componentRoots: roots, baseEnvironment: ["WINELOADER": "/inherited/bad"],
            gameModeRuntime: helper, gameModeEnabled: enabled)
        #expect(result.executable == (enabled ? helper.wineBinary : wine))
        #expect(result.environment["WINELOADER"] == (enabled ? helper.loader.path : nil))
        #expect(result.environment["WINESERVER"] == (enabled ? helper.wineserver.path : nil))
        #expect(result.arguments == [WinePath.windowsPath(for: roots[.jadeite]!.appendingPathComponent("jadeite.exe")),
            WinePath.windowsPath(for: installRoot.appendingPathComponent("StarRail.exe"))])
    }
    #expect(try resolve("starrail").environment["WINELOADER"] == nil)
}

@Test(arguments: [false, true])
func starRailUnlockRequestsOneTwenty(patches: Bool) throws {
    let game = "starrail"
    var settings = LaunchSettings.defaults(for: game); settings.unlockFPS = true; settings.compatibilityPatches = patches
    let value = try resolve(game, settings: settings)
    #expect(value.preparation.starRailFrameRate == .unlock120)
    #expect(value.preparation.starRailRegion == GameDefinition.find(game)?.region)
}
@Test func starRailOffRequestsRestore() throws {
    let game = "starrail"
    #expect(try resolve(game).preparation.starRailFrameRate == .restore)
    var settings = LaunchSettings.defaults(for: game); settings.unlockFPS = true; settings.unlockTarget = 90
    #expect(throws: LauncherError.self) { try resolve(game, settings: settings) }
}
@Test(arguments: [false, true], [RuntimeBackend.d3dmetal, .dxmt])
func chinaStarRailPreparesFrameRateWithItsOwnKey(unlock: Bool, backend: RuntimeBackend) throws {
    var settings = LaunchSettings.defaults(for: "starrail-cn"); settings.unlockFPS = unlock; settings.backend = backend
    let preparation = try resolve("starrail-cn", settings: settings).preparation
    #expect(preparation.starRailFrameRate == (unlock ? .unlock120 : .restore))
    #expect(preparation.starRailRegion == .mainlandChina)
    #expect(try resolve("starrail").preparation.starRailRegion == .global)
}
@Test(arguments: [("starrail", true), ("starrail-cn", true), ("genshin", false), ("genshin-cn", false),
    ("zzz", false), ("zzz-cn", false), ("unknown", false)])
func starRailUnlockEligibilityCoversBothEditions(game: String, offered: Bool) {
    #expect(LaunchResolver.offersStarRailUnlock(game) == offered)
}
@Test(arguments: ["genshin", "genshin-cn", "zzz", "zzz-cn"], [false, true])
func genshinAndZZZNeverTouchStarRailValue(game: String, unlock: Bool) throws {
    var settings = LaunchSettings.defaults(for: game); settings.unlockFPS = unlock
    #expect(try resolve(game, settings: settings).preparation.starRailFrameRate == nil)
}
@Test(arguments: [RuntimeBackend.d3dmetal, .dxmt]) func ninetyFrameLimitReachesBackend(backend: RuntimeBackend) throws {
    var settings = LaunchSettings.defaults(for: "starrail"); settings.backend = backend; settings.frameLimit = 90
    let value = try resolve("starrail", settings: settings)
    if backend == .d3dmetal { #expect(value.environment["D3DM_MAX_FPS"] == "90") }
    else { #expect(value.environment["DXMT_CONFIG"]?.contains("d3d11.preferredMaxFrameRate=90") == true) }
}

@Test(arguments: ["genshin", "zzz", "starrail", "genshin-cn", "zzz-cn", "starrail-cn"], [RuntimeBackend.d3dmetal, .dxmt])
func windows11ProfileIsScopedAndIndependentOfPatches(game: String, backend: RuntimeBackend) throws {
    for patches in [false, true] {
        var settings = LaunchSettings.defaults(for: game)
        settings.backend = backend
        settings.compatibilityPatches = patches
        var components = roots
        components[.crypt32Fix] = URL(fileURLWithPath: "/Components/crypt32")
        let value = try resolve(game, settings: settings, components: components)
        #expect(value.preparation.windowsVersion == (["genshin", "zzz", "genshin-cn", "zzz-cn"].contains(game) ? .win11 : nil))
    }
}
