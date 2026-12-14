// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
#if DEBUG
import AppKit
import SwiftUI

/// Automated UI review for testers and AI agents, in Debug builds only (none of
/// this exists in Release). Launch arguments open a screen, capture it whole
/// (scrolling step by step) with a text export of what it shows, write a
/// manifest and quit. `-MacGachaDebugHelp YES` prints the guide below;
/// `scripts/capture-ui.sh` runs the usual set.
///
/// Read-only: captures open screens and read what they show. They never save
/// settings, change mods or touch launch sessions; the selected game that
/// `-MacGachaDebugGame` sets is put back before quitting.
struct DebugCaptureOptions: Equatable, Sendable {
    /// Game to select (`-MacGachaDebugGame`).
    var game: String?
    /// Panel to open (`-MacGachaDebugPanel`), e.g. `xxmi`.
    var panel: String?
    /// Mod Check pages to open and capture, in order (`-MacGachaDebugModCheck <page>|all|a,b`).
    var modCheckPages: [ModCheckSheet.Page] = []
    /// Expand every disclosure group before capture (`-MacGachaDebugExpand YES`).
    var expand = false
    /// `light` or `dark` (`-MacGachaDebugColorScheme`); nil keeps the system's.
    var colorScheme: String?
    /// Output path prefix (`-MacGachaDebugSnapshot /dir/name`).
    var snapshotPath: String?
    /// Scroll through each screen and capture all of it (`-MacGachaDebugSnapshotFull YES`).
    var full = false
    /// Write the text each screen shows (`-MacGachaDebugDumpText YES`).
    var dumpText = false
    /// Print the guide and quit (`-MacGachaDebugHelp YES`).
    var help = false

    /// The arguments this Debug build was launched with.
    static let current = parse(ProcessInfo.processInfo.arguments)

    /// Reads `-Name value` pairs, as UserDefaults' argument domain does.
    static func parse(_ arguments: [String]) -> DebugCaptureOptions {
        func value(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: "-" + name), index + 1 < arguments.count else { return nil }
            let value = arguments[index + 1]
            return value.hasPrefix("-") ? nil : value
        }
        func flag(_ name: String) -> Bool {
            guard let text = value(name)?.lowercased() else { return false }
            return ["yes", "true", "1"].contains(text)
        }
        var options = DebugCaptureOptions()
        options.game = value("MacGachaDebugGame")
        options.panel = value("MacGachaDebugPanel")
        options.modCheckPages = value("MacGachaDebugModCheck").map(ModCheckSheet.Page.debugPages) ?? []
        options.expand = flag("MacGachaDebugExpand")
        options.colorScheme = value("MacGachaDebugColorScheme").map { $0.lowercased() }
            .flatMap { ["light", "dark"].contains($0) ? $0 : nil }
        options.snapshotPath = value("MacGachaDebugSnapshot")
        options.full = flag("MacGachaDebugSnapshotFull")
        options.dumpText = flag("MacGachaDebugDumpText")
        options.help = flag("MacGachaDebugHelp")
        return options
    }

    /// The capture driver runs (and quits afterwards) when a snapshot path is
    /// given with a full capture, a text export or Mod Check pages.
    var isAutomated: Bool {
        snapshotPath != nil && (full || dumpText || !modCheckPages.isEmpty)
    }

    static let guide = """
        MacGacha UI capture (Debug builds only)

        Run the Debug app's executable directly, for example:
          .build/xcode/Build/Products/Debug/MacGacha.app/Contents/MacOS/MacGacha \\
            -MacGachaDebugGame genshin -MacGachaDebugPanel xxmi -MacGachaDebugModCheck all \\
            -MacGachaDebugSnapshot /tmp/ui/shot -MacGachaDebugSnapshotFull YES -MacGachaDebugDumpText YES
        or use scripts/capture-ui.sh <game|all> <output-dir> (it quits and later reopens a running MacGacha).

        Arguments:
          -MacGachaDebugGame <id>            select a game: genshin, starrail, zzz, ...
          -MacGachaDebugPanel <name>         open a panel: xxmi, dependencies, storage, diagnostics
          -MacGachaDebugModCheck <pages>     open Mod Check (implies the xxmi panel) on a page, a comma list or all:
                                             \(ModCheckSheet.Page.allCases.map(\.debugName).joined(separator: ", "))
          -MacGachaDebugExpand YES           expand disclosure groups (e.g. "Other lines")
          -MacGachaDebugColorScheme <mode>   light or dark (not saved)
          -AppleLanguages "(de)"             app language for this run only (standard macOS argument)
          -MacGachaDebugSnapshot <prefix>    output path prefix; required for capture
          -MacGachaDebugSnapshotFull YES     scroll each screen and capture all of it
          -MacGachaDebugDumpText YES         also write the text each screen shows
          -MacGachaDebugHelp YES             print this guide and quit

        Output (with SnapshotFull, DumpText or ModCheck the app quits when done):
          <prefix>-xxmi-<game>-<n>.png        XXMI panel, top to bottom, one image per scroll step
          <prefix>-modcheck-<page>-<n>.png    each Mod Check page
          <prefix>-<screen>.txt               labels, values, headings and rows in display order
          <prefix>-manifest.json              every file, its screen, pixel size, and whether it was clipped

        Text lines are "role: text" (text, heading, button, toggle, popup, ...). In Mod Check,
        "×N" counts appear as their own text after the message. Lines under "== scrolled content"
        come from the scrolling part of the window; lines before it are fixed (title bar, sidebar).

        Captures are read-only: they never save settings, change mods, write d3dx_user.ini or touch
        launch sessions. They run the real Mod Check on the user's library and latest 3DMigoto log.
        Don't run a capture while a game is running with mods.
        """
}

