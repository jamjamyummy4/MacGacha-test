// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// DXMT's MetalFX spatial upscaler (`DXMT_METALFX_SPATIAL_SWAPCHAIN=1`).
///
/// DXMT makes its output `d3d11.metalSpatialUpscaleFactor` times the swap
/// chain's size, and the window's layer shows that output stretched to the
/// window. Two ways to have the game draw below the screen's resolution:
///
/// - Half resolution (the default): Wine's Retina mode off, so Wine sizes
///   windows in points; the game runs in a borderless window the size of the
///   display in points (`-screen-fullscreen 0 -popupwindow -screen-width W
///   -screen-height H`) and the factor is the display's pixels per point.
///   Exclusive full screen would switch the real display mode.
/// - A larger step (`Step`): Wine's Retina mode on and Wine's emulated mode
///   changes on (`EmulateModeset`, in the prefix's `X11 Driver` key, which
///   win32u reads for every driver). The game goes exclusive full screen
///   (`-window-mode exclusive`; its default borderless full screen never
///   changes the mode, so it would draw at the screen's full size) at one of the
///   sizes Wine then offers; Wine changes no real mode and maps the window to
///   the whole display, so the swap chain is the step's size while the window
///   fills the screen, and the factor brings the output to the screen's pixels.
///   Wine offers its own list of common sizes plus the display's mode sizes
///   (`get_screen_sizes` in win32u), so the steps differ by display. Only
///   sizes with the display's shape are offered: another shape would leave
///   bars beside the picture. Sizes whose ratio to the display's size Wine
///   can't hold (`wineCanEmulate`) are left out too: Wine aborts at them.
///
/// Genshin only for now: it has no DLSS (Star Rail's DLSS already goes to
/// MetalFX through DXMT's NVEXT), and its Unity accepts these options.
public enum MetalFXUpscaling {
    public static func applies(to game: String) -> Bool { GameDefinition.find(game)?.family == .genshin }

    /// A size the game can draw at in an emulated full-screen mode.
    public struct Step: Sendable, Equatable, Hashable {
        /// The step's width as a share of the display's width in pixels.
        public let percent: Int
        /// The game's resolution, in the display's orientation.
        public let width: Int
        public let height: Int
        public init(percent: Int, width: Int, height: Int) { self.percent = percent; self.width = width; self.height = height }
    }

    /// How one launch upscales.
    public struct Plan: Sendable, Equatable {
        public let display: DisplayPointSize
        /// nil: half resolution in a borderless window.
        public let step: Step?
        public init(display: DisplayPointSize, step: Step?) { self.display = display; self.step = step }
    }

    /// The saved render scale that means half resolution.
    public static let halfPercent = 50
    public static let percentRange = 50...95

    /// The plan for a launch, or nil when it can't use the upscaler: off, not
    /// DXMT, another game, an unknown display size, or a screen without more
    /// pixels than points. A saved scale with no matching step on this
    /// display uses the nearest one, or half resolution.
    public static func target(settings: LaunchSettings, game: String, display: DisplayPointSize?,
        wineFitsAnyRatio: Bool = false) -> Plan? {
        guard settings.metalFXUpscaling, settings.backend == .dxmt, applies(to: game),
              let display, display.scale >= 1.25, display.width >= 320, display.height >= 200 else { return nil }
        return Plan(display: display, step: step(nearest: settings.metalFXRenderScale,
            in: steps(for: display, wineFitsAnyRatio: wineFitsAnyRatio)))
    }

    /// The step closest to `percent` (the larger one on a tie), or nil for half resolution.
    public static func step(nearest percent: Int, in steps: [Step]) -> Step? {
        guard percent > halfPercent + 2 else { return nil }
        return steps.min { a, b in
            let da = abs(a.percent - percent), db = abs(b.percent - percent)
            return da != db ? da < db : a.percent > b.percent
        }
    }

    /// The sizes above half resolution that Wine offers for `display` with its
    /// shape and can switch to, one per percent, smallest first. A Wine with
    /// the `make_ratio` fix (`wineFitsAnyRatio`) can switch to every size.
    public static func steps(for display: DisplayPointSize, wineFitsAnyRatio: Bool = false) -> [Step] {
        guard display.scale >= 1.25 else { return [] }
        let pixelWidth = Int((Double(display.width) * display.scale).rounded())
        let pixelHeight = Int((Double(display.height) * display.scale).rounded())
        let long = max(pixelWidth, pixelHeight), short = min(pixelWidth, pixelHeight)
        guard short >= 400 else { return [] }
        let portrait = pixelHeight > pixelWidth
        let shape = Double(long) / Double(short)
        var steps: [Step] = []
        let sizes = wineSizes + display.modes.map { DisplayModeSize(width: max($0.width, $0.height), height: min($0.width, $0.height)) }
        for size in sizes where size.width < long && size.height < short && size.height > 0 {
            guard abs(Double(size.width) / Double(size.height) - shape) / shape <= 0.006 else { continue }
            let percent = Int((Double(size.width) * 100 / Double(long)).rounded())
            guard percent > halfPercent + 2, percent <= percentRange.upperBound else { continue }
            let step = Step(percent: percent, width: portrait ? size.height : size.width, height: portrait ? size.width : size.height)
            guard wineFitsAnyRatio || wineCanEmulate(step, displayWidth: pixelWidth, displayHeight: pixelHeight) else { continue }
            if let index = steps.firstIndex(where: { $0.percent == percent }) {
                if steps[index].width * steps[index].height < step.width * step.height { steps[index] = step }
            } else {
                steps.append(step)
            }
        }
        return steps.sorted { $0.percent < $1.percent }
    }

