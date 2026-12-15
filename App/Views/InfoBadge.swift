// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import ModSupport
import SwiftUI

/// A small icon that explains itself: hovering shows one line, and clicking
/// opens the whole story, with whatever can be done about it. Every status
/// icon in the mod windows uses this, so none of them is a dead end.
struct InfoBadge<Detail: View>: View {
    let systemImage: String
    var tint: Color = .orange
    /// The one line shown on hover (and read by VoiceOver).
    let summary: Text
    @ViewBuilder var detail: () -> Detail
    @State private var showing = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .help(summary)
        .accessibilityLabel(summary)
        .accessibilityHint(Text("Shows more"))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    detail()
                }
                // The badge often sits in a one-line table row; its line limit
                // would otherwise reach the popover and cut every line short.
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            .frame(width: 340)
            .frame(maxHeight: 440)
        }
    }
}

/// What Check found wrong with one mod, grouped by kind, each kind with a
/// plain explanation of what it means in game.
struct ModProblemList: View {
    let report: ModSessionReport.Mod
    var limit = 8

    static func count(_ report: ModSessionReport.Mod) -> Int {
        report.missingFiles.count + report.hiddenMissingIndexBuffers.count + report.emptyBuffers.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            group(Text("Missing files"),
                Text("The mod's INI names these files, but they aren't in its folder, so the parts that use them don't show. Downloading the mod again usually fixes it."),
                report.missingFiles)
            group(Text("Parts that can't be drawn"),
                Text("These parts point to a mesh that's missing or empty. MacGacha hides them so the game doesn't crash; on Windows they wouldn't show either."),
                report.hiddenMissingIndexBuffers)
            group(Text("Empty buffers"),
                Text("The mod declares these but ships no data for them. 3DMigoto shows an orange warning in game for each one it uses. Usually harmless: the part is simply missing from the mod."),
                report.emptyBuffers)
        }
    }

    @ViewBuilder
    private func group(_ title: Text, _ explanation: Text, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    title.font(.callout.weight(.semibold))
                    Text(items.count, format: .number).monospacedDigit().foregroundStyle(.secondary)
                }
                explanation.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(items.prefix(limit), id: \.self) { item in
                    Text(verbatim: item)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if items.count > limit {
                    Text("And \(items.count - limit) more", comment: "End of a shortened list; the argument is how many are not shown")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