extension ModCheckSheet.Page {
    /// The name used by `-MacGachaDebugModCheck` and in capture file names.
    var debugName: String {
        switch self {
        case .summary: "summary"
        case .duplicates: "duplicates"
        case .missing: "missing"
        case .empty: "empty"
        case .leftOut: "leftOut"
        case .slow: "slow"
        case .hidden: "hidden"
        case .warnings: "warnings"
        case .macGacha: "macgacha"
        }
    }

    /// `all`, one page name or a comma list (case-insensitive); unknown names are skipped.
    static func debugPages(_ text: String) -> [Self] {
        let names = text.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if names.contains("all") { return allCases }
        return names.compactMap { name in allCases.first { $0.debugName.lowercased() == name } }
    }
}

/// Drives a capture run and tells the views what to open.
@MainActor @Observable
final class DebugCapture {
    static let shared = DebugCapture()

    let options = DebugCaptureOptions.current
    /// XXMIPanel opens Mod Check when this turns true.
    var openModCheck: Bool
    /// The page Mod Check shows; set by the driver.
    var modCheckPage: ModCheckSheet.Page?
    /// Set by Mod Check once its first check has finished.
    var modCheckFinished = false
    @ObservationIgnored private var savedSelection: String??
    @ObservationIgnored private var started = false

    private init() {
        // Without a capture run, `-MacGachaDebugModCheck` simply opens the sheet.
        openModCheck = !options.modCheckPages.isEmpty && !options.isAutomated
        modCheckPage = options.modCheckPages.first
    }

    struct Manifest: Codable {
        var game: String?
        var colorScheme: String
        var languages: [String]
        var screens: [Screen] = []
    }

    struct Screen: Codable {
        var name: String
        var files: [File] = []
        var text: String?
        /// True when the screen could not be captured whole.
        var clipped = false
        var note: String?
    }

    struct File: Codable {
        var path: String
        var width: Int
        var height: Int
    }

    /// Call before the debug arguments change the selected game, so it can be put back.
    func rememberSelection() {
        guard savedSelection == nil, options.isAutomated, let domain = Bundle.main.bundleIdentifier else { return }
        savedSelection = .some(UserDefaults.standard.persistentDomain(forName: domain)?[AppModel.selectedGameKey] as? String)
    }

