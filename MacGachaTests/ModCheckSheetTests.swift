// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import Testing
@testable import MacGacha

struct ModCheckSheetTests {
    @Test func emptyBufferNamesFromMergedModsAreStillMeshData() {
        #expect(ModCheckSheet.isMeshBuffer("[ResourceFaruzanDressIB.0]"))
        #expect(ModCheckSheet.isMeshBuffer("[ResourceEmilieExtraIB.12]"))
        #expect(ModCheckSheet.isMeshBuffer("[ResourceBodyPosition]"))
        #expect(!ModCheckSheet.isMeshBuffer("[ResourceCreditInfo]"))
        #expect(!ModCheckSheet.isMeshBuffer("[ResourceHelp.0]"))
        #expect(ModCheckSheet.wrappable("a\\b/c") == "a\\\u{200B}b/\u{200B}c")
        #expect(XXMIPanel.byteCount(0).contains("0"))
        #expect(!XXMIPanel.byteCount(0).localizedCaseInsensitiveContains("byte"))
    }
}
