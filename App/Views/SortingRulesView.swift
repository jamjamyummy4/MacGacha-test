// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import AppKit
import ModSupport
import SwiftUI

/// Edits `_Sorting Rules.md`: one row per rule, in the order they are tried.
/// The file stays the only copy, so Finder and text-editor changes show up
/// here (the file is read again whenever the window becomes active), and a
/// save never overwrites a change made outside MacGacha. Every save is one
/// change in History, so a delete can be undone.
struct SortingRulesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.controlActiveState) private var activeState
    let gameID: String
    let folders: [String]

    /// The file as last read or written.
    @State private var document: ModSortingRules?
    @State private var rows: [ModSortingRule] = []
    @State private var notes = ""
    @State private var message: String?
    @State private var saveTask: Task<Void, Never>?
    @State private var showsHelper = false
    @State private var helperName = ""
    @State private var helperFolder = ""
    @FocusState private var focused: UUID?

    /// Rows that differ from the file and aren't saved yet.
    private var pending: Bool {
        guard let document else { return false }
        return rows.filter { ModSortingRules.clean($0.text) != nil } != document.rules
    }

    var body: some View {
        VStack(spacing: 0) {
            if document == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
            Divider()
            bottomBar
        }
        .navigationSubtitle(Text("Sorting Rules"))
        .task { await reload(force: true) }
        .onChange(of: activeState) { _, state in
            if state == .key { Task { await reload(force: false) } }
        }
        .onChange(of: rows) { _, _ in scheduleSave() }
        .onDisappear {
            if pending { Task { await save() } }
        }
    }

    // MARK: - List

    private var list: some View {
        List {
            Section {
                if rows.isEmpty {
                    Text("No rules yet. Add your own, or let the agent suggest some when it sorts.")
                        .foregroundStyle(.secondary)
                }
                ForEach($rows) { $rule in
                    row($rule)
                }
                .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Rules are tried in order: the first that fits a mod wins. Drag to reorder. Rules that are off are kept but ignored.")
                    .textCase(nil)
            }
            if !notes.isEmpty {
                Section {
                    DisclosureGroup("Last Agent Notes") {
                        Text(lastNotes)
                            .font(.caption)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
    }

    private func row(_ rule: Binding<ModSortingRule>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle(isOn: rule.enabled) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help(rule.wrappedValue.enabled
                    ? String(localized: "On. Click to turn this rule off; it's kept but ignored.")
                    : String(localized: "Off: kept but ignored. Click to turn this rule on."))
                .accessibilityLabel(rule.wrappedValue.text.isEmpty
                    ? Text("Rule") : Text(verbatim: rule.wrappedValue.text))
            VStack(alignment: .leading, spacing: 2) {
                TextField("Rule", text: rule.text, prompt: Text(verbatim: Self.example))
                    .textFieldStyle(.plain)
                    .accessibilityLabel(Text("Rule"))
                    .focused($focused, equals: rule.wrappedValue.id)
                    .foregroundStyle(rule.wrappedValue.enabled ? .primary : .secondary)
                hint(rule.wrappedValue)
            }
            Spacer(minLength: 4)
            if rule.wrappedValue.agentDate != nil {
                badge(String(localized: "From Agent"), systemImage: "sparkles")
                    .help(agentHelp(rule.wrappedValue))
            } else {
                badge(String(localized: "Yours"), systemImage: "person")
                    .help("A rule you wrote")
            }
            Button {
                let id = rule.wrappedValue.id
                rows.removeAll { $0.id == id }
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Delete Rule (History can undo it)")
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func hint(_ rule: ModSortingRule) -> some View {
        if rule.text.trimmingCharacters(in: .whitespaces).isEmpty {
            EmptyView()
        } else if let form = rule.sorterForm {
            Text("Sort: mods named “\(form.match)” go to \(form.folder)",
                comment: "Sorting rule hint; the arguments are a name part and a folder")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Only the agent reads this rule. The Sort button follows rules in the form \(Self.example)",
                comment: "Sorting rule hint; the argument is an example rule, kept in English")
                .font(.caption).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The rule form the sorter reads. Rules are English on purpose: the
    /// sorter matches these words.
    private static let example = ModSortingRule.putMods(named: "Bikini", in: "Beach")

    private func badge(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
            .foregroundStyle(.secondary)
    }

    private func agentHelp(_ rule: ModSortingRule) -> String {
        guard let date = rule.agentDate, !date.isEmpty else { return String(localized: "Suggested by the agent") }
        return String(localized: "Suggested by the agent on \(date)", comment: "Sorting rule badge; the argument is a date")
    }

    /// The newest entry of the agent notes log.
    private var lastNotes: String {
        guard let range = notes.range(of: "\n## ", options: .backwards) else { return notes }
        return String(notes[notes.index(after: range.lowerBound)...])
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button {
                let rule = ModSortingRule(text: "")
                rows.append(rule)
                focused = rule.id
            } label: { Label("Add Rule", systemImage: "plus") }
                .help("Write a rule in your own words for the agent")
            Button("Add Name Rule…") { showsHelper = true }
                .help("Builds a rule the Sort button follows: mods whose names contain some text go to a folder")
                .popover(isPresented: $showsHelper, arrowEdge: .top) { helper }
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .help(message)
            }
            Spacer()
            Button("Open in TextEdit") { open(withTextEdit: true) }
                .help("Edit the rules file as text; changes show up here when you come back")
            Button("Show in Finder") { open(withTextEdit: false) }
                .help("Shows the rules file in the mods folder")
            if !notes.isEmpty {
                Button("Open Agent Notes") {
                    Task {
                        if let url = await model.modAgentNotesURL(gameID: gameID) { NSWorkspace.shared.open(url) }
                    }
                }
                .help("What the agent noted on each run, and the suggestions you turned down, so it doesn't make them again")
            }
        }
        .buttonStyle(.borderless)
        .padding(10)
        .disabled(document == nil)
    }

    private var helper: some View {
        Form {
            TextField("Mod names containing", text: $helperName, prompt: Text("Part of a mod's name"))
            TextField("Go to folder", text: $helperFolder, prompt: Text("Folder name"))
            if !folders.isEmpty {
                Picker("Existing Folder", selection: $helperFolder) {
                    Text("Unsorted").tag("Unsorted")
                    ForEach(folders, id: \.self) { Text(verbatim: $0).tag($0) }
                    if !helperFolder.isEmpty, helperFolder != "Unsorted", !folders.contains(helperFolder) {
                        Text(verbatim: helperFolder).tag(helperFolder)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Add") {
                    rows.append(ModSortingRule(text: ModSortingRule.putMods(
                        named: helperName.trimmingCharacters(in: .whitespaces),
                        in: helperFolder.trimmingCharacters(in: .whitespaces))))
                    helperName = ""
                    showsHelper = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(helperName.trimmingCharacters(in: .whitespaces).isEmpty
                    || helperFolder.trimmingCharacters(in: .whitespaces).isEmpty
                    || helperName.contains("\""))
            }
        }
        .formStyle(.grouped)
        .frame(width: 340)
    }

    // MARK: - Loading and saving

    /// Reads the file again. Without `force`, only when it changed on disk
    /// and nothing here is waiting to be saved.
    private func reload(force: Bool) async {
        notes = await model.modAgentNotes(gameID: gameID)
        guard let current = await model.modSortingRules(gameID: gameID) else {
            message = String(localized: "The sorting rules file couldn't be read.")
            return
        }
        guard force || (current.text != document?.text && !pending) else { return }
        document = current
        rows = current.rules
    }

    /// Saves a second after the last change, so typing doesn't write the
    /// file (and History) on every key.
    private func scheduleSave() {
        guard pending else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await save()
        }
    }

    private func save() async {
        guard let document, pending else { return }
        switch await model.saveModSortingRules(rows, over: document, gameID: gameID) {
        case .saved(let saved):
            self.document = saved
            message = nil
        case .reloaded(let current):
            self.document = current
            rows = current.rules
            message = String(localized: "The rules file was changed outside MacGacha, so it was read again. Make your last change again if it's missing.")
        case .failed(let error):
            message = error
        }
    }

    private func open(withTextEdit: Bool) {
        Task {
            if pending { await save() }
            guard let url = await model.modSortingRulesURL(gameID: gameID) else { return }
            if withTextEdit, let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
                _ = try? await NSWorkspace.shared.open([url], withApplicationAt: editor,
                    configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }
}