    /// Wine components built from the 11.22 compatibility delta whose
    /// `make_ratio` returns the closest 16-bit fraction instead of asserting
    /// (compat/wine/README.md). Earlier MacGacha Wines abort on the sizes
    /// `wineCanEmulate` leaves out. `wine-11.22-macgacha-1.2` is the first
    /// build with the fix; add later IDs here when they are published.
    public static let ratioSafeWineComponentIDs: Set<String> = ["wine-11.22-macgacha-1.2"]

    /// Whether a bundle with these components runs a Wine that can switch to any size.
    public static func wineFitsAnyRatio(componentIDs: some Sequence<String>) -> Bool {
        componentIDs.contains { ratioSafeWineComponentIDs.contains($0) }
    }

    /// The prefix's DPI as win32u sees it: `LogPixels` from wine.inf (96).
    /// MacGacha never changes it, and Wine's Mac driver passes the system DPI
    /// to each display source without changing it for Retina mode.
    public static let wineDPI = 96

    /// Whether Wine survives an emulated switch to `step`. With an emulated
    /// mode, `monitor_get_dpi` (dlls/win32u/sysparams.c) scales the DPI by the
    /// real size over the mode's size on each axis, and `make_ratio` asserts
    /// that the reduced fraction `dpi × real / mode` has both parts below
    /// 65536. A failed assertion aborts the game as soon as DXMT sets the
    /// mode (seen on a 3024x1964 display at 2294x1490). The arithmetic is
    /// Wine's: unsigned 32-bit products, which these sizes can't overflow.
    public static func wineCanEmulate(_ step: Step, displayWidth: Int, displayHeight: Int, dpi: Int = wineDPI) -> Bool {
        func fits(real: Int, mode: Int) -> Bool {
            let numerator = dpi * real
            var a = numerator, b = mode
            while b != 0 { (a, b) = (b, a % b) }
            return a > 0 && numerator / a < 65536 && mode / a < 65536
        }
        return fits(real: displayWidth, mode: step.width) && fits(real: displayHeight, mode: step.height)
    }

    /// Wine 11's `default_sizes` in `get_screen_sizes` (dlls/win32u/sysparams.c).
    static let wineSizes: [DisplayModeSize] = ([
        (640, 480), (800, 600), (1024, 768), (1152, 864), (1280, 960), (1600, 1200),
        (960, 540), (1280, 720), (1600, 900), (1920, 1080), (2560, 1440), (2880, 1620), (3200, 1800),
        (1440, 900), (1680, 1050), (1920, 1200), (2560, 1600),
        (1440, 960), (1920, 1280),
        (2560, 1080), (1920, 800), (3840, 1600), (1280, 1024), (1280, 768),
    ] as [(Int, Int)]).map { DisplayModeSize(width: $0.0, height: $0.1) }

    /// DXMT reads factors from 1 to 2. A step's factor is rounded up so the
    /// output isn't a pixel short of the screen.
    static func factor(_ plan: Plan) -> String {
        guard let step = plan.step else {
            let factor = min(2, max(1, (plan.display.scale * 100).rounded() / 100))
            return String(format: "%.2f", factor)
        }
        let pixels = Double(max(plan.display.width, plan.display.height)) * plan.display.scale
        let factor = min(2, max(1, (pixels.rounded() / Double(max(step.width, step.height)) * 10_000).rounded(.up) / 10_000))
        return String(format: "%.4f", factor)
    }

    static func arguments(_ plan: Plan) -> [String] {
        guard let step = plan.step else {
            return ["-screen-fullscreen", "0", "-popupwindow",
                "-screen-width", String(plan.display.width), "-screen-height", String(plan.display.height)]
        }
        // Exclusive full screen: Genshin's default full screen is a borderless
        // window the size of the desktop, which never asks Wine for a mode,
        // so the game would draw at the screen's full size. Exclusive makes
        // DXMT call ChangeDisplaySettingsEx, which Wine only pretends to do.
        return ["-screen-fullscreen", "1", "-window-mode", "exclusive",
            "-screen-width", String(step.width), "-screen-height", String(step.height)]
    }

    /// For the session log.
    static func summary(_ plan: Plan) -> String {
        let size = plan.step.map { "\($0.width)x\($0.height)" } ?? "\(plan.display.width)x\(plan.display.height)"
        return "\(plan.step.map { "\($0.percent)%" } ?? "half") \(size) x\(factor(plan))"
    }
}
