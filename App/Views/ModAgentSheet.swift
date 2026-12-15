// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import ModSupport
import SwiftUI

/// Asks Claude to sort, name or fix mods. The agent only proposes changes;
/// the user reviews them here, and what they keep is applied as one change
/// that History can undo.
struct ModAgentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let gameID: String
    /// The mods selected in the window when the sheet opened; may be empty.
    let selectedIDs: [String]

    /// The job the sheet opens with: sorting, or only describing or fixing.
    enum Job {
        case sort, describe, fix
    }

    init(gameID: String, selectedIDs: [String], job: Job = .sort) {
        self.gameID = gameID
        self.selectedIDs = selectedIDs
        _scope = State(initialValue: selectedIDs.isEmpty ? .unsorted : .selected)
        _sort = State(initialValue: job == .sort)
        _describe = State(initialValue: job == .describe)
        _fix = State(initialValue: job == .fix)
    }

    /// Which mods the agent works on.
    enum Scope: Hashable {
        case selected, unsorted, all
    }

    @State private var scope: Scope

    @AppStorage(ModManagerPreferences.agentProviderKey) private var provider: ModAgentProvider = .claudeCode
    @AppStorage(ModManagerPreferences.agentModelKey) private var apiModel: ModAgentModel = .opus
    @AppStorage(ModManagerPreferences.claudePathKey) private var claudePath = ""
    @State private var sort: Bool
    @State private var rename = false
    @State private var fix: Bool
    @State private var describe: Bool
    @State private var instructions = ""
    @State private var keyDraft = ""
    @State private var hasKey = false
    @State private var claudeFound = false
    @State private var phase = Phase.setup
    @State private var chosen: Set<Int> = []
    /// Indexes of the plan's suggested rules the user keeps.
    @State private var chosenRules: Set<Int> = []
    @State private var showsNotes = false

    enum Phase {
        case setup
        case running(Task<Void, Never>)
        case failed(String)
        case review(ModAgentPlan)
    }

    private var library: [ManagedMod] { model.modSupportSnapshot(for: gameID)?.mods ?? [] }

    private var modIDs: [String] {
        switch scope {
        case .selected: selectedIDs
        case .unsorted: library.filter { $0.group == nil }.map(\.id)
        case .all: library.map(\.id)
        }
    }

    private var ready: Bool {
        (sort || rename || fix || describe) && !modIDs.isEmpty && (provider == .claudeCode ? claudeFound : hasKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Mod Agent", systemImage: "sparkles").font(.headline)
                Spacer()
                Text("Mods: \(modIDs.count)", comment: "Agent sheet; the argument is how many mods it works on")
                    .foregroundStyle(.secondary)
            }
            switch phase {
            case .setup, .failed: setup
            case .running: running
            case .review(let plan): review(plan)
            }
        }
        .padding(20)
        .frame(width: 600)
        .task {
            hasKey = ClaudeAPIKeychain.hasKey
            claudeFound = ClaudeCodeAgent.locate() != nil
        }
        .onChange(of: claudePath) { claudeFound = ClaudeCodeAgent.locate() != nil }
        .onDisappear {
            if case .running(let task) = phase { task.cancel() }
        }
    }

    // MARK: - Setup

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                Section("Mods") {
                    Picker("Work On", selection: $scope) {
                        if !selectedIDs.isEmpty {
                            Text("Selected (\(selectedIDs.count))", comment: "Agent scope; the argument is a count")
                                .tag(Scope.selected)
                        }
                        Text("Unsorted (\(library.filter { $0.group == nil }.count))",
                            comment: "Agent scope; the argument is a count").tag(Scope.unsorted)
                        Text("All Mods (\(library.count))", comment: "Agent scope; the argument is a count")
                            .tag(Scope.all)
                    }
                    .accessibilityLabel(Text("Work On"))
                    .help("Which mods the agent looks at")
                    if scope != .unsorted {
                        Text("Mods already in a folder are checked too, and moved when their folder looks wrong.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Jobs") {
                    Toggle("Sort into character folders", isOn: $sort)
                        .help("Moves each mod into its character's folder; you review every move first")
                        .accessibilityLabel(Text("Sort into character folders"))
                    Toggle("Give clear names", isOn: $rename)
                        .help("Renames mods with unclear names, such as an archive's name, after the character and outfit")
                        .accessibilityLabel(Text("Give clear names"))
                    Toggle("Fix problems that Check finds", isOn: $fix)
                        .help("Sends the INI text of mods with problems. Each fix it proposes is shown line by line before you apply it.")
                        .accessibilityLabel(Text("Fix problems that Check finds"))
                    Toggle("Describe mods and what their keys do", isOn: $describe)
                        .help("Writes a description, tags and what each key and setting does, from the mods' INI files and readmes")
                        .accessibilityLabel(Text("Describe mods and what their keys do"))
                    TextField("Anything else? (optional)", text: $instructions, axis: .vertical)
                        .lineLimit(2...4)
                        .accessibilityLabel(Text("Anything else? (optional)"))
                        .help("Extra instructions for the agent, in your own words")
                }
                Section("Run With") {
                    Picker("Provider", selection: $provider) {
                        ForEach(ModAgentProvider.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel(Text("Provider"))
                    .help("Claude Code uses your Claude plan through its claude command. Claude API uses an API key and is billed per use.")
                    switch provider {
                    case .claudeCode: claudeCodeSettings
                    case .api: apiSettings
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 340)

            Text("The agent sees the mods' names, file names and INI text (with Fix or Describe on), plus your sorting rules — never textures, models or your account. It only suggests changes; you choose which to keep, and History can undo them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if case .failed(let message) = phase {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Ask Claude", action: start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready)
            }
        }
    }

    @ViewBuilder
    private var claudeCodeSettings: some View {
        LabeledContent("Status") {
            if claudeFound {
                Label("Found", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Label("Not found", systemImage: "xmark.circle").foregroundStyle(.secondary)
                    .help("MacGacha looks for Claude Code's claude command in the usual places. If it's installed somewhere else, enter its path below, or choose Claude API.")
            }
        }
        TextField("claude path (optional)", text: $claudePath, prompt: Text(ClaudeCodeAgent.usualPath))
            .accessibilityLabel(Text("claude path (optional)"))
            .help("Where Claude Code's claude command is, if MacGacha doesn't find it by itself")
        Text("Uses Claude Code's own sign-in and plan. Its file, shell and web tools stay off: it only reads what MacGacha sends.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var apiSettings: some View {
        Picker("Model", selection: $apiModel) {
            ForEach(ModAgentModel.allCases) { Text(verbatim: $0.title).tag($0) }
        }
        if hasKey {
            LabeledContent("API Key") {
                HStack {
                    Label("Saved in Keychain", systemImage: "key.fill").foregroundStyle(.secondary)
                    Button("Remove") {
                        ClaudeAPIKeychain.delete()
                        hasKey = false
                    }
                }
            }
        } else {
            HStack {
                SecureField("API Key", text: $keyDraft)
                Button("Save") {
                    hasKey = ClaudeAPIKeychain.save(keyDraft)
                    keyDraft = ""
                }
                .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        Text("Billed to your Anthropic account. A run over a few dozen mods usually costs cents; Fix sends INI text and costs more. The key stays in your Keychain.")
            .font(.caption).foregroundStyle(.secondary)
    }

    // MARK: - Running

    private var running: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("Claude is reading your mods. This can take a minute or two.")
                .foregroundStyle(.secondary)
            Button("Stop", role: .cancel) {
                if case .running(let task) = phase { task.cancel() }
                phase = .setup
            }
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    private func start() {
        let request = ModAgentRequest(modIDs: modIDs, sort: sort, rename: rename, fix: fix,
            instructions: instructions.trimmingCharacters(in: .whitespacesAndNewlines), describe: describe)
        let provider = provider
        let modelID = apiModel.rawValue
        let task = Task {
            do {
                let plan = try await model.runModAgent(request, provider: provider, model: modelID, gameID: gameID)
                guard !Task.isCancelled else { return }
                chosen = Set(plan.proposals.map(\.id))
                chosenRules = Set(plan.rules.indices)
                phase = .review(plan)
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed((error as? ModAgentError)?.message ?? launcherError(error).userMessage)
            }
        }
        phase = .running(task)
    }

    // MARK: - Review

    private func review(_ plan: ModAgentPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !plan.summary.isEmpty {
                Text(plan.summary).fixedSize(horizontal: false, vertical: true)
            }
            if plan.proposals.isEmpty {
                Text("Claude didn't suggest any changes.").foregroundStyle(.secondary)
            } else {
                List(plan.proposals) { proposal in
                    Toggle(isOn: Binding(get: { chosen.contains(proposal.id) }, set: { on in
                        if on { chosen.insert(proposal.id) } else { chosen.remove(proposal.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(describe(proposal.edit))
                            if !proposal.reason.isEmpty {
                                Text(proposal.reason).font(.caption).foregroundStyle(.secondary)
                            }
                            ProposalDetail(gameID: gameID, edit: proposal.edit)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
                .frame(minHeight: 240)
            }
            if !plan.rules.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(plan.rules.indices, id: \.self) { index in
                            Toggle(isOn: Binding(get: { chosenRules.contains(index) }, set: { on in
                                if on { chosenRules.insert(index) } else { chosenRules.remove(index) }
                            })) {
                                Text(verbatim: plan.rules[index])
                            }
                            .toggleStyle(.checkbox)
                        }
                        Text("Ticked rules are added to your sorting rules, which the Sort button and the agent follow next time. Edit them in Sorting Rules.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Label("Remember for Next Time", systemImage: "brain")
                }
            }
            let notes = plan.notes + plan.rejected.map {
                String(localized: "Left out: \($0)", comment: "Agent review; the argument is a malformed suggestion")
            }
            if !notes.isEmpty {
                // A button rather than a DisclosureGroup: its whole row toggles.
                Button {
                    withAnimation { showsNotes.toggle() }
                } label: {
                    Label(String(localized: "Notes (\(notes.count))", comment: "Agent review; the argument is a count"),
                        systemImage: showsNotes ? "chevron.down" : "chevron.right")
                }
                .buttonStyle(.borderless)
                if showsNotes {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(notes, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 140)
                }
            }
            HStack {
                Button("Back") { phase = .setup }
                Spacer()
                Button("Cancel", role: .cancel) {
                    // The notes are kept; nothing counts as turned down.
                    model.recordModAgentReview(plan, declined: [], gameID: gameID)
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(String(localized: "Apply \(chosen.count + chosenRules.count) Changes",
                    comment: "Agent review; the argument is a count")) {
                    var edits = plan.proposals.filter { chosen.contains($0.id) }.map(\.edit)
                    let rules = plan.rules.indices.filter(chosenRules.contains).map { plan.rules[$0] }
                    if !rules.isEmpty { edits.append(.addSortingRules(rules)) }
                    let declined = plan.proposals.filter { !chosen.contains($0.id) }.map(\.edit)
                    model.applyModLibraryEdits(edits, kind: .agent, strict: false, gameID: gameID)
                    model.recordModAgentReview(plan, declined: declined, gameID: gameID)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled((chosen.isEmpty && chosenRules.isEmpty) || model.isModSupportBusy(for: gameID))
            }
        }
    }

    private func name(_ id: String) -> String {
        model.modSupportSnapshot(for: gameID)?.mods.first { $0.id == id }?.name ?? id
    }

    private func describe(_ edit: ModLibraryEdit) -> String {
        switch edit {
        case .createFolder(let folder):
            String(localized: "New folder “\(folder)”", comment: "Agent proposal; the argument is a folder")
        case .move(let id, let folder?):
            String(localized: "Move “\(name(id))” to \(folder)", comment: "Agent proposal; the arguments are a mod and a folder")
        case .move(let id, nil):
            String(localized: "Move “\(name(id))” to Unsorted", comment: "Agent proposal; the argument is a mod")
        case .rename(let id, let newName):
            String(localized: "Rename “\(name(id))” to “\(newName)”", comment: "Agent proposal; the arguments are names")
        case .editINI(let id, let file, _):
            String(localized: "Fix \(file) in “\(name(id))”", comment: "Agent proposal; the arguments are a file and a mod")
        case .setEnabled(let id, true):
            String(localized: "Turn on “\(name(id))”", comment: "Agent proposal; the argument is a mod")
        case .setEnabled(let id, false):
            String(localized: "Turn off “\(name(id))”", comment: "Agent proposal; the argument is a mod")
        case .addInfo(let id, _):
            String(localized: "Describe “\(name(id))”", comment: "Agent proposal; the argument is a mod")
        case .addSortingRules(let rules):
            String(localized: "Sorting rules to remember: \(rules.count)", comment: "Agent proposal; the argument is a count")
        }
    }
}

/// What a proposal would write, shown before it is applied: the info a
/// Describe writes, or the lines a Fix changes in an INI.
private struct ProposalDetail: View {
    @Environment(AppModel.self) private var model
    let gameID: String
    let edit: ModLibraryEdit
    @State private var shows = false
    @State private var diff: [(sign: Character, line: String)]?

    var body: some View {
        switch edit {
        case .addInfo(_, let info):
            VStack(alignment: .leading, spacing: 2) {
                if !info.summary.isEmpty { Text(verbatim: info.summary).font(.caption) }
                if !info.tags.isEmpty {
                    Text("Tags: \(info.tags.joined(separator: ", "))", comment: "Agent proposal detail; the argument is a list")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !info.keyNotes.isEmpty {
                    toggle(String(localized: "What its keys and settings do (\(info.keyNotes.count))",
                        comment: "Agent proposal detail; the argument is a count"))
                    if shows {
                        ForEach(info.keyNotes.sorted { $0.key < $1.key }, id: \.key) { note in
                            Text(verbatim: Self.note(note.key, note.value))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        case .editINI(let modID, let file, let contents):
            VStack(alignment: .leading, spacing: 2) {
                toggle(String(localized: "Show the changed lines"))
                if shows {
                    if let diff {
                        if diff.isEmpty {
                            Text("No lines change.").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(Array(diff.prefix(60).enumerated()), id: \.offset) { _, line in
                            Text(verbatim: String(line.sign) + " " + line.line)
                                .font(.caption.monospaced())
                                .foregroundStyle(line.sign == "+" ? AnyShapeStyle(.green) : AnyShapeStyle(.red))
                                .textSelection(.enabled)
                        }
                        if diff.count > 60 {
                            Text("And \(diff.count - 60) more", comment: "End of a shortened list; the argument is how many are not shown")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView().controlSize(.small)
                            .task {
                                let old = await model.modINIText(modID, file: file, gameID: gameID) ?? ""
                                diff = Self.changedLines(from: old, to: contents)
                            }
                    }
                }
            }
        default:
            EmptyView()
        }
    }

    private func toggle(_ title: String) -> some View {
        Button {
            shows.toggle()
        } label: {
            Label(title, systemImage: shows ? "chevron.down" : "chevron.right").font(.caption)
        }
        .buttonStyle(.borderless)
    }

    /// "mod.ini|keyswap: Cycles outfits".
    /// "alice.ini|$swapvar" → "Swapvar: …", "alice.ini|keyswap" → "Swap: …".
    private static func note(_ id: String, _ text: String) -> String {
        var name = id.split(separator: "|").last.map(String.init) ?? id
        if name.hasPrefix("$") { name.removeFirst() } else if name.hasPrefix("key"), name.count > 3 { name.removeFirst(3) }
        return ModInfoSections.words(name, fallback: name) + ": " + text
    }

    /// Lines only in the old text (-), then lines only in the new one (+):
    /// enough to see what a fix does without a full diff.
    static func changedLines(from old: String, to new: String) -> [(sign: Character, line: String)] {
        func lines(_ text: String) -> [String] {
            text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let oldLines = lines(old), newLines = lines(new)
        var remaining = Dictionary(newLines.map { ($0, 1) }, uniquingKeysWith: +)
        var result: [(sign: Character, line: String)] = []
        for line in oldLines {
            if let count = remaining[line], count > 0 { remaining[line] = count - 1 } else if !line.isEmpty {
                result.append((sign: "-", line: line))
            }
        }
        var kept = Dictionary(oldLines.map { ($0, 1) }, uniquingKeysWith: +)
        for line in newLines {
            if let count = kept[line], count > 0 { kept[line] = count - 1 } else if !line.isEmpty {
                result.append((sign: "+", line: line))
            }
        }
        return result
    }
}
