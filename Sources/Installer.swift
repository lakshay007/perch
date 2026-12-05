import Foundation

/// Adds/removes Perch's hooks in ~/.claude/settings.json, leaving everything else intact.
enum Installer {
    static let settingsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/settings.json")
    static let backupURL = settingsURL.deletingLastPathComponent()
        .appendingPathComponent("settings.json.perch-backup")

    static let events = [
        "SessionStart", "SessionEnd", "UserPromptSubmit",
        "PreToolUse", "PermissionRequest", "PostToolUse", "PostToolUseFailure", "PermissionDenied",
        "Notification", "Elicitation", "Stop", "StopFailure", "PreCompact",
    ]
    static let toolEvents: Set<String> = ["PreToolUse", "PermissionRequest", "PostToolUse",
                                          "PostToolUseFailure", "PermissionDenied"]
    static let marker = "Perch.app/Contents/MacOS/Perch"

    static func install() -> Int32 {
        guard let exe = Bundle.main.executablePath, exe.contains(".app/") else {
            fputs("install-hooks must be run from the installed Perch.app binary\n", stderr)
            return 1
        }
        do {
            var root = try readSettings()
            var hooks = root["hooks"] as? [String: Any] ?? [:]
            for event in events {
                var groups = stripOurs(hooks[event] as? [[String: Any]] ?? [])
                var entry: [String: Any] = [
                    "hooks": [["type": "command", "command": "'\(exe)' hook", "timeout": 10]],
                ]
                if toolEvents.contains(event) { entry["matcher"] = "*" }
                groups.append(entry)
                hooks[event] = groups
            }
            root["hooks"] = hooks
            try write(root)
            print("✓ Perch hooks installed in \(settingsURL.path)")
            return 0
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    static func uninstall() -> Int32 {
        do {
            var root = try readSettings()
            guard var hooks = root["hooks"] as? [String: Any] else { return 0 }
            for (event, value) in hooks {
                guard let groups = value as? [[String: Any]] else { continue }
                let kept = stripOurs(groups)
                hooks[event] = kept.isEmpty ? nil : kept
            }
            root["hooks"] = hooks.isEmpty ? nil : hooks
            try write(root)
            print("✓ Perch hooks removed from \(settingsURL.path)")
            return 0
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    /// Removes our hook commands; drops a group only if it held nothing but ours.
    static func stripOurs(_ groups: [[String: Any]]) -> [[String: Any]] {
        groups.compactMap { group in
            let hooks = group["hooks"] as? [[String: Any]] ?? []
            let kept = hooks.filter { !(($0["command"] as? String) ?? "").contains(marker) }
            if kept.count == hooks.count { return group }
            if kept.isEmpty { return nil }
            var g = group
            g["hooks"] = kept
            return g
        }
    }

    static func readSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return [:] }
        let data = try Data(contentsOf: settingsURL)
        if data.isEmpty { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "Perch", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "\(settingsURL.path) is not a JSON object"])
        }
        return obj
    }

    static func write(_ root: [String: Any]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Keep a copy of the settings as they were before Perch ever touched them.
        if fm.fileExists(atPath: settingsURL.path), !fm.fileExists(atPath: backupURL.path) {
            try fm.copyItem(at: settingsURL, to: backupURL)
        }
        let data = try JSONSerialization.data(withJSONObject: root,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: settingsURL, options: .atomic)
    }
}
