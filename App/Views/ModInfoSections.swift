// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import AppKit
import ModSupport
import SwiftUI

/// The inspector's sections about one mod: what it is (description and
/// tags, which the user and the agent write) and the keys its INI files
/// listen for in game, each of which can be bound to another key.
struct ModInfoSections: View {
    @Environment(AppModel.self) private var model
    let gameID: String
    let mod: ManagedMod
    let info: ModInfo
    /// Changes whenever the mod's files may have changed, to read its keys again.
    let filesKey: String
    let onSaved: () -> Void
    let onDescribe: () -> Void

    @State private var summary: String
    @State private var tags: [String]
    @State private var keyNotes: [String: String]
    @State private var controls: ModControls?
    /// Saved values of the mod's persistent variables, by "file|$var".
    @State private var saved: [String: String] = [:]
    @State private var newTag = ""
    @State private var addingTag = false
    @State private var saveTask: Task<Void, Never>?
    @State private var recorder = ModKeyRecorder()
    @State private var saveError: String?

    init(gameID: String, mod: ManagedMod, info: ModInfo, filesKey: String, onSaved: @escaping () -> Void,
        onDescribe: @escaping () -> Void) {
        self.gameID = gameID
        self.mod = mod
        self.info = info
        self.filesKey = filesKey
        self.onSaved = onSaved
        self.onDescribe = onDescribe
        _summary = State(initialValue: info.summary)
        _tags = State(initialValue: info.tags)
        _keyNotes = State(initialValue: info.keyNotes)
    }

    /// What is typed here, as the info to save.
    private var draft: ModInfo {
        var draft = info
        draft.summary = summary
        draft.tags = tags
        draft.keyNotes = keyNotes
        return draft.cleaned()
    }

    private var pending: Bool { draft != info.cleaned() }

