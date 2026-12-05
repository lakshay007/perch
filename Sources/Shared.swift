import Foundation

let kBundleID = "io.github.lakshay007.perch"

enum Paths {
    static let base = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Perch", isDirectory: true)
    static let sessions = base.appendingPathComponent("sessions", isDirectory: true)

    static func sessionFile(_ id: String) -> URL {
        let safe = String(id.map { ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" })
        return sessions.appendingPathComponent(safe + ".json")
    }
}

enum SessionStatus: String, Codable {
    case idle
    case working
    case needsInput = "needs_input"
    case done
}

/// One Claude Code session, as written by the hook and read by the widget.
struct SessionRecord: Codable, Identifiable, Equatable {
    var id: String
    var status: SessionStatus
    var cwd: String
    var detail: String
    var prompt: String
    var updatedAt: Double
    var statusSince: Double
    var workStartedAt: Double?
    var lastDuration: Double?
    var pid: Int32
    var tty: String?
    var appBundleId: String?
    var transcriptPath: String?
    /// Set by the widget only: a finished session the user has already looked at.
    var seen: Bool?

    var project: String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? "Claude" : name
    }

    static func fresh(id: String, cwd: String, now: Double) -> SessionRecord {
        SessionRecord(id: id, status: .idle, cwd: cwd, detail: "Ready", prompt: "",
                      updatedAt: now, statusSince: now, workStartedAt: nil, lastDuration: nil,
                      pid: 0, tty: nil, appBundleId: nil, transcriptPath: nil, seen: nil)
    }
}

enum SessionFiles {
    static func load(_ url: URL) -> SessionRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SessionRecord.self, from: data)
    }

    static func save(_ rec: SessionRecord) {
        try? FileManager.default.createDirectory(at: Paths.sessions, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(rec) else { return }
        try? data.write(to: Paths.sessionFile(rec.id), options: .atomic)
    }

    static func loadAll() -> [SessionRecord] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: Paths.sessions, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.compactMap(load)
    }

    static func remove(id: String) {
        try? FileManager.default.removeItem(at: Paths.sessionFile(id))
    }
}

/// Reads the tail of a Claude Code transcript (.jsonl).
enum Transcript {
    static func tailEntries(_ path: String, maxBytes: UInt64) -> [[String: Any]] {
        guard let fh = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        let start = size > maxBytes ? size - maxBytes : 0
        try? fh.seek(toOffset: start)
        guard let data = try? fh.readToEnd() else { return [] }
        var lines = data.split(separator: UInt8(ascii: "\n"))
        if start > 0, !lines.isEmpty { lines.removeFirst() } // first line is probably partial
        return lines.compactMap { (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any] }
    }

    static func lastAssistantText(_ path: String) -> String? {
        for entry in tailEntries(path, maxBytes: 262_144).reversed() {
            guard entry["type"] as? String == "assistant",
                  let msg = entry["message"] as? [String: Any] else { continue }
            if let content = msg["content"] as? [[String: Any]] {
                let text = content
                    .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .joined(separator: " ")
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
            } else if let text = msg["content"] as? String, !text.isEmpty {
                return text
            }
        }
        return nil
    }

    /// True when the newest conversational entry is Claude Code's "[Request interrupted by user…]" marker.
    static func wasInterrupted(_ path: String) -> Bool {
        for entry in tailEntries(path, maxBytes: 65_536).reversed() {
            let type = entry["type"] as? String
            guard type == "user" || type == "assistant" else { continue }
            guard type == "user", let msg = entry["message"] as? [String: Any] else { return false }
            if let text = msg["content"] as? String { return text.contains("[Request interrupted by user") }
            if let parts = msg["content"] as? [[String: Any]] {
                return parts.contains { ($0["text"] as? String)?.contains("[Request interrupted by user") == true }
            }
            return false
        }
        return false
    }
}

extension String {
    /// Collapses whitespace and truncates with an ellipsis.
    func oneLine(_ max: Int) -> String {
        let s = split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return s.count > max ? String(s.prefix(max - 1)) + "…" : s
    }

    var strippedMarkdown: String {
        var s = self
        for token in ["**", "__", "`", "### ", "## ", "# "] {
            s = s.replacingOccurrences(of: token, with: "")
        }
        return s
    }
}
