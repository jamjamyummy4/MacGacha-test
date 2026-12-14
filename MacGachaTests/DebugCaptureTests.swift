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
            "-MacGachaDebugExpand", "YES", "-MacGachaDebugColorScheme", "Dark",
            "-MacGachaDebugSnapshot", "/tmp/ui/shot", "-MacGachaDebugSnapshotFull", "true",
            "-MacGachaDebugDumpText", "1"])
        #expect(options.game == "genshin")
        #expect(options.panel == "xxmi")
        #expect(options.modCheckPages == [.missing, .warnings])
        #expect(options.expand && options.full && options.dumpText && !options.help)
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

    @Test func overlappingScrollStepsAreMergedOnce() {
        var lines = ["heading: A", "text: one", "text: two"]
        DebugCapture.merge(&lines, ["text: one", "text: two", "text: three"])
        #expect(lines == ["heading: A", "text: one", "text: two", "text: three"])
        DebugCapture.merge(&lines, ["text: four"])
        #expect(lines.last == "text: four")
        #expect(lines.count == 5)
    }
}
#endif