    var body: some View {
        Section {
            FlowLayout(spacing: 5) {
                if let controls {
                    if controls.keys.isEmpty {
                        ModTagLabel(text: String(localized: "Static"), automatic: true)
                            .help("Has no keys: it looks the same whenever it's on")
                    } else {
                        ModTagLabel(text: String(localized: "Toggles"), automatic: true)
                            .help(Text("Has \(controls.keys.count) keys you press in game to change it",
                                comment: "Mod tag help; the argument is a count"))
                    }
                }
                ForEach(tags, id: \.self) { tag in
                    ModTagLabel(text: tag, automatic: false) {
                        tags.removeAll { $0 == tag }
                        scheduleSave()
                    }
                }
                Button {
                    addingTag = true
                } label: {
                    Image(systemName: "plus").font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Capsule().strokeBorder(.tertiary))
                }
                .buttonStyle(.plain)
                .help("Add Tag")
                .popover(isPresented: $addingTag, arrowEdge: .bottom) { tagPopover }
            }
            TextField("Description", text: $summary, prompt: Text("What this mod changes"), axis: .vertical)
                .lineLimit(2...6)
                .onChange(of: summary) { _, _ in scheduleSave() }
            if let saveError {
                Text(saveError).font(.caption).foregroundStyle(.orange)
            }
        } header: {
            Text("About")
        } footer: {
            Button("Ask the Agent to Describe…", action: onDescribe)
                .buttonStyle(.link)
                .font(.caption)
        }
        Section {
            keys
        } header: {
            Text("Keys")
        }
        .onChange(of: info) { _, new in
            // The agent (or another window) wrote new info: show it, unless
            // something typed here is waiting to be saved.
            guard !pending || saveTask == nil else { return }
            summary = new.summary
            tags = new.tags
            keyNotes = new.keyNotes
        }
        .task(id: filesKey) {
            controls = await model.modControls(mod.id, gameID: gameID)
            saved = await model.modSavedSettings(mod.id, gameID: gameID)
        }
        .onDisappear {
            recorder.stop()
            if pending { Task { await save() } }
        }
    }

    // MARK: - Tags

    private var tagPopover: some View {
        HStack {
            TextField("Tag", text: $newTag, prompt: Text("Outfit, Hair, Weapon…"))
                .frame(width: 180)
                .onSubmit(addTag)
            Button("Add", action: addTag)
                .keyboardShortcut(.defaultAction)
                .disabled(newTag.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(10)
    }

    private func addTag() {
        let tag = newTag.trimmingCharacters(in: .whitespaces)
        guard !tag.isEmpty else { return }
        if !tags.contains(where: { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame }) { tags.append(tag) }
        newTag = ""
        addingTag = false
        scheduleSave()
    }

    // MARK: - Keys

    @ViewBuilder
    private var keys: some View {
        if let controls {
            if controls.keys.isEmpty {
                Text("No keys: it looks the same whenever it's on.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(controls.keys) { key in
                    keyRow(key, editable: !controls.unreadableFiles.contains(key.file))
                }
                if controls.conditionalKeys > 0 {
                    Text("Keys that only work while another setting is on: \(controls.conditionalKeys)",
                        comment: "Mod keys footnote; the argument is a count")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Click a key, then press the new one. Changes are saved in the mod's INI, and History can undo them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func keyRow(_ key: ModKeyBinding, editable: Bool) -> some View {
        DisclosureGroup {
            TextField("What it does", text: Binding(get: { keyNotes[key.id] ?? "" }, set: {
                keyNotes[key.id] = $0
                scheduleSave()
            }), prompt: Text("What pressing it does"))
            Text(stateDescription(key)).font(.caption).foregroundStyle(.secondary)
            ForEach(key.variables, id: \.name) { variable in
                HStack {
                    Text(verbatim: Self.assignment(variable))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                    if let value = saved["\(key.file)|\(variable.name)".lowercased()] {
                        Spacer()
                        Text("Saved value: \(value)", comment: "Mod key detail; the argument is a value")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let condition = key.condition {
                Text("Works only while: \(condition)", comment: "Mod key detail; the argument is a 3DMigoto condition")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let back = key.back {
                LabeledContent("Back Key") {
                    keyCap(key, back: true, value: back, editable: editable)
                }
            }
            if !editable {
                Text("Keys in \(key.file) can't be changed here: the file isn't plain text.",
                    comment: "Mod key detail; the argument is a file")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text(verbatim: Self.location(key))
                .font(.caption2.monospaced()).foregroundStyle(.tertiary)
                .textSelection(.enabled)
        } label: {
            HStack {
                Text(verbatim: title(key)).lineLimit(2)
                Spacer(minLength: 6)
                if !key.key.isEmpty { keyCap(key, back: false, value: key.key, editable: editable) }
            }
        }
    }

    private func keyCap(_ key: ModKeyBinding, back: Bool, value: String, editable: Bool) -> some View {
        let id = key.id + (back ? "|back" : "")
        let recording = recorder.recordingID == id
        return Button {
            if recording {
                recorder.stop()
            } else {
                recorder.start(id) { combination in
                    model.rebindModKey(key, back: back, to: combination, modID: mod.id, gameID: gameID)
                }
            }
        } label: {
            Group {
                if recording {
                    Text("Press a key…")
                } else {
                    Text(verbatim: ModKeyNames.display(value))
                }
            }
            .font(.callout.monospaced())
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(recording ? AnyShapeStyle(Color.accentColor.opacity(0.25)) : AnyShapeStyle(.quaternary)))
        }
        .buttonStyle(.plain)
        .disabled(!editable || model.isModSupportBusy(for: gameID))
        .help("Click, then press the new key. Esc cancels.")
    }

    /// "$swapvar = 0, 1, 2", as the INI has it.
    private static func assignment(_ variable: ModKeyBinding.Variable) -> String {
        variable.name + " = " + variable.values.joined(separator: ", ")
    }

    /// "Summer/Alice.ini [KeySwap]".
    private static func location(_ key: ModKeyBinding) -> String {
        key.file + " [" + key.section + "]"
    }

    /// The user's or agent's note, the INI's comment, or the section's name.
    private func title(_ key: ModKeyBinding) -> String {
        if let note = keyNotes[key.id]?.trimmingCharacters(in: .whitespaces), !note.isEmpty { return note }
        if let comment = key.comment { return comment }
        var name = key.section
        if name.lowercased().hasPrefix("key") { name = String(name.dropFirst(3)) }
        var words = ""
        for (index, character) in name.enumerated() {
            if character == "_" || character == "-" {
                words.append(" ")
                continue
            }
            if index > 0, character.isUppercase, let last = words.last, last.isLowercase { words.append(" ") }
            words.append(character)
        }
        let trimmed = words.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? key.section : trimmed
    }

    private func stateDescription(_ key: ModKeyBinding) -> String {
        switch key.type {
        case "toggle": String(localized: "Turns on and off")
        case "hold": String(localized: "On while held")
        case "cycle":
            String(localized: "Cycles through \(key.states) settings", comment: "Mod key detail; the argument is a count")
        default: String(localized: "Sets one setting")
        }
    }

    // MARK: - Saving

    /// Saves a moment after the last change, so typing doesn't write on every key.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await save()
            saveTask = nil
        }
    }

    private func save() async {
        guard pending else { return }
        saveError = await model.saveModInfo(draft, modID: mod.id, gameID: gameID)
        onSaved()
    }
}

/// A tag beside a mod: the user's or the agent's, or one MacGacha sets.
struct ModTagLabel: View {
    let text: String
    let automatic: Bool
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 3) {
            Text(verbatim: text)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 7, weight: .bold))
                }
                .buttonStyle(.plain)
                .help("Remove Tag")
            }
        }
        .font(.caption2)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(automatic ? AnyShapeStyle(Color.accentColor.opacity(0.18))
            : AnyShapeStyle(.quaternary)))
        .foregroundStyle(automatic ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
    }
}

/// Lays views out in rows, wrapping to the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            row = max(row, size.height)
        }
        return CGSize(width: widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += row + spacing
                row = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// Records the next key combination pressed in the app, for binding a mod
/// key. Esc cancels; Command combinations are left to the menus, since the
/// game has no Command key.
@MainActor @Observable
final class ModKeyRecorder {
    private(set) var recordingID: String?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var onRecord: ((String) -> Void)?

    func start(_ id: String, onRecord: @escaping (String) -> Void) {
        stop()
        recordingID = id
        self.onRecord = onRecord
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode
            let flags = event.modifierFlags.rawValue
            let handled = MainActor.assumeIsolated { self?.handle(code: code, flags: flags) ?? false }
            return handled ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recordingID = nil
        onRecord = nil
    }

    private func handle(code: UInt16, flags: UInt) -> Bool {
        guard recordingID != nil else { return false }
        let modifiers = NSEvent.ModifierFlags(rawValue: flags)
        if modifiers.contains(.command) { return false }
        // Esc
        if code == 0x35 {
            stop()
            return true
        }
        guard let combination = ModKeyNames.combination(keyCode: code, control: modifiers.contains(.control),
            option: modifiers.contains(.option), shift: modifiers.contains(.shift)) else {
            NSSound.beep()
            return true
        }
        let callback = onRecord
        stop()
        callback?(combination)
        return true
    }
}
