// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore

extension ModSupportStore {
    /// Reconciles the on-disk library with the managed mod list. Folders copied
    /// into the library in Finder are adopted in place with a stable ID, while
    /// folders that are not safe mods stay untouched and are reported.
    ///
    /// A top-level folder with a `ModSupportConstants.modFolderMarker` file is
    /// a mod folder (one per character, say): each folder inside it is a mod.
    /// Any other top-level folder is one mod.
    static func refreshLibrary(layout: ModSupportLayout, fileOps: any FileOps) throws -> ModLibraryRefreshResult {
        let fs = try ContainedFileSystem(root: layout.root, fileOps: fileOps)
        var state = try loadState(layout: layout, fs: fs)
        try layout.ensureDirectories(fs, includeMods: state.modsDirectory == nil)
        let library = try libraryFileSystem(state: state, layout: layout, fileOps: fileOps)
        let listing = try library.contentsOfRootDirectoryReportingInvalid()

        struct Candidate {
            let folder: String
            let fileCount: Int
        }
        var candidates: [Candidate] = []
        var groups: [String] = []
        /// Groups whose listing failed: their mods are kept as they are.
        var unreadableGroups: Set<String> = []
        var skippedFiles: [String] = []
        var rejected = Set(listing.invalid.filter { !$0.hasPrefix(".") })
        var present = Set<String>()

        func consider(_ path: SafeRelativePath) throws {
            let folder = path.description
            guard let type = try library.itemType(at: path) else { return }
            switch type {
            case .directory:
                // Program files stay on disk but are never copied into a launch.
                let scan = try ModSupportFileSystem.scanTree(library, root: path,
                    validateModContent: true, limit: .mod, executables: .skip)
                guard scan.iniCount > 0 else {
                    rejected.insert(folder)
                    return
                }
                if skippedFiles.count < ModSupportSessionCompat.maximumListedProblems {
                    skippedFiles += scan.skipped.prefix(20).map { "\(folder)/\($0)" }
                }
                candidates.append(Candidate(folder: folder, fileCount: scan.files.count))
            case .regularFile:
                return
            case .other:
                rejected.insert(folder)
            }
        }

        for child in listing.paths {
            let name = child.components.last!
            if name.hasPrefix(".") { continue }
            present.insert(foldedName(name))
            do {
                if try isModFolderGroup(library, child) {
                    guard validateDisplayName(name) == name else {
                        rejected.insert(name)
                        continue
                    }
                    groups.append(name)
                    let inner: (paths: [SafeRelativePath], invalid: [String])
                    do {
                        inner = try library.contentsOfDirectoryReportingInvalid(at: child)
                    } catch LauncherError.cancelled {
                        throw LauncherError.cancelled
                    } catch {
                        unreadableGroups.insert(foldedName(name))
                        rejected.insert(name)
                        continue
                    }
                    rejected.formUnion(inner.invalid)
                    for path in inner.paths {
                        let leaf = path.components.last!
                        if leaf.hasPrefix(".") { continue }
                        present.insert(foldedName(path.description))
                        if state.isIgnored(path.description) { continue }
                        do {
                            try consider(path)
                        } catch LauncherError.cancelled {
                            throw LauncherError.cancelled
                        } catch {
                            rejected.insert(path.description)
                        }
                    }
                    continue
                }
                if state.isIgnored(name) { continue }
                try consider(child)
            } catch LauncherError.cancelled {
                throw LauncherError.cancelled
            } catch {
                rejected.insert(name)
            }
        }
        // An ignore lasts while its folder exists. Once the folder is gone, a
        // new folder with that name is a new mod and is discovered normally.
        let ignored = state.ignoredFolders?.filter { present.contains(foldedName($0)) }
        state.ignoredFolders = (ignored?.isEmpty ?? true) ? nil : ignored
        let originalFolders = state.folders
        state.folders = groups.isEmpty ? nil : groups

        let original = state.mods, originalIgnored = try loadState(layout: layout, fs: fs).ignoredFolders
        var remaining = original
        var matched: [String: ModSupportState.Mod] = [:]
        var reconciled: [ModSupportState.Mod] = []
        var added = 0
        var updated = 0
        var valid: [Candidate] = []
        for candidate in candidates {
            guard ModSupportState.isValidModPath(candidate.folder) else {
                rejected.insert(candidate.folder)
                continue
            }
            valid.append(candidate)
        }
        // Exact paths first, so a folder moved in Finder never takes the
        // identity of a mod whose folder is still where it was.
        for candidate in valid {
            if let index = remaining.firstIndex(where: { $0.folderPath == candidate.folder })
                ?? remaining.firstIndex(where: { foldedName($0.folderPath) == foldedName(candidate.folder) }) {
                matched[candidate.folder] = remaining.remove(at: index)
            }
        }
        let candidatePaths = Set(valid.map { foldedName($0.folder) })
        for candidate in valid where matched[candidate.folder] == nil {
            let folder = candidate.folder
            let leaf = modFolderName(folder)
            let group = modGroup(folder).map(foldedName)
            // A mod whose own folder is gone: moved to another mod folder in
            // Finder, or renamed to or from "DISABLED…", keeps its ID, on/off
            // choice and saved settings.
            let base = foldedName(nameWithoutDisabledPrefix(leaf))
            let gone = { (mod: ModSupportState.Mod) in !candidatePaths.contains(foldedName(mod.folderPath)) }
            if let index = remaining.firstIndex(where: { gone($0) && foldedName($0.folderName) == foldedName(leaf) })
                ?? remaining.firstIndex(where: { gone($0) && foldedName($0.name) == foldedName(leaf) })
                ?? remaining.firstIndex(where: { mod in
                    gone(mod) && mod.group.map(foldedName) == group
                        && foldedName(nameWithoutDisabledPrefix(mod.folderName)) == base
                }) {
                matched[folder] = remaining.remove(at: index)
            }
        }

        var names = Set<String>()
        var ids = Set(remaining.map(\.id))
        for mod in matched.values {
            names.insert(foldedName(mod.name))
            ids.insert(mod.id)
        }
        for mod in remaining { names.insert(foldedName(mod.name)) }
        for candidate in valid {
            let folder = candidate.folder
            let leaf = modFolderName(folder)
            if var mod = matched[folder] {
                let before = mod
                if mod.folderPath != folder {
                    // Only adding or removing "DISABLED" keeps the display name,
                    // and so does a move between mod folders.
                    let prefixOnly = foldedName(nameWithoutDisabledPrefix(before.folderName))
                        == foldedName(nameWithoutDisabledPrefix(leaf))
                    if foldedName(mod.name) == foldedName(before.folderName), !prefixOnly {
                        names.remove(foldedName(mod.name))
                        mod.name = uniqueModName(leaf, group: modGroup(folder), taken: names)
                        names.insert(foldedName(mod.name))
                    }
                    mod.folder = folder
                }
                mod.fileCount = candidate.fileCount
                if mod != before { updated += 1 }
                reconciled.append(mod)
                continue
            }
            let name = uniqueModName(leaf, group: modGroup(folder), taken: names)
            names.insert(foldedName(name))
            let baseID = stableModID(for: name)
            var id = baseID
            var suffix = 2
            while ids.contains(id) {
                id = "\(baseID)-\(suffix)"
                suffix += 1
            }
            ids.insert(id)
            // A discovery is not an enable action. This also keeps a renamed
            // disabled folder from silently returning enabled under a new ID.
            reconciled.append(.init(id: id, name: name, enabled: false,
                fileCount: candidate.fileCount, folder: folder))
            added += 1
        }

        // A scan failure is not evidence of removal: retain identity and opt-in
        // state so a repaired folder cannot silently become enabled again.
        let retained = remaining.filter { mod in
            rejected.contains(mod.folderPath)
                || mod.group.map { unreadableGroups.contains(foldedName($0)) } ?? false
        }
        reconciled.append(contentsOf: retained)
        // A retained mod's group stays listed so the state remains valid.
        for group in retained.compactMap(\.group) where !state.hasGroup(group) {
            state.folders = (state.folders ?? []) + [group]
        }
        state.mods = reconciled
        let changed = state.mods != original || state.ignoredFolders != originalIgnored
            || state.folders != originalFolders
        if changed { try saveState(state, layout: layout, fs: fs) }
        return ModLibraryRefreshResult(added: added, removed: remaining.count - retained.count, updated: updated,
            rejected: rejected.sorted(), changed: changed,
            skippedFiles: Array(skippedFiles.prefix(ModSupportSessionCompat.maximumListedProblems)))
    }

    /// A top-level directory holding the marker file.
    static func isModFolderGroup(_ library: ContainedFileSystem, _ path: SafeRelativePath) throws -> Bool {
        guard path.components.count == 1, try library.itemType(at: path) == .directory else { return false }
        let marker = try SafeRelativePath(path.description + "/" + ModSupportConstants.modFolderMarker)
        return try library.itemType(at: marker) == .regularFile
    }

    /// `name`, or "name (Folder)", or "name 2"… when another mod has it.
    static func uniqueModName(_ name: String, group: String?, taken: Set<String>) -> String {
        guard taken.contains(foldedName(name)) else { return name }
        if let group, let named = validateDisplayName("\(name) (\(group))"), !taken.contains(foldedName(named)) {
            return named
        }
        var suffix = 2
        while true {
            let candidate = "\(name) \(suffix)"
            if !taken.contains(foldedName(candidate)) { return candidate }
            suffix += 1
        }
    }
}
