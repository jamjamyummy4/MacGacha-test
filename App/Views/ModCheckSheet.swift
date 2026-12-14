// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import ModSupport
import SwiftUI

/// A read-only look at what may be wrong with the enabled mods. Each kind of
/// finding has its own page in the sidebar, with its count, one explanation at
/// the top and the affected mods below: mods that replace the same parts,
/// files they name that are missing, empty buffers, files left out of launches,
/// slow mods, parts kept hidden, 3DMigoto's warnings from the last game, and
/// MacGacha's own recent problems.
struct ModCheckSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let gameID: String
    @State private var report: ModCheckReport?
    @State private var failure: String?
    @State private var problems: [String] = []
    @State private var checking = false
    @State private var showsOtherLines = ModCheckSheet.startsExpanded
    @State private var page: Page? = .summary

    enum Page: Hashable, CaseIterable {
        case summary, duplicates, missing, empty, leftOut, slow, hidden, warnings, macGacha

        var title: String {
            switch self {
            case .summary: String(localized: "Summary")
            case .duplicates: String(localized: "Duplicate Parts")
            case .missing: String(localized: "Missing Files")
            case .empty: String(localized: "Empty Buffers")
            case .leftOut: String(localized: "Left Out When Launching")
            case .slow: String(localized: "Slow Mods")
            case .hidden: String(localized: "Hidden Parts")
            case .warnings: String(localized: "In-Game Warnings")
            case .macGacha: String(localized: "MacGacha")
            }
        }

        var symbol: String {
            switch self {
            case .summary: "checklist"
            case .duplicates: "square.on.square"
            case .missing: "questionmark.folder"
            case .empty: "doc"
            case .leftOut: "minus.circle"
            case .slow: "gauge.with.dots.needle.bottom.50percent"
            case .hidden: "eye.slash"
            case .warnings: "exclamationmark.bubble"
            case .macGacha: "macwindow"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Mod Check").font(.headline)
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button("Check Again") { Task { await run() } }
                    .disabled(checking)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            HStack(spacing: 0) {
                List(Page.allCases, id: \.self, selection: $page) { item in
                    pageLabel(item)
                        .badge(count(item))
                }
                .listStyle(.sidebar)
                .frame(width: 220)
                Divider()
                Form {
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.secondary)
                    }
                    content(page ?? .summary)
                }
                .formStyle(.grouped)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(minWidth: 820, idealWidth: 900, minHeight: 540, idealHeight: 660)
        .task { await run() }
        #if DEBUG
        // `-MacGachaDebugModCheck` (see DebugCapture).
        .onChange(of: DebugCapture.shared.modCheckPage, initial: true) { _, selected in
            if let selected { page = selected }
        }
        #endif
    }

    /// `-MacGachaDebugExpand YES` opens the "Other lines" list in Debug builds.
    nonisolated private static var startsExpanded: Bool {
        #if DEBUG
        DebugCaptureOptions.current.expand
        #else
        false
        #endif
    }

    private func run() async {
        checking = true
        switch await model.checkModSupportMods(gameID: gameID) {
        case .success(let value): report = value; failure = nil
        case .failure(let error): failure = error.message
        }
        problems = await model.recentModSupportProblems()
        checking = false
        #if DEBUG
        DebugCapture.shared.modCheckFinished = true
        #endif
    }

    /// Every icon gets the same width, so the titles line up.
    private func pageLabel(_ item: Page) -> some View {
        Label {
            Text(item.title)
        } icon: {
            Image(systemName: item.symbol).frame(width: 22)
        }
    }

    // MARK: - Counts

    private var mods: [ModSessionReport.Mod] { report?.mods ?? [] }
    private var knownWarnings: [ModEngineWarning] {
        report?.engineLog?.warnings.filter { $0.kind != .other } ?? []
    }

    private func count(_ page: Page) -> Int {
        switch page {
        case .summary: 0
        case .duplicates: report?.conflicts.count ?? 0
        case .missing: mods.filter { !$0.missingFiles.isEmpty }.count
        case .empty: mods.filter { !$0.emptyBuffers.isEmpty }.count
        case .leftOut: mods.filter { !$0.leftOut.isEmpty }.count
        case .slow: mods.filter { $0.globalTriggers > 0 }.count
        case .hidden: mods.filter { $0.hiddenNullIndexBuffers > 0 }.count
        case .warnings: knownWarnings.count
        case .macGacha: problems.count + (model.modSupportError(for: gameID) == nil ? 0 : 1)
        }
    }

    // MARK: - Pages

    @ViewBuilder
    private func content(_ page: Page) -> some View {
        switch page {
        case .summary: summaryPage
        case .duplicates: duplicatesPage
        case .missing:
            filesPage(intro: String(localized: "The mod names these files, but they aren't in its folder. A part that needs one may be missing in game; index buffers are hidden instead of drawn broken."),
                itemsLabel: String(localized: "Files"), rows: mods.map { ($0.name, $0.missingFiles.map(missingFileRow)) })
        case .empty:
            filesPage(intro: String(localized: "These have no data, so 3DMigoto shows an orange warning when it uses them. Most hold a message or setting the mod left out, which is harmless; an empty mesh buffer means that part isn't drawn."),
                itemsLabel: String(localized: "Buffers"), rows: mods.map { ($0.name, $0.emptyBuffers.map(emptyBufferRow)) })
        case .leftOut:
            filesPage(intro: String(localized: "MacGacha leaves these out of each launch's copy of the mod, as the XXMI Launcher's mod optimizer does: they would load a second d3dx.ini or a library twice. Your library isn't changed."),
                itemsLabel: String(localized: "Files"), rows: mods.map { ($0.name, $0.leftOut.map(leftOutRow)) })
        case .slow: slowPage
        case .hidden: hiddenPage
        case .warnings: warningsPage
        case .macGacha: macGachaPage
        }
    }

    @ViewBuilder
    private var summaryPage: some View {
        if let report {
            Section {
                if report.mods.isEmpty, report.conflicts.isEmpty, report.unreadable.isEmpty {
                    Label("No problems found in \(report.checkedMods) enabled mods.",
                        systemImage: "checkmark.circle")
                } else {
                    Text("Checked \(report.checkedMods) enabled mods. Nothing here stops the game from starting; it explains what may look wrong in game.",
                        comment: "Mod check summary; the argument is a count")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(report.unreadable) { mod in
                    LabeledContent(mod.name) {
                        Text("Couldn't be read").foregroundStyle(.secondary)
                    }
                    .help(mod.reason)
                }
            }
            Section {
                ForEach(Page.allCases.filter { $0 != .summary }, id: \.self) { item in
                    Button { page = item } label: {
                        LabeledContent {
                            HStack(spacing: 10) {
                                if count(item) == 0 {
                                    Image(systemName: "checkmark").foregroundStyle(.secondary)
                                } else {
                                    Text(count(item), format: .number).monospacedDigit()
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        } label: {
                            pageLabel(item)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if checking {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private func intro(_ text: String) -> some View {
        Section {
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var nothingHere: some View {
        Section {
            Label("Nothing here.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var duplicatesPage: some View {
        intro(String(localized: "3DMigoto uses only one mod for each part, so the other one may look like it isn't working. Turn off the one you don't want. Mods that are meant to be used together can share parts on purpose."))
        if let conflicts = report?.conflicts, !conflicts.isEmpty {
            ForEach(conflicts.prefix(50)) { conflict in
                Section {
                    ForEach(conflict.mods, id: \.self) { name in
                        Label(name, systemImage: "shippingbox")
                    }
                } header: {
                    Text("\(conflict.shared) shared",
                        comment: "How many parts two or more mods both replace; the argument is a count")
                        .monospacedDigit()
                }
            }
        } else {
            nothingHere
        }
    }

    /// One listed file: what it is, and where it's named or what it does.
    private struct FileRow: Hashable {
        var primary: String
        var detail: String?
    }

    @ViewBuilder
    private func filesPage(intro text: String, itemsLabel: String, rows: [(String, [FileRow])]) -> some View {
        let affected = rows.filter { !$0.1.isEmpty }
        Section {
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !affected.isEmpty {
                LabeledContent("Mods") { Text(affected.count, format: .number).monospacedDigit() }
                LabeledContent(itemsLabel) {
                    Text(affected.reduce(0) { $0 + $1.1.count }, format: .number).monospacedDigit()
                }
            }
        }
        if affected.isEmpty {
            nothingHere
        } else {
            ForEach(Array(affected.enumerated()), id: \.offset) { _, row in
                Section {
                    ForEach(row.1, id: \.self) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.wrappable(item.primary))
                                .font(.system(.callout, design: .monospaced))
                                .fixedSize(horizontal: false, vertical: true)
                            if let detail = item.detail {
                                Text(Self.wrappable(detail))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(.vertical, 1)
                    }
                } header: {
                    Text(row.0)
                }
            }
        }
    }

    /// Splits a report entry ("folder/mod.ini: rest") into the INI and the rest.
    private func splitEntry(_ entry: String) -> (ini: String, rest: String) {
        guard let range = entry.range(of: ": ") else { return ("", entry) }
        return (String(entry[..<range.lowerBound]), String(entry[range.upperBound...]))
    }

    /// Mods write paths Windows-style (`.\Body\Dress.ib`); show them as the
    /// rest of the page does.
    private func displayPath(_ path: String) -> String {
        var path = path.replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("./") { path.removeFirst(2) }
        return path
    }

    private func missingFileRow(_ entry: String) -> FileRow {
        let (ini, file) = splitEntry(entry)
        let path = displayPath(file)
        let effect: String?
        switch (path as NSString).pathExtension.lowercased() {
        case "ib": effect = String(localized: "Index buffer: this part isn't drawn.")
        case "buf", "vb", "vb0", "vb1", "vb2", "vb3": effect = String(localized: "Mesh data: this part may be missing or look broken.")
        case "dds", "png", "jpg", "jpeg", "tga", "bmp":
            effect = String(localized: "Texture: this part may look wrong or keep the game's own texture.")
        default: effect = nil
        }
        let named = ini.isEmpty ? nil : String(localized: "Named in \(ini)", comment: "Mod check; the argument is an INI file path")
        let detail = [named, effect].compactMap { $0 }.joined(separator: " · ")
        return FileRow(primary: path, detail: detail.isEmpty ? nil : detail)
    }

    private func emptyBufferRow(_ entry: String) -> FileRow {
        let (ini, section) = splitEntry(entry)
        let declared = ini.isEmpty ? nil
            : String(localized: "Declared in \(ini)", comment: "Mod check; the argument is an INI file path")
        let effect = Self.isMeshBuffer(section)
            ? String(localized: "Mesh data: this part isn't drawn.")
            : String(localized: "Probably a message or setting: harmless.")
        return FileRow(primary: section, detail: [declared, effect].compactMap { $0 }.joined(separator: " · "))
    }

    /// Long INI paths and section names wrap after `\` and `/` (a zero-width
    /// space) rather than being hyphenated inside a name.
    nonisolated static func wrappable(_ text: String) -> String {
        var result = ""
        for character in text {
            result.append(character)
            if character == "\\" || character == "/" { result.append("\u{200B}") }
        }
        return result
    }

    /// Resource names mods give the buffers a part is drawn from. Merged mods
    /// number their copies (`ResourceFaruzanDressIB.0`), so a `.N` suffix is ignored.
    nonisolated static func isMeshBuffer(_ section: String) -> Bool {
        var name = section.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        if let dot = name.lastIndex(of: "."), name.index(after: dot) < name.endIndex,
            name[name.index(after: dot)...].allSatisfy({ $0.isASCII && $0.isNumber }) {
            name = String(name[..<dot])
        }
        return ["position", "blend", "texcoord", "vertex"].contains { name.contains($0) }
            || ["ib", "vb", "vb0", "vb1", "vb2", "vb3"].contains { name.hasSuffix($0) }
    }

    private func leftOutRow(_ item: ModSessionReport.LeftOut) -> FileRow {
        FileRow(primary: item.path, detail: leftOutReason(item))
    }

    @ViewBuilder
    private var slowPage: some View {
        let affected = mods.filter { $0.globalTriggers > 0 }
        if affected.isEmpty {
            nothingHere
        } else {
            Section {
                ForEach(affected, id: \.id) { mod in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(mod.name).font(.callout.weight(.semibold))
                        Text("\(mod.globalTriggers) texture checks run for every shader the game draws, which costs FPS. The XXMI Launcher flags mods like this; turn this one off if the game feels slow.",
                            comment: "Mod check detail; the argument is a count")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var hiddenPage: some View {
        let affected = mods.filter { $0.hiddenNullIndexBuffers > 0 }
        if affected.isEmpty {
            nothingHere
        } else {
            Section {
                ForEach(affected, id: \.id) { mod in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(mod.name).font(.callout.weight(.semibold))
                        Text("\(mod.hiddenNullIndexBuffers) parts hidden with ib = null are kept hidden on D3DMetal.",
                            comment: "Mod check detail; the argument is a count")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func leftOutReason(_ item: ModSessionReport.LeftOut) -> String {
        switch item.reason {
        case .d3dxCopy: String(localized: "a copy of d3dx.ini")
        case .duplicateLibrary:
            String(localized: "the installed package already includes this library (\(item.detail ?? ""))")
        case .shaderFixesHelper: String(localized: "a 3DMigoto helper the installed package already has")
        }
    }

    @ViewBuilder
    private var warningsPage: some View {
        let log = report?.engineLog
        Section {
            Text("These are the orange messages shown in game, grouped by kind. Muting warnings hides them in game; they're still listed here.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let log, !log.warnings.isEmpty {
                LabeledContent("Messages") { Text(knownWarnings.count, format: .number).monospacedDigit() }
                LabeledContent("Times shown") {
                    Text(knownWarnings.reduce(0) { $0 + $1.count }, format: .number).monospacedDigit()
                }
            }
            if let log {
                if log.truncated {
                    Text("Only the first lines are shown. Open the log to see all of it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Open Log") { model.openLatestModSupportEngineLog(gameID: gameID) }
                    Button("Show Logs Folder") { model.revealModSupportLogs(gameID: gameID) }
                    Spacer()
                }
            } else {
                Text("No 3DMigoto log yet. It's saved when a game launched with mods closes, unless Log detail is Off.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            if let date = log?.date {
                Text("3DMigoto Warnings from the Last Game (\(date.formatted(date: .abbreviated, time: .shortened)))",
                    comment: "Section header; the argument is a date and time")
            } else {
                Text("3DMigoto Warnings from the Last Game")
            }
        }
        if let log {
            if log.warnings.isEmpty {
                Section { Text("No warnings.").foregroundStyle(.secondary) }
            }
            warningGroup(log.warnings.filter { $0.kind == .conflict },
                title: String(localized: "Duplicate Parts"),
                explanation: String(localized: "Two mods replace the same part and only one is used. Turn one off, or ignore this if they're meant to go together."))
            warningGroup(log.warnings.filter { $0.kind == .missingReference },
                title: String(localized: "Missing References"),
                explanation: String(localized: "The mod uses something from another mod or helper that isn't loaded, often a credits or toggle-help add-on. Usually harmless; install the helper from the mod's download page to fix it."))
            warningGroup(log.warnings.filter { $0.kind == .notUnderstood },
                title: String(localized: "Lines 3DMigoto Doesn't Understand"),
                explanation: String(localized: "A typo in the mod, a command from a newer 3DMigoto, or a section written twice. 3DMigoto skips the line, so the toggle or effect it belongs to may not work."))
            warningGroup(log.warnings.filter { $0.kind == .resourceFailed },
                title: String(localized: "Resources That Failed to Load"),
                explanation: String(localized: "The mod names a file or buffer that couldn't be loaded. A buffer shipped empty is harmless; a missing texture or file can make that part look wrong or disappear."))
            let other = log.warnings.filter { $0.kind == .other }
            if !other.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showsOtherLines) {
                        ForEach(other) { warning in EngineWarningRow(warning: warning) }
                    } label: {
                        Text("Other lines (\(other.count))", comment: "Expandable list of other log lines; the argument is a count")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func warningGroup(_ warnings: [ModEngineWarning], title: String, explanation: String) -> some View {
        if !warnings.isEmpty {
            Section {
                Text(explanation)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(warnings) { warning in EngineWarningRow(warning: warning) }
            } header: {
                Text(title)
            }
        }
    }

    private var macGachaPage: some View {
        Section {
            if let error = model.modSupportError(for: gameID) {
                Label(error, systemImage: "exclamationmark.triangle.fill")
            }
            if problems.isEmpty, model.modSupportError(for: gameID) == nil {
                Text("No recent warnings or errors.").foregroundStyle(.secondary)
            }
            ForEach(Array(problems.enumerated().reversed()), id: \.offset) { _, line in
                let entry = LogEntry(line: line)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.message)
                    Text([entry.time, entry.category, entry.details].filter { !$0.isEmpty }.joined(separator: "  "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .textSelection(.enabled)
            }
            HStack {
                Button("Open Session Log") { model.openLatestModSupportSessionLog(gameID: gameID) }
                Spacer()
            }
        } header: {
            Text("MacGacha")
        } footer: {
            Text("Recent warnings and errors from MacGacha itself, newest first. The full list is in Diagnostics.")
        }
    }
}

private struct EngineWarningRow: View {
    let warning: ModEngineWarning

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                if !warning.modNames.isEmpty {
                    Text(warning.modNames.joined(separator: ", ")).font(.callout.weight(.semibold))
                }
                Text(ModCheckSheet.wrappable(warning.text))
                    .font(.system(.caption, design: .monospaced))
                ForEach(Array(warning.details.enumerated()), id: \.offset) { _, line in
                    Text(ModCheckSheet.wrappable(line))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if warning.count > 1 {
                HStack(spacing: 1) {
                    Image(systemName: "multiply").imageScale(.small)
                    Text(warning.count, format: .number).monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(Text("Shown \(warning.count) times", comment: "Tooltip; the argument is a count"))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Shown \(warning.count) times", comment: "Tooltip; the argument is a count"))
                .accessibilityAddTraits(.isStaticText)
            }
        }
        .padding(.vertical, 2)
    }
}
