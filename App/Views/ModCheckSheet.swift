// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import ModSupport
import SwiftUI

/// A read-only look at what may be wrong with the enabled mods: files they
/// name that are missing, empty buffers, mods that replace the same parts,
/// 3DMigoto's warnings from the last game, and MacGacha's own recent problems.
struct ModCheckSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let gameID: String
    @State private var report: ModCheckReport?
    @State private var failure: String?
    @State private var problems: [String] = []
    @State private var checking = false
    @State private var showsOtherLines = false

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
            Form {
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.secondary)
                }
                if let report {
                    summarySection(report)
                    conflictsSection(report)
                    modsSection(report)
                    engineSection(report.engineLog)
                }
                macGachaSection
            }
            .formStyle(.grouped)
        }
        .frame(minWidth: 640, idealWidth: 720, minHeight: 520, idealHeight: 640)
        .task { await run() }
    }

    private func run() async {
        checking = true
        switch await model.checkModSupportMods(gameID: gameID) {
        case .success(let value): report = value; failure = nil
        case .failure(let error): failure = error.message
        }
        problems = await model.recentModSupportProblems()
        checking = false
    }

    // MARK: - Sections

    private func summarySection(_ report: ModCheckReport) -> some View {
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
    }

    @ViewBuilder
    private func conflictsSection(_ report: ModCheckReport) -> some View {
        if !report.conflicts.isEmpty {
            Section {
                ForEach(report.conflicts.prefix(50)) { conflict in
                    LabeledContent {
                        Text("\(conflict.shared) shared",
                            comment: "How many parts two or more mods both replace; the argument is a count")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } label: {
                        Text(conflict.mods.joined(separator: " · "))
                    }
                }
            } header: {
                Text("Mods That Replace the Same Parts")
            } footer: {
                Text("3DMigoto uses only one mod for each part, so the other one may look like it isn't working. Turn off the one you don't want. Mods that are meant to be used together can share parts on purpose.")
            }
        }
    }

    @ViewBuilder
    private func modsSection(_ report: ModCheckReport) -> some View {
        if !report.mods.isEmpty {
            Section {
                ForEach(report.mods, id: \.id) { mod in
                    DisclosureGroup {
                        problemList(mod.missingFiles,
                            title: String(localized: "Missing files"),
                            note: String(localized: "The mod names these files, but they aren't in its folder. A part that needs one may be missing in game; index buffers are hidden instead of drawn broken."))
                        problemList(mod.emptyBuffers,
                            title: String(localized: "Empty in the mod as shipped"),
                            note: String(localized: "These have no data, so 3DMigoto shows an orange warning when it uses them. The part or message they describe simply isn't in this version of the mod. Harmless."))
                        problemList(mod.leftOut.map(leftOutText),
                            title: String(localized: "Left out when launching"),
                            note: String(localized: "MacGacha leaves these out of each launch's copy of the mod, as the XXMI Launcher's mod optimizer does: they would load a second d3dx.ini or a library twice. Your library isn't changed."))
                        if mod.globalTriggers > 0 {
                            Label {
                                Text("\(mod.globalTriggers) texture checks run for every shader the game draws, which costs FPS. The XXMI Launcher flags mods like this; turn this one off if the game feels slow.",
                                    comment: "Mod check detail; the argument is a count")
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "gauge.with.dots.needle.bottom.50percent")
                                    .foregroundStyle(.orange)
                            }
                            .font(.caption)
                        }
                        if mod.hiddenNullIndexBuffers > 0 {
                            Text("\(mod.hiddenNullIndexBuffers) parts hidden with ib = null are kept hidden on D3DMetal.",
                                comment: "Mod check detail; the argument is a count")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } label: {
                        Text(mod.name)
                    }
                }
            } header: {
                Text("Mods")
            }
        }
    }

    private func leftOutText(_ item: ModSessionReport.LeftOut) -> String {
        let reason: String
        switch item.reason {
        case .d3dxCopy: reason = String(localized: "a copy of d3dx.ini")
        case .duplicateLibrary:
            reason = String(localized: "the installed package already includes this library (\(item.detail ?? ""))")
        case .shaderFixesHelper: reason = String(localized: "a 3DMigoto helper the installed package already has")
        }
        return item.path + " — " + reason
    }

    private func problemList(_ items: [String], title: String, note: String) -> some View {
        Group {
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(note).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(items, id: \.self) { item in
                        Text(item).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private func engineSection(_ log: ModEngineLog?) -> some View {
        Section {
            if let log {
                let known = log.warnings.filter { $0.kind != .other }
                let other = log.warnings.filter { $0.kind == .other }
                if known.isEmpty && other.isEmpty {
                    Text("No warnings.").foregroundStyle(.secondary)
                }
                ForEach(known) { warning in
                    EngineWarningRow(warning: warning)
                }
                if !other.isEmpty {
                    DisclosureGroup(isExpanded: $showsOtherLines) {
                        ForEach(other) { warning in EngineWarningRow(warning: warning) }
                    } label: {
                        Text("Other lines (\(other.count))", comment: "Expandable list of other log lines; the argument is a count")
                    }
                }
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
        } footer: {
            Text("These are the orange messages shown in game. Muting warnings in Advanced hides them in game; they're still listed here.")
        }
    }

    private var macGachaSection: some View {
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
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                if let name = warning.modName {
                    Text(name).font(.callout.weight(.semibold))
                }
                Spacer()
                if warning.count > 1 {
                    HStack(spacing: 1) {
                        Image(systemName: "multiply").imageScale(.small)
                        Text(warning.count, format: .number).monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Text(warning.text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let explanation {
                Text(explanation).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private var explanation: String? {
        switch warning.kind {
        case .resourceFailed:
            String(localized: "Usually a buffer the mod shipped empty. That part or message is missing from the mod itself; harmless.")
        case .missingReference:
            String(localized: "The mod uses something from another mod or helper that isn't loaded, often a credits or toggle-help add-on. Usually harmless; install the helper from the mod's download page to fix it.")
        case .conflict:
            String(localized: "Two mods replace the same part and only one is used. Turn one off, or ignore this if they're meant to go together.")
        case .other:
            nil
        }
    }
}
