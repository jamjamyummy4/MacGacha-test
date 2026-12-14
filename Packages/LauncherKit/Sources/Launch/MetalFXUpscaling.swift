// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

/// DXMT's MetalFX spatial upscaler (`DXMT_METALFX_SPATIAL_SWAPCHAIN=1`).
///
/// DXMT multiplies the window layer's own scale by its factor and makes the
/// output that many times the swap chain's size. So that the output is
/// exactly the screen's pixels, a launch with it:
/// - turns Wine's Retina mode off (with it on, the layer is already 2x and the
///   output would be 4x, rendered at full resolution);
/// - sets the factor to the display's pixels per point;
/// - starts the game as a borderless window the size of the display in points
///   (`-screen-fullscreen 0 -popupwindow -screen-width W -screen-height H`).
///   Exclusive full screen asks Wine to switch the real display to the
///   game's resolution, which shows the half-size picture stretched.
///
/// Genshin only for now: it has no DLSS (Star Rail's DLSS already goes to
/// MetalFX through DXMT's NVEXT), and its Unity accepts these options.
public enum MetalFXUpscaling {
    public static func applies(to game: String) -> Bool { GameDefinition.find(game)?.family == .genshin }

    /// The display it would upscale to, or nil when the launch can't use it:
    /// off, not DXMT, another game, an unknown display size, or a screen
    /// without more pixels than points.
    public static func target(settings: LaunchSettings, game: String, display: DisplayPointSize?) -> DisplayPointSize? {
        guard settings.metalFXUpscaling, settings.backend == .dxmt, applies(to: game),
              let display, display.scale >= 1.25, display.width >= 320, display.height >= 200 else { return nil }
        return display
    }

    /// DXMT reads factors from 1 to 2.
    static func factor(_ display: DisplayPointSize) -> String {
        let factor = min(2, max(1, (display.scale * 100).rounded() / 100))
        return String(format: "%.2f", factor)
    }

    static func arguments(_ display: DisplayPointSize) -> [String] {
        ["-screen-fullscreen", "0", "-popupwindow",
         "-screen-width", String(display.width), "-screen-height", String(display.height)]
    }
}
