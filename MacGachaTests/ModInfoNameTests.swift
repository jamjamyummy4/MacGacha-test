// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Testing
@testable import MacGacha

@MainActor
struct ModInfoNameTests {
    @Test func variableNamesReadAsSentenceCaseWithAcronyms() {
        #expect(ModInfoSections.words("Frill_Leg", fallback: "") == "Frill leg")
        #expect(ModInfoSections.words("showUIButton", fallback: "") == "Show UI button")
        #expect(ModInfoSections.words("toggleLock", fallback: "") == "Toggle lock")
        #expect(ModInfoSections.words("gui_menu", fallback: "") == "GUI menu")
        #expect(ModInfoSections.words("hp_bar", fallback: "") == "HP bar")
        #expect(ModInfoSections.words("swapvar", fallback: "") == "Swapvar")
        #expect(ModInfoSections.words("__", fallback: "$__") == "$__")
    }
}
