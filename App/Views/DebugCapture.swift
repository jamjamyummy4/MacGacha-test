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
    /// Open the XXMI panel's Restore Saved Mod Settings list and capture it,
    /// without restoring anything (`-MacGachaDebugRestoreMenu YES`).
    var restoreMenu = false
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
        options.restoreMenu = flag("MacGachaDebugRestoreMenu")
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
        snapshotPath != nil && (full || dumpText || restoreMenu || !modCheckPages.isEmpty)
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
          -MacGachaDebugRestoreMenu YES      also open the XXMI panel's Restore Saved Mod Settings list
                                             (captured as <prefix>-xxmi-restore; nothing is restored)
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

        For agents: read the .txt files first; they hold everything each screen says. Open the
        PNGs only to judge looks (borders, wrapping, colors, alignment).

        Text lines are "role: text" (text, heading, button, toggle, popup, ...). Lines before
        "== scrolled content" are the fixed parts of the window (title bar, toolbar, sidebar);
        lines after it are the scrolling content, top to bottom, each once. In In-Game Warnings
        a repeat count reads "Shown N times" (drawn as ×N on the right of the first line).

        Captures are read-only: they never save settings, change mods, write d3dx_user.ini or touch
        launch sessions. They run the real Mod Check on the user's library and latest 3DMigoto log.
        The selected game is put back before quitting; lastBackgroundID.<game> advances as on any
        start. "active": false in the manifest means macOS kept the app in the background, so
        selected rows are drawn in their inactive style. Don't run a capture while a game is running.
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
    /// XXMIPanel shows its Restore Saved Mod Settings list while this is true.
    var openRestoreMenu = false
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
        /// False when any screen was captured with the app in the background.
        var active = true
        var screens: [Screen] = []
    }

    struct Screen: Codable {
        var name: String
        var files: [File] = []
        var text: String?
        /// True when the screen could not be captured whole.
        var clipped = false
        /// False when the app was in the background (inactive selection colors).
        var active = true
        /// Points at the top of later scroll steps copied from the first (title bar, toolbar).
        var titleBand: Double?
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

    /// Captures the requested screens, writes the manifest and quits.
    func start(game: String) {
        guard let prefix = options.snapshotPath, !started else { return }
        started = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            var manifest = Manifest(game: game, colorScheme: options.colorScheme ?? "system",
                languages: Locale.preferredLanguages)
            if options.panel == "xxmi" || !options.modCheckPages.isEmpty || options.restoreMenu {
                manifest.screens.append(await capture(name: "xxmi-\(game)", prefix: prefix))
            }
            if options.restoreMenu {
                manifest.screens.append(await captureRestoreMenu(prefix: prefix))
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
            manifest.active = manifest.screens.allSatisfy(\.active)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(manifest) {
                try? data.write(to: URL(fileURLWithPath: prefix + "-manifest.json"))
            }
            restoreSelection()
            await Self.quit()
        }
    }

    /// Opens the Restore Saved Mod Settings list (a popover, so its own
    /// window), captures it and closes it again. Nothing is clicked.
    private func captureRestoreMenu(prefix: String) async -> Screen {
        var screen = Screen(name: "xxmi-restore")
        // The button is in the last section; bring it into view so the popover has an anchor.
        if let window = Self.frontWindow(), let scrollView = Self.mainScrollView(in: window.contentView ?? NSView()),
            let document = scrollView.documentView {
            document.scroll(NSPoint(x: 0, y: document.isFlipped ? document.bounds.height : 0))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        try? await Task.sleep(for: .milliseconds(500))
        openRestoreMenu = true
        try? await Task.sleep(for: .seconds(1))
        let popover = NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
        if let popover, let view = popover.contentView?.superview ?? popover.contentView {
            let base = prefix + "-" + screen.name
            if let shot = Self.snapshot(view, to: base + ".png", topBand: nil) { screen.files.append(shot.file) }
            let lines = options.dumpText ? Self.texts(in: popover, scrollView: nil).map(\.line) : []
            screen.text = writeText(name: screen.name, fixed: lines, scrolled: [], base: base)
        } else {
            screen.clipped = true
            screen.note = "the Restore Saved Mod Settings list did not open"
        }
        openRestoreMenu = false
        try? await Task.sleep(for: .milliseconds(500))
        return screen
    }

    /// An open sheet (Mod Check) keeps `terminate` from completing, so close
    /// sheets first. If the app still hasn't quit, exit: a capture saves nothing.
    private static func quit() async {
        for window in NSApp.windows {
            while let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
        try? await Task.sleep(for: .seconds(10))
        UserDefaults.standard.synchronize()
        exit(EXIT_SUCCESS)
    }

    /// Brings the app forward so selections draw in their active colors.
    private static func activate(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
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

    /// The largest scroll view in the window whose content is taller than it,
    /// or else the largest one (a page that fits without scrolling).
    private static func mainScrollView(in view: NSView) -> NSScrollView? {
        var best: (view: NSScrollView, overflows: Bool, area: CGFloat)?
        var stack = [view]
        while let next = stack.popLast() {
            if let scroll = next as? NSScrollView, let document = scroll.documentView, !scroll.isHidden {
                let overflows = document.bounds.height > scroll.contentView.bounds.height + 1
                let area = scroll.bounds.width * scroll.bounds.height
                let better = best.map { overflows != $0.overflows ? overflows : area > $0.area } ?? true
                if better {
                    best = (scroll, overflows, area)
                }
            }
            stack.append(contentsOf: next.subviews)
        }
        return best?.view
    }

    private func capture(name: String, prefix: String) async -> Screen {
        var screen = Screen(name: name)
        guard let window = Self.frontWindow(), let frameView = window.contentView?.superview ?? window.contentView else {
            screen.clipped = true
            screen.note = "no window to capture"
            return screen
        }
        Self.activate(window)
        let base = prefix + "-" + name
        let scrollView = Self.mainScrollView(in: window.contentView ?? NSView())
        let document = scrollView?.documentView
        let clip = scrollView?.contentView
        let insets = clip?.contentInsets ?? NSEdgeInsets()
        /// How far the content can scroll, counting the insets under the title bar and toolbar.
        func range() -> CGFloat {
            guard let document, let clip else { return 0 }
            return max(0, document.bounds.height + insets.top + insets.bottom - clip.bounds.height)
        }
        /// Scrolls to `offset` points below the very top of the content; returns where it ended up.
        func move(to offset: CGFloat) -> CGFloat {
            guard let scrollView, let document, let clip else { return 0 }
            let clamped = min(max(0, offset), range())
            let y = document.isFlipped ? clamped - insets.top : range() - clamped - insets.bottom
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            scrollView.reflectScrolledClipView(clip)
            return clamped
        }
        /// Window area above the scrolled content, in points: everything above
        /// the clip view plus its top inset (the title bar and toolbar it scrolls under).
        func topBand() -> CGFloat {
            guard let clip else { return 0 }
            let clipFrame = frameView.convert(clip.bounds, from: clip)
            let clipTop = frameView.isFlipped ? frameView.bounds.height - clipFrame.minY : clipFrame.maxY
            return min(frameView.bounds.height, max(0, frameView.bounds.height - clipTop + insets.top))
        }
        var offset = move(to: 0)
        var fixed: [String] = []
        var scrolled = ScrolledText()
        var firstImage: CGImage?
        var step = 1
        while true {
            try? await Task.sleep(for: .milliseconds(450))
            if step == 1 {
                screen.active = NSApp.isActive
                if options.full, scrollView != nil { screen.titleBand = Double(topBand()) }
            }
            // Captures don't draw the title bar's blur, so content scrolled under it would show
            // sharply; later steps reuse the first step's band, where nothing is under it yet.
            let band = step == 1 ? nil : firstImage.map { (image: $0, points: topBand()) }
            if let shot = Self.snapshot(frameView, to: options.full ? "\(base)-\(step).png" : base + ".png", topBand: band) {
                screen.files.append(shot.file)
                if step == 1 { firstImage = shot.image }
            }
            if options.dumpText {
                let visible = document.flatMap { document in
                    clip.map { window.convertToScreen(document.convert($0.documentVisibleRect, to: nil)) }
                }
                for item in Self.texts(in: window, scrollView: scrollView) {
                    if item.inScroll, let document, let visible {
                        guard item.frame.intersects(visible) else { continue }
                        let topLeft = document.convert(
                            window.convertPoint(fromScreen: NSPoint(x: item.frame.minX, y: item.frame.maxY)), from: nil)
                        let y = document.isFlipped ? topLeft.y : document.bounds.height - topLeft.y
                        scrolled.add(item.line, x: topLeft.x, y: y)
                    } else if step == 1, !item.inScroll, item.frame.isEmpty || item.frame.intersects(window.frame),
                        !fixed.contains(item.line) {
                        fixed.append(item.line)
                    }
                }
            }
            guard options.full, offset < range() - 1 else { break }
            guard step < 40 else { screen.clipped = true; screen.note = "stopped after 40 scroll steps"; break }
            let visibleHeight = (clip?.bounds.height ?? 0) - insets.top - insets.bottom
            offset = move(to: offset + max(80, visibleHeight - 60))
            step += 1
        }
        _ = move(to: 0)
        screen.text = writeText(name: name, fixed: fixed, scrolled: scrolled.lines, base: base)
        return screen
    }

    /// Text gathered across scroll steps, keyed by where it sits in the content,
    /// so overlapping steps add each element once, in reading order.
    struct ScrolledText {
        private var items: [(line: String, x: CGFloat, y: CGFloat, order: Int)] = []

        mutating func add(_ line: String, x: CGFloat, y: CGFloat) {
            guard !items.contains(where: { $0.line == line && abs($0.x - x) < 4 && abs($0.y - y) < 4 }) else { return }
            items.append((line, x, y, items.count))
        }

        /// Top to bottom; elements whose tops are within 6 points form one line,
        /// kept in the order they were first seen (the accessibility order).
        var lines: [String] {
            let sorted = items.sorted { ($0.y, $0.order) < ($1.y, $1.order) }
            var result: [String] = []
            var row: [(line: String, order: Int)] = []
            var rowTop = -CGFloat.infinity
            for item in sorted {
                if item.y - rowTop > 6 {
                    result += row.sorted { $0.order < $1.order }.map(\.line)
                    row = []
                    rowTop = item.y
                }
                row.append((item.line, item.order))
            }
            return result + row.sorted { $0.order < $1.order }.map(\.line)
        }
    }

    /// Draws `view` to a PNG. `topBand` replaces the top `points` of the image
    /// with the same band of an earlier capture.
    private static func snapshot(_ view: NSView, to path: String, topBand: (image: CGImage, points: CGFloat)?)
        -> (file: File, image: CGImage)? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard var image = rep.cgImage else { return nil }
        if let topBand, topBand.points > 0, view.bounds.height > 0,
            topBand.image.width == image.width, topBand.image.height == image.height {
            let pixels = Int((topBand.points * CGFloat(image.height) / view.bounds.height).rounded())
            if pixels > 0, pixels < image.height,
                let band = topBand.image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: pixels)),
                let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                context.draw(band, in: CGRect(x: 0, y: image.height - pixels, width: image.width, height: pixels))
                if let composed = context.makeImage() { image = composed }
            }
        }
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
            (try? data.write(to: URL(fileURLWithPath: path))) != nil else { return nil }
        return (File(path: path, width: image.width, height: image.height), image)
    }

    private func writeText(name: String, fixed: [String], scrolled: [String], base: String) -> String? {
        guard options.dumpText else { return nil }
        let lines = ["# \(name)"] + fixed + ["== scrolled content"] + scrolled
        let path = base + ".txt"
        guard (try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: path))) != nil else {
            return nil
        }
        return path
    }

    // MARK: - Text

    struct TextItem {
        var line: String
        /// In screen coordinates.
        var frame: NSRect
        /// Inside the scroll view being captured.
        var inScroll: Bool
    }

    /// Every accessibility element with text, in tree order. Scroll bars are skipped.
    static func texts(in window: NSWindow, scrollView: NSScrollView?) -> [TextItem] {
        var items: [TextItem] = []
        var visited = Set<ObjectIdentifier>()
        let scrollFrame = scrollView.flatMap { view in view.window.map { $0.convertToScreen(view.convert(view.bounds, to: nil)) } }
        var matchedScroll = false
        func visit(_ object: NSObject, depth: Int, inScroll: Bool, parentLine: String? = nil) {
            guard depth < 80, visited.insert(ObjectIdentifier(object)).inserted else { return }
            let role = string(object, "accessibilityRole") ?? ""
            if role == "AXScrollBar" || role == "AXValueIndicator" { return }
            let frame = object.responds(to: NSSelectorFromString("accessibilityFrame"))
                ? (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero : .zero
            var inScroll = inScroll
            if !inScroll, let scrollView, let scrollFrame,
                object === scrollView || (role == "AXScrollArea" && Self.isClose(frame, scrollFrame)) {
                inScroll = true
                matchedScroll = true
            }
            var parts: [String] = []
            for key in ["accessibilityTitle", "accessibilityLabel", "accessibilityValue"] {
                if let text = string(object, key)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !text.isEmpty, !parts.contains(text) { parts.append(text) }
            }
            var line: String?
            if !parts.isEmpty, role != "AXWindow" {
                let text = parts.joined(separator: " | ").replacingOccurrences(of: "\u{200B}", with: "")
                line = "\(roleName(role)): \(text)"
            }
            // Selectable text repeats its label in a child element; keep one.
            if let line, line != parentLine {
                items.append(TextItem(line: line, frame: frame, inScroll: inScroll))
            }
            for key in ["accessibilityChildren", "accessibilityRows"] {
                guard object.responds(to: NSSelectorFromString(key)),
                    let children = object.value(forKey: key) as? [Any] else { continue }
                for child in children {
                    if let child = child as? NSObject {
                        visit(child, depth: depth + 1, inScroll: inScroll, parentLine: line ?? parentLine)
                    }
                }
            }
            if let table = object as? NSTableView { visitRows(of: table, depth: depth, inScroll: inScroll) }
        }
        /// Outlines and tables (the sidebar) don't always list their rows as
        /// accessibility children; their cell views do have the text.
        func visitRows(of table: NSTableView, depth: Int, inScroll: Bool) {
            for row in 0..<table.numberOfRows {
                for column in 0..<max(1, table.numberOfColumns) {
                    if let cell = table.view(atColumn: column, row: row, makeIfNecessary: false) {
                        visit(cell, depth: depth + 1, inScroll: inScroll)
                    }
                }
            }
        }
        visit(window, depth: 0, inScroll: false)
        var views: [NSView] = window.contentView.map { [$0] } ?? []
        while let view = views.popLast() {
            if let table = view as? NSTableView, !visited.contains(ObjectIdentifier(table)) {
                visited.insert(ObjectIdentifier(table))
                visitRows(of: table, depth: 1, inScroll: scrollView.map { table.isDescendant(of: $0) } ?? false)
            }
            views.append(contentsOf: view.subviews)
        }
        // If the scroll view wasn't found in the accessibility tree, fall back to geometry.
        if let scrollFrame, !matchedScroll {
            for index in items.indices where scrollFrame.contains(NSPoint(x: items[index].frame.midX, y: items[index].frame.midY)) {
                items[index].inScroll = true
            }
        }
        return items
    }

    private static func isClose(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) < 6 && abs(a.minY - b.minY) < 6 && abs(a.width - b.width) < 6 && abs(a.height - b.height) < 6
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