    static func applyColorScheme(_ options: DebugCaptureOptions) {
        switch options.colorScheme {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
    }

    static func printGuideAndQuit() {
        print(DebugCaptureOptions.guide)
        NSApp.terminate(nil)
    }

    /// Captures the requested screens, writes the manifest and quits.
    func start(game: String) {
        guard let prefix = options.snapshotPath, !started else { return }
        started = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            var manifest = Manifest(game: game, colorScheme: options.colorScheme ?? "system",
                languages: Locale.preferredLanguages)
            if options.panel == "xxmi" || !options.modCheckPages.isEmpty {
                manifest.screens.append(await capture(name: "xxmi-\(game)", prefix: prefix))
            }
            if !options.modCheckPages.isEmpty {
                openModCheck = true
                let ready = await waitUntil(seconds: 180) { self.modCheckFinished }
                try? await Task.sleep(for: .seconds(1))
                for page in options.modCheckPages {
                    modCheckPage = page
                    try? await Task.sleep(for: .milliseconds(900))
                    var screen = await capture(name: "modcheck-\(page.debugName)", prefix: prefix)
                    if !ready { screen.note = "Mod Check had not finished checking after 180 s" }
                    manifest.screens.append(screen)
                }
            }
            if manifest.screens.isEmpty {
                manifest.screens.append(await capture(name: options.panel ?? "main", prefix: prefix))
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(manifest) {
                try? data.write(to: URL(fileURLWithPath: prefix + "-manifest.json"))
            }
            restoreSelection()
            NSApp.terminate(nil)
        }
    }

    private func restoreSelection() {
        guard let saved = savedSelection else { return }
        if let value = saved {
            UserDefaults.standard.set(value, forKey: AppModel.selectedGameKey)
        } else {
            UserDefaults.standard.removeObject(forKey: AppModel.selectedGameKey)
        }
    }

    private func waitUntil(seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return true
    }

    // MARK: - Capture

    /// The frontmost window: the deepest sheet of the main window.
    private static func frontWindow() -> NSWindow? {
        var window = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.sheetParent == nil }
        while let sheet = window?.attachedSheet { window = sheet }
        return window
    }

    /// The largest scroll view in the window whose content is taller than it.
    private static func mainScrollView(in view: NSView) -> NSScrollView? {
        var best: NSScrollView?
        var bestArea: CGFloat = 0
        var stack = [view]
        while let next = stack.popLast() {
            if let scroll = next as? NSScrollView, let document = scroll.documentView, !scroll.isHidden {
                let area = scroll.bounds.width * scroll.bounds.height
                if document.bounds.height > scroll.contentView.bounds.height + 1, area > bestArea {
                    best = scroll
                    bestArea = area
                }
            }
            stack.append(contentsOf: next.subviews)
        }
        return best
    }

