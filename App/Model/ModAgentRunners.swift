// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation
import LauncherCore
import ModSupport
import Security

/// Runs the user's own Claude Code (`claude -p`) once, with the briefing on
/// standard input, in an empty temporary folder, with its file, shell and
/// web tools turned off: it only reads the briefing and answers. Uses
/// Claude Code's own sign-in; MacGacha never sees it.
enum ClaudeCodeAgent {
    /// Where the native installer puts `claude`, shown as a hint.
    static let usualPath = "~/.local/bin/claude"

    /// The `claude` command: the path set in Mod Manager, or the usual install places.
    static func locate() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = []
        if let custom = UserDefaults.standard.string(forKey: ModManagerPreferences.claudePathKey), !custom.isEmpty {
            candidates.append((custom as NSString).expandingTildeInPath)
        }
        candidates += ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude", "\(home)/.npm-global/bin/claude", "\(home)/.bun/bin/claude",
            "\(home)/.volta/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    static func run(_ briefing: ModAgentBriefing) async throws -> String {
        guard let executable = locate() else {
            throw ModAgentError(String(localized: "Claude Code isn't installed where MacGacha looks. Install it, or set its path in Mod Manager's agent settings."))
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacGacha-Agent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let job = AgentProcess()
        let process = job.process
        process.executableURL = executable
        process.currentDirectoryURL = folder
        process.arguments = ["-p", "--output-format", "json", "--max-turns", "1",
            "--disallowedTools", "Bash", "Edit", "Write", "MultiEdit", "NotebookEdit", "Read", "Glob", "Grep",
            "WebFetch", "WebSearch", "Task"]
        var environment = ProcessInfo.processInfo.environment
        // An app started from Finder has a short PATH; npm installs need node.
        let extra = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
        environment["PATH"] = (extra + [environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        process.environment = environment
        process.standardInput = job.input
        process.standardOutput = job.output
        process.standardError = job.errors
        let prompt = Data(briefing.combined.utf8)

        let result: (status: Int32, output: Data, errors: Data) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try job.process.run()
                    } catch {
                        continuation.resume(throwing: error)
                        return
                    }
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global().async {
                        job.out = job.output.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global().async {
                        job.err = job.errors.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    job.input.fileHandleForWriting.write(prompt)
                    try? job.input.fileHandleForWriting.close()
                    // Ten minutes at most; the readers finish once it exits.
                    if group.wait(timeout: .now() + .seconds(600)) == .timedOut { job.process.terminate() }
                    job.process.waitUntilExit()
                    group.wait()
                    continuation.resume(returning: (job.process.terminationStatus, job.out, job.err))
                }
            }
        } onCancel: {
            job.terminate()
        }
        guard !Task.isCancelled else { throw LauncherError.cancelled }
        let text = String(decoding: result.output, as: UTF8.self)
        // `--output-format json`: {"type": "result", "is_error": …, "result": "<answer>"}.
        if let object = try? JSONSerialization.jsonObject(with: result.output) as? [String: Any] {
            let answer = object["result"] as? String ?? ""
            if object["is_error"] as? Bool == true || result.status != 0 {
                throw ModAgentError(String(localized: "Claude Code stopped with an error: \(String(answer.prefix(300)))",
                    comment: "Mod agent error; the argument is Claude Code's message"))
            }
            return answer
        }
        guard result.status == 0 else {
            let detail = String(decoding: result.errors.suffix(400), as: UTF8.self)
            throw ModAgentError(String(localized: "Claude Code stopped with an error: \(detail)",
                comment: "Mod agent error; the argument is Claude Code's message"))
        }
        return text
    }
}

/// The child process and its pipes, handed between the reading threads.
/// Each field is written by one thread before `DispatchGroup` hands it on.
private final class AgentProcess: @unchecked Sendable {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    let errors = Pipe()
    var out = Data()
    var err = Data()

    func terminate() {
        if process.isRunning { process.terminate() }
    }
}

/// One request to the Claude Messages API with the user's own key. Sends the
/// briefing only (names, INI section names and, for fixes, INI text), never
/// textures, models or anything outside the mods asked about.
enum ClaudeAPIAgent {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    static func run(_ briefing: ModAgentBriefing, key: String, model: String) async throws -> String {
        guard let schema = try JSONSerialization.jsonObject(with: Data(ModAgentPlan.schemaJSON.utf8)) as? [String: Any]
        else { throw LauncherError.io("Agent schema is invalid") }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": briefing.instructions,
            "messages": [["role": "user", "content": briefing.library] as [String: Any]],
            "output_config": ["effort": "medium", "format": ["type": "json_schema", "schema": schema] as [String: Any]]
                as [String: Any],
        ]
        var request = URLRequest(url: endpoint, timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        // On a safety decline, the API answers with a fallback model instead
        // of stopping. Haiku has no server-side fallback.
        if model != ModAgentModel.haiku.rawValue {
            body["fallbacks"] = "default"
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 600
        configuration.timeoutIntervalForResource = 900
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = ((object["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(status)"
            if status == 401 {
                throw ModAgentError(String(localized: "The Claude API key was refused. Check it in the agent settings."))
            }
            throw ModAgentError(String(localized: "The Claude API returned an error: \(message)",
                comment: "Mod agent error; the argument is the API's message"))
        }
        switch object["stop_reason"] as? String {
        case "refusal":
            throw ModAgentError(String(localized: "Claude declined this request. Try fewer mods or different instructions."))
        case "max_tokens":
            throw ModAgentError(String(localized: "The plan was too long. Select fewer mods and try again."))
        default:
            break
        }
        let blocks = object["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw ModAgentError.unreadablePlan }
        return text
    }
}

/// An agent failure worded for the user. (`LauncherError.io` would be
/// shown as a generic file-access message.)
struct ModAgentError: Error, Equatable {
    let message: String

    init(_ message: String) { self.message = message }

    static var unreadablePlan: ModAgentError {
        ModAgentError(String(localized: "Claude's answer wasn't a plan MacGacha can read. Try again, or with fewer mods."))
    }
}

/// The user's Claude API key, in the login Keychain only.
enum ClaudeAPIKeychain {
    private static let service = "MacGacha Claude API key"
    private static let account = "mod-agent"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account]
    }

    static func load() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static var hasKey: Bool { load() != nil }

    @discardableResult
    static func save(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
