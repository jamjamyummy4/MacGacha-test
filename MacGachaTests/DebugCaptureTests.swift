// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
#if DEBUG
import Foundation
import Testing
@testable import MacGacha

struct DebugCaptureTests {
    @Test func captureArgumentsAreParsed() {
        let options = DebugCaptureOptions.parse(["MacGacha", "-MacGachaDebugGame", "genshin",
            "-MacGachaDebugPanel", "xxmi", "-MacGachaDebugModCheck", "missing, Warnings,nonsense",
            "-MacGachaDebugExpand", "YES", "-MacGachaDebugRestoreMenu", "yes", "-MacGachaDebugColorScheme", "Dark",
            "-MacGachaDebugSnapshot", "/tmp/ui/shot", "-MacGachaDebugSnapshotFull", "true",
            "-MacGachaDebugDumpText", "1"])
        #expect(options.game == "genshin")
        #expect(options.panel == "xxmi")
        #expect(options.modCheckPages == [.missing, .warnings])
        #expect(options.expand && options.restoreMenu && options.full && options.dumpText && !options.help)
        #expect(options.colorScheme == "dark")
        #expect(options.snapshotPath == "/tmp/ui/shot")
        #expect(options.isAutomated)
    }

    @Test func plainSnapshotsAndMissingValuesStayManual() {
        let plain = DebugCaptureOptions.parse(["MacGacha", "-MacGachaDebugSnapshot", "/tmp/shot"])
        #expect(!plain.isAutomated)
        let missing = DebugCaptureOptions.parse(["MacGacha", "-MacGachaDebugSnapshot", "-MacGachaDebugExpand", "NO",
            "-MacGachaDebugColorScheme", "sepia"])
        #expect(missing.snapshotPath == nil)
        #expect(!missing.expand)
        #expect(missing.colorScheme == nil)
        #expect(DebugCaptureOptions.parse([]) == DebugCaptureOptions())
    }

    @Test func everyModCheckPageHasAUniqueName() {
        let names = ModCheckSheet.Page.allCases.map(\.debugName)
        #expect(names == ["summary", "duplicates", "missing", "empty", "leftOut", "slow", "hidden", "warnings", "macgacha"])
        #expect(ModCheckSheet.Page.debugPages("all") == ModCheckSheet.Page.allCases)
        #expect(ModCheckSheet.Page.debugPages("LEFTOUT,macgacha") == [.leftOut, .macGacha])
        #expect(DebugCaptureOptions.guide.contains("-MacGachaDebugModCheck"))
    }

    @Test func overlappingScrollStepsAddEachElementOnceInReadingOrder() {
        var text = DebugCapture.ScrolledText()
        // First step: a heading and an entry cut off at the bottom.
        text.add("heading: Conflicts", x: 0, y: 0)
        text.add("text: Mod A", x: 0, y: 40)
        text.add("group: Shown 2 times", x: 500, y: 41)
        text.add("text: first line", x: 0, y: 60)
        // Second step sees the same entry whole, a point off, then the next one.
        text.add("text: Mod A", x: 0, y: 40.5)
        text.add("text: first line", x: 0, y: 60)
        text.add("text: second line", x: 0, y: 78)
        text.add("text: Mod B", x: 0, y: 120)
        #expect(text.lines == ["heading: Conflicts", "text: Mod A", "group: Shown 2 times", "text: first line",
            "text: second line", "text: Mod B"])
    }
}
#endif