    private func capture(name: String, prefix: String) async -> Screen {
        var screen = Screen(name: name)
        guard let window = Self.frontWindow() else {
            screen.clipped = true
            screen.note = "no window to capture"
            return screen
        }
        let base = prefix + "-" + name
        var fixed: [String] = []
        var scrolled: [String] = []
        guard options.full, let scrollView = Self.mainScrollView(in: window.contentView ?? NSView()),
            let document = scrollView.documentView else {
            try? await Task.sleep(for: .milliseconds(400))
            if let file = Self.snapshot(window, to: base + ".png") { screen.files.append(file) }
            if options.dumpText { fixed = Self.texts(in: window).map(\.line) }
            screen.text = writeText(name: name, fixed: fixed, scrolled: [], base: base)
            return screen
        }
        let clip = scrollView.contentView
        func move(to offset: CGFloat) {
            let maximum = max(0, document.bounds.height - clip.bounds.height)
            let clamped = min(max(0, offset), maximum)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: document.isFlipped ? clamped : maximum - clamped))
            scrollView.reflectScrolledClipView(clip)
        }
        move(to: 0)
        var offset: CGFloat = 0
        var step = 1
        while true {
            try? await Task.sleep(for: .milliseconds(450))
            if let file = Self.snapshot(window, to: "\(base)-\(step).png") { screen.files.append(file) }
            if options.dumpText {
                let region = window.convertToScreen(scrollView.convert(scrollView.bounds, to: nil))
                let all = Self.texts(in: window)
                if step == 1 { fixed = all.filter { !region.contains($0.center) }.map(\.line) }
                Self.merge(&scrolled, all.filter { region.contains($0.center) }.map(\.line))
            }
            let visible = clip.bounds.height
            let maximum = max(0, document.bounds.height - visible)
            if offset >= maximum { break }
            guard step < 40 else { screen.clipped = true; screen.note = "stopped after 40 scroll steps"; break }
            offset += max(80, visible - 60)
            move(to: offset)
            step += 1
        }
        move(to: 0)
        screen.text = writeText(name: name, fixed: fixed, scrolled: scrolled, base: base)
        return screen
    }

    private static func snapshot(_ window: NSWindow, to path: String) -> File? {
        guard let view = window.contentView?.superview ?? window.contentView,
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]),
            (try? data.write(to: URL(fileURLWithPath: path))) != nil else { return nil }
        return File(path: path, width: rep.pixelsWide, height: rep.pixelsHigh)
    }

    private func writeText(name: String, fixed: [String], scrolled: [String], base: String) -> String? {
        guard options.dumpText else { return nil }
        var lines = ["# \(name)"] + fixed
        if !scrolled.isEmpty { lines += ["== scrolled content"] + scrolled }
        let path = base + ".txt"
        guard (try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: path))) != nil else {
            return nil
        }
        return path
    }

    /// Appends `next` to `lines`, skipping the part that repeats the end of
    /// `lines` (consecutive scroll steps overlap).
    nonisolated static func merge(_ lines: inout [String], _ next: [String]) {
        var overlap = min(lines.count, next.count)
        while overlap > 0, Array(lines.suffix(overlap)) != Array(next.prefix(overlap)) { overlap -= 1 }
        lines += next.dropFirst(overlap)
    }

    // MARK: - Text

    struct TextItem {
        var line: String
        var center: NSPoint
    }

    /// Every accessibility element with text, in tree order.
    static func texts(in window: NSWindow) -> [TextItem] {
        var items: [TextItem] = []
        var last = ""
        func visit(_ object: NSObject, depth: Int) {
            guard depth < 80 else { return }
            let role = string(object, "accessibilityRole") ?? ""
            var parts: [String] = []
            for key in ["accessibilityTitle", "accessibilityLabel", "accessibilityValue"] {
                if let text = string(object, key)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !text.isEmpty, !parts.contains(text) { parts.append(text) }
            }
            if !parts.isEmpty, role != "AXWindow" {
                let line = "\(roleName(role)): \(parts.joined(separator: " | "))"
                if line != last {
                    let frame = object.responds(to: NSSelectorFromString("accessibilityFrame"))
                        ? (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero : .zero
                    items.append(TextItem(line: line, center: NSPoint(x: frame.midX, y: frame.midY)))
                    last = line
                }
            }
            guard object.responds(to: NSSelectorFromString("accessibilityChildren")),
                let children = object.value(forKey: "accessibilityChildren") as? [Any] else { return }
            for child in children {
                if let child = child as? NSObject { visit(child, depth: depth + 1) }
            }
        }
        visit(window, depth: 0)
        return items
    }

    private static func string(_ object: NSObject, _ key: String) -> String? {
        guard object.responds(to: NSSelectorFromString(key)), let value = object.value(forKey: key) else { return nil }
        switch value {
        case let text as String: return text
        case let text as NSAttributedString: return text.string
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    private static func roleName(_ role: String) -> String {
        switch role {
        case "AXStaticText": "text"
        case "AXHeading": "heading"
        case "AXButton": "button"
        case "AXCheckBox": "toggle"
        case "AXPopUpButton", "AXMenuButton": "popup"
        case "AXRadioButton": "option"
        case "AXRow", "AXCell": "row"
        case "AXImage": "image"
        case "AXLink": "link"
        case "AXTextField": "field"
        case "AXGroup": "group"
        case "AXDisclosureTriangle": "disclosure"
        default: role.hasPrefix("AX") ? String(role.dropFirst(2)).lowercased() : role
        }
    }
}
#endif
