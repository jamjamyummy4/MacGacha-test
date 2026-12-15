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
    @Environment(\.controlActiveState) private var activeState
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
    /// The mod's settings, as the running game or the saved settings have them.
    @State private var settings: ModSettings?
    /// Values set here while the game runs, by setting ID, with when: if the
    /// game saves its own settings over one, the user is told.
    @State private var liveChanges: [String: (value: String, date: Date)] = [:]
    @State private var settingMessage: (text: String, isProblem: Bool)?
    @State private var newTag = ""
    @State private var addingTag = false
    @State private var saveTask: Task<Void, Never>?
    @State private var recorder = ModKeyRecorder()
    @State private var saveError: String?
    @State private var expandedSettings: Set<String> = []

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
                    if controls.keys.isEmpty && controls.persistent.isEmpty {
                        ModTagLabel(text: String(localized: "Static"), automatic: true)
                            .help("Has no keys or settings: it looks the same whenever it's on")
                    } else {
                        ModTagLabel(text: String(localized: "Toggles"), automatic: true)
                            .help(Text("Can be changed in game. Keys: \(controls.keys.count), settings: \(Set(controls.persistent.map { ModControls.id(file: $0.file, variable: $0.name) }).count)",
                                comment: "Mod tag help; the arguments are counts"))
                    }
                }
                ForEach(tags.filter { !ModTagLabel.isAutomatic($0) }, id: \.self) { tag in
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
                .accessibilityLabel(Text("Description"))
                .help("A short description of the mod, shown in the inspector and searched by the Search field")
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
        // The loading lives on the first section, which is always on screen:
        // a Form builds later sections lazily and may cancel their tasks.
        .onChange(of: info) { _, new in
            // The agent (or another window) wrote new info: show it, unless
            // something typed here is waiting to be saved.
            guard !pending || saveTask == nil else { return }
            summary = new.summary
            tags = new.tags
            keyNotes = new.keyNotes
        }
        .task(id: filesKey) {
            let loaded = await model.modControls(mod.id, gameID: gameID)
            guard !Task.isCancelled else { return }
            controls = loaded
            await reloadSettings()
        }
        // While the game runs, follow what it saves (about once a minute when
        // something changes in game), so the values here stay true.
        .task(id: "\(filesKey)|\(settings?.isLive == true)|\(model.isRunningLaunchState(gameID))") {
            guard settings?.isLive == true || model.isRunningLaunchState(gameID) else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                await reloadSettings()
            }
        }
        Section {
            settingsRows
        } header: {
            Text("Settings")
        } footer: {
            settingsFooter
        }
        Section {
            keys
        } header: {
            Text("Keys")
        }
        // A sheet over the window (or another app) ends key recording, so a
        // key meant for it is never taken as the new binding.
        .onChange(of: activeState) { _, state in
            if state != .key { recorder.stop() }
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
            .accessibilityLabel(Text("What it does"))
            .help("Your note on what this key does; it shows under the key's name")
            Text(stateDescription(key)).font(.caption).foregroundStyle(.secondary)
            ForEach(key.variables, id: \.name) { variable in
                HStack {
                    Text(verbatim: Self.assignment(variable))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .help("The setting this key changes, and the values it steps through")
                    if let value = savedValue(file: key.file, variable: variable.name) {
                        Spacer()
                        Text("Saved value: \(value)", comment: "Mod key detail; the argument is a value")
                            .font(.caption).foregroundStyle(.secondary)
                            .help("The value the game saved. It's used instead of the INI's starting value; change it under Settings.")
                    }
                }
            }
            if let condition = key.condition {
                Text("Works only while: \(condition)", comment: "Mod key detail; the argument is a 3DMigoto condition")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("3DMigoto checks this before the key does anything. Usually another setting must be on, or the character must be on screen.")
            }
            if !key.otherKeys.isEmpty {
                Text("Also works with: \(key.otherKeys.map(ModKeyNames.display).joined(separator: ", "))",
                    comment: "Mod key detail; the argument is a list of keys or controller buttons")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("More key lines in the INI, often a controller button. Rebinding changes only the keyboard key.")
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
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title(key)).lineLimit(2)
                    if let note = note(key.id) {
                        Text(verbatim: note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                // The note is already shown under the name; a tooltip only
                // helps when it is cut short, and repeating the name would
                // make VoiceOver read it twice.
                .help(Text(verbatim: note(key.id) ?? ""))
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
            } else if activeState == .key {
                // Not behind a sheet or in a window that isn't in front.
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
        .help(editable ? String(localized: "Click, then press the new key. Esc cancels.")
            : String(localized: "This file isn't plain text, so MacGacha won't change it."))
    }

    /// "$swapvar = 0, 1, 2", as the INI has it.
    private static func assignment(_ variable: ModKeyBinding.Variable) -> String {
        variable.name + " = " + variable.values.joined(separator: ", ")
    }

    /// "Summer/Alice.ini [KeySwap]".
    private static func location(_ key: ModKeyBinding) -> String {
        key.file + " [" + key.section + "]"
    }

    /// The INI's comment, or the section's name. The user's or agent's note
    /// shows under it (`note(_:)`).
    private func title(_ key: ModKeyBinding) -> String {
        if let comment = key.comment { return comment }
        var name = key.section
        if name.lowercased().hasPrefix("key") { name = String(name.dropFirst(3)) }
        return Self.words(name, fallback: key.section)
    }

    /// "Swap_Hair" → "Swap hair", "jacketOn" → "Jacket on", "showUIButton"
    /// → "Show UI button": sentence case, acronyms kept.
    static func words(_ name: String, fallback: String) -> String {
        var parts: [String] = [], current = ""
        let characters = Array(name)
        for (index, character) in characters.enumerated() {
            if character == "_" || character == "-" || character == " " {
                if !current.isEmpty { parts.append(current); current = "" }
                continue
            }
            if let last = current.last, character.isUppercase,
               last.isLowercase || last.isNumber
                || last.isUppercase && index + 1 < characters.count && characters[index + 1].isLowercase {
                parts.append(current); current = ""
            }
            current.append(character)
        }
        if !current.isEmpty { parts.append(current) }
        guard let first = parts.first else { return fallback }
        let rest = parts.dropFirst().map { word in
            if acronyms.contains(word.lowercased()) { return word.uppercased() }
            return word.count > 1 && word.allSatisfy { $0.isUppercase || $0.isNumber } ? word : word.lowercased()
        }
        let lead = acronyms.contains(first.lowercased()) ? first.uppercased() : first.prefix(1).uppercased() + first.dropFirst()
        return ([lead] + rest).joined(separator: " ")
    }

    /// Words mod authors often write in lower case that read better as acronyms.
    private static let acronyms: Set<String> = ["ui", "gui", "hud", "hp", "fx", "vfx", "sfx", "rgb", "nsfw", "id"]

    /// The user's or agent's note for a key or setting, if any.
    private func note(_ id: String) -> String? {
        guard let note = keyNotes[id]?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else { return nil }
        return note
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

    // MARK: - Settings

    @ViewBuilder
    private var settingsRows: some View {
        if let settings {
            if settings.settings.isEmpty {
                Text("Nothing is kept between launches: the mod starts the same way every time.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(settings.settings) { setting in
                    settingRow(setting)
                }
            }
            if let adoptable = settings.adoptable {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings for this mod were saved under an earlier copy of it (\(adoptable.modID)). Values: \(adoptable.values).",
                        comment: "Mod settings; the arguments are an old mod ID and a count")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Use Those Settings") {
                        Task {
                            settingMessage = await model.adoptModSettings(mod.id, from: adoptable.modID, gameID: gameID)
                                .map { ($0, true) }
                            await reloadSettings()
                        }
                    }
                }
            }
            if let settingMessage {
                Label(settingMessage.text, systemImage: settingMessage.isProblem ? "exclamationmark.triangle.fill" : "keyboard")
                    .font(.caption)
                    .foregroundStyle(settingMessage.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder
    private var settingsFooter: some View {
        if settings?.isLive == true {
            Text("The game is running: a change goes straight into it. Press F10 (fn+F10) in game to load it; it's saved when the game closes.")
        } else if settings?.settings.isEmpty == false {
            Text("What the game saved for this mod (outfits, toggles, menu choices). A change is used from the next launch.")
        }
    }

    /// A setting's row. Not a DisclosureGroup: a control inside its label
    /// disappears from VoiceOver once the name is hidden, and with the name
    /// shown VoiceOver reads it twice. Here the chevron, the name and the
    /// control are separate, and the control alone carries the name.
    private func settingRow(_ setting: ModSetting) -> some View {
        let expanded = expandedSettings.contains(setting.id)
        let toggle = {
            withAnimation(.snappy(duration: 0.2)) {
                if expanded { expandedSettings.remove(setting.id) } else { expandedSettings.insert(setting.id) }
            }
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 12, height: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? String(localized: "Hide details") : String(localized: "Show details: your note, starting value and where it is"))
                .accessibilityLabel(Text("Details for \(title(setting))", comment: "Mod setting; the argument is the setting's name"))
                .accessibilityValue(expanded ? Text("Shown") : Text("Hidden"))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title(setting)).lineLimit(2)
                    if let note = note(setting.id) {
                        Text(verbatim: note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: toggle)
                .help(Text(verbatim: note(setting.id) ?? ""))
                // The control carries the setting's name for VoiceOver.
                .accessibilityHidden(true)
                Spacer(minLength: 6)
                settingControl(setting, note: note(setting.id))
            }
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("What it does", text: Binding(get: { keyNotes[setting.id] ?? "" }, set: {
                        keyNotes[setting.id] = $0
                        scheduleSave()
                    }), prompt: Text("What it changes, and what each value means"))
                    .accessibilityLabel(Text("What it does"))
                    .help("Your note on what this setting does; it shows under the setting's name")
                    if setting.value != setting.variable.value {
                        HStack {
                            Text("Starts at \(setting.variable.value) when nothing is saved", comment: "Mod setting; the argument is a value")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Use Starting Value") { change(setting, to: setting.variable.value) }
                                .controlSize(.small)
                                .help("Sets it back to the value the mod's INI starts with")
                        }
                    }
                    if !setting.keys.isEmpty {
                        Text("Keys that change it: \(setting.keys.map { ModKeyNames.display($0.key) }.joined(separator: ", "))",
                            comment: "Mod setting; the argument is a list of keys")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(verbatim: Self.location(setting))
                        .font(.caption2.monospaced()).foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                }
                .padding(.leading, 20)
            }
        }
    }

    @ViewBuilder
    /// The setting's control. Its help is the user's note when there is one,
    /// else what the control takes.
    private func settingControl(_ setting: ModSetting, note: String?) -> some View {
        // The kind of control comes from the values the mod's INI uses (and
        // its starting value), not from the current value: otherwise typing
        // 1 into a field that only knew 0 would turn it into a switch.
        let known = setting.options.contains(where: { Double($0) == Double(setting.variable.value) })
            ? setting.options : setting.options + [setting.variable.value]
        let current = Double(setting.value)
        let options = known.contains(where: { Double($0) == current }) ? known : known + [setting.value]
        if Set(known.compactMap(Double.init)) == [0, 1], current == 0 || current == 1 {
            let isOn = Binding(get: { Double(setting.value) == 1 }, set: { change(setting, to: $0 ? "1" : "0") })
            let help = note.map { Text(verbatim: $0) } ?? Text("On (1) or off (0)")
            Toggle(title(setting), isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .help(help)
                // A mini switch with a hidden label exposes no press action,
                // so VoiceOver couldn't flip it; give it a plain checkbox's.
                // The representation replaces the switch's accessibility
                // entirely, so it needs the help again.
                .accessibilityRepresentation { Toggle(title(setting), isOn: isOn).help(help) }
        } else if known.count > 1, options.count <= 24 {
            Picker(title(setting), selection: Binding(get: {
                options.first { Double($0) == current } ?? setting.value
            }, set: { change(setting, to: $0) })) {
                ForEach(options, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .help(note.map { Text(verbatim: $0) }
                ?? Text("The values the mod uses. Write what each means under the setting's details."))
        } else {
            SettingValueField(name: title(setting), value: setting.value, note: note) { change(setting, to: $0) }
        }
    }

    /// "Mod.ini [Constants] $swapvar".
    private static func location(_ setting: ModSetting) -> String {
        setting.variable.file + " [Constants] " + setting.variable.name
    }

    private func title(_ setting: ModSetting) -> String {
        Self.words(String(setting.variable.name.dropFirst()), fallback: setting.variable.name)
    }

    /// The saved (or running game's) value of a variable, if it has one.
    private func savedValue(file: String, variable: String) -> String? {
        let id = ModControls.id(file: file, variable: variable)
        return settings?.settings.first { $0.id == id && $0.isSaved }?.value
    }

    private func reloadSettings() async {
        guard let loaded = await model.modSettings(mod.id, gameID: gameID), !Task.isCancelled else { return }
        // The game saved its own value over one set here: say so once.
        for (id, change) in liveChanges where loaded.isLive {
            guard let now = loaded.settings.first(where: { $0.id == id }) else { continue }
            if Double(now.value) == Double(change.value) {
                if Date().timeIntervalSince(change.date) > 180 { liveChanges[id] = nil }
            } else {
                liveChanges[id] = nil
                settingMessage = (String(localized: "The game saved its own settings over “\(title(now))” (it was also changed in game). Set it again, then press F10.",
                    comment: "Mod setting warning; the argument is a setting"), true)
            }
        }
        if !loaded.isLive { liveChanges = [:] }
        settings = loaded
    }

    private func change(_ setting: ModSetting, to value: String) {
        guard Double(value) != Double(setting.value) else { return }
        Task {
            switch await model.setModSetting(setting.id, to: value, modID: mod.id, gameID: gameID) {
            case .live:
                liveChanges[setting.id] = (value, Date())
                settingMessage = (String(localized: "Changed in the running game. Press F10 (fn+F10) in game to load it."), false)
            case .saved:
                settingMessage = (String(localized: "Saved. The game uses it from the next launch."), false)
            case .failed(let message):
                settingMessage = (message, true)
            }
            await reloadSettings()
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

/// A number typed in, applied on Return or when the field loses focus.
private struct SettingValueField: View {
    let name: String
    let value: String
    let note: String?
    let commit: (String) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(name: String, value: String, note: String?, commit: @escaping (String) -> Void) {
        self.name = name
        self.note = note
        self.value = value
        self.commit = commit
        _text = State(initialValue: value)
    }

    var body: some View {
        TextField(name, text: $text)
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(width: 70)
            .focused($focused)
            .onSubmit(apply)
            .onChange(of: focused) { _, focused in if !focused { apply() } }
            .onChange(of: value) { _, value in if !focused { text = value } }
            .help(note.map { Text(verbatim: $0) } ?? Text("A number. Press Return to use it."))
    }

    private func apply() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard Double(trimmed) != nil else {
            text = value
            NSSound.beep()
            return
        }
        commit(trimmed)
    }
}

/// A tag beside a mod: the user's or the agent's, or one MacGacha sets.
struct ModTagLabel: View {
    let text: String
    let automatic: Bool
    var onRemove: (() -> Void)?

    /// Tags MacGacha sets itself; the same tag from the user or the agent isn't shown twice.
    static func isAutomatic(_ tag: String) -> Bool {
        let folded = tag.trimmingCharacters(in: .whitespaces).lowercased()
        return ["toggles", "toggle", "static", String(localized: "Toggles").lowercased(),
            String(localized: "Static").lowercased()].contains(folded)
    }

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
