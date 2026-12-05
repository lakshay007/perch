import AppKit
import Darwin
import Foundation

/// `Perch hook` — invoked by Claude Code hooks with the event JSON on stdin.
/// Updates the session's state file, then exits. Never prints, never fails.
enum Hook {
    static func run() -> Never {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        if let obj = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
           let sid = obj["session_id"] as? String,
           let event = obj["hook_event_name"] as? String {
            handle(event: event, sid: sid, obj: obj)
        }
        exit(0)
    }

    static func handle(event: String, sid: String, obj: [String: Any]) {
        if event == "SessionEnd" {
            SessionFiles.remove(id: sid)
            return
        }

        let now = Date().timeIntervalSince1970
        let cwd = obj["cwd"] as? String ?? FileManager.default.currentDirectoryPath
        let url = Paths.sessionFile(sid)
        var rec = SessionFiles.load(url) ?? .fresh(id: sid, cwd: cwd, now: now)
        rec.cwd = cwd

        // Locate the claude process (for liveness + jumping to its terminal tab).
        if rec.pid == 0 || kill(rec.pid, 0) != 0 {
            let (pid, tty) = ProcessTree.claudeProcess()
            rec.pid = pid
            rec.tty = tty
        }
        if let bid = hostAppBundleId() { rec.appBundleId = bid }

        // Events coming from a subagent shouldn't flip a finished/idle session back to "working".
        let fromSubagent = !((obj["agent_id"] as? String) ?? "").isEmpty
        let settled = rec.status == .done || rec.status == .idle

        var status = rec.status
        switch event {
        case "SessionStart":
            let source = obj["source"] as? String ?? "startup"
            if let tp = obj["transcript_path"] as? String { rec.transcriptPath = tp }
            if source != "compact" {
                status = .idle
                rec.detail = source == "resume" ? "Resumed" : "Ready"
                rec.workStartedAt = nil
            }

        case "UserPromptSubmit":
            if let tp = obj["transcript_path"] as? String { rec.transcriptPath = tp }
            status = .working
            rec.workStartedAt = now
            rec.prompt = (obj["prompt"] as? String ?? "").oneLine(200)
            rec.detail = "Thinking…"

        case "PreToolUse":
            let tool = obj["tool_name"] as? String ?? ""
            let input = obj["tool_input"] as? [String: Any] ?? [:]
            if fromSubagent {
                guard rec.status == .working else { return }
                rec.detail = describeTool(tool, input)
            } else if tool == "AskUserQuestion" {
                status = .needsInput
                rec.detail = firstQuestion(input) ?? "Claude has a question for you"
            } else if tool == "ExitPlanMode" {
                status = .needsInput
                rec.detail = "Plan ready for your review"
            } else {
                status = .working
                rec.detail = describeTool(tool, input)
                if rec.workStartedAt == nil { rec.workStartedAt = now }
            }

        case "PermissionRequest":
            let tool = obj["tool_name"] as? String ?? "a tool"
            if tool == "AskUserQuestion" || tool == "ExitPlanMode" { return } // handled in PreToolUse
            status = .needsInput
            rec.detail = "Permission needed · \(describeTool(tool, obj["tool_input"] as? [String: Any] ?? [:]))"

        case "PostToolUse", "PostToolUseFailure", "PermissionDenied":
            if settled && (fromSubagent || rec.workStartedAt == nil) { return }
            if rec.status == .needsInput { rec.detail = "Thinking…" }
            status = .working

        case "Notification":
            let type = obj["notification_type"] as? String ?? ""
            let message = obj["message"] as? String ?? ""
            let attentionTypes: Set<String> = ["permission_prompt", "elicitation_dialog",
                                               "elicitation_url_dialog", "agent_needs_input"]
            if type.isEmpty {
                // Older Claude Code: guess from the text. The 60s idle reminder is not news.
                if message.lowercased().contains("waiting for your input") { return }
            } else if !attentionTypes.contains(type) {
                return
            }
            // PermissionRequest already set a more specific message.
            if type == "permission_prompt" && rec.status == .needsInput { return }
            status = .needsInput
            rec.detail = message.isEmpty ? "Claude needs your attention" : message.oneLine(200)

        case "Elicitation":
            status = .needsInput
            rec.detail = "An MCP server is asking for input"

        case "Stop":
            if let tp = obj["transcript_path"] as? String { rec.transcriptPath = tp }
            status = .done
            if let start = rec.workStartedAt { rec.lastDuration = now - start }
            rec.workStartedAt = nil
            let last = (obj["last_assistant_message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? rec.transcriptPath.flatMap(Transcript.lastAssistantText)
            rec.detail = last.map { $0.strippedMarkdown.oneLine(220) } ?? "Finished"

        case "StopFailure":
            status = .done
            if let start = rec.workStartedAt { rec.lastDuration = now - start }
            rec.workStartedAt = nil
            rec.detail = "Stopped with an error"

        case "PreCompact":
            guard rec.status == .working else { return }
            rec.detail = "Compacting conversation…"

        default:
            return
        }

        if status != rec.status { rec.statusSince = now }
        rec.status = status
        rec.updatedAt = now
        SessionFiles.save(rec)

        if event == "SessionStart" || event == "UserPromptSubmit" { ensureAppRunning() }
    }

    // MARK: - Helpers

    static func describeTool(_ tool: String, _ input: [String: Any]) -> String {
        func str(_ key: String) -> String? {
            guard let s = input[key] as? String, !s.isEmpty else { return nil }
            return s
        }
        func file(_ key: String) -> String { str(key).map { ($0 as NSString).lastPathComponent } ?? "file" }

        switch tool {
        case "Bash":
            if let d = str("description") { return d.oneLine(90) }
            return "$ " + (str("command") ?? "").oneLine(80)
        case "Read": return "Reading \(file("file_path"))"
        case "Edit", "MultiEdit": return "Editing \(file("file_path"))"
        case "Write": return "Writing \(file("file_path"))"
        case "NotebookEdit": return "Editing \(file("notebook_path"))"
        case "Grep": return "Searching “\((str("pattern") ?? "").oneLine(50))”"
        case "Glob": return "Finding \((str("pattern") ?? "files").oneLine(50))"
        case "WebFetch":
            let host = str("url").flatMap { URL(string: $0)?.host } ?? "the web"
            return "Fetching \(host)"
        case "WebSearch": return "Searching the web: \((str("query") ?? "").oneLine(60))"
        case "Task", "Agent": return "Agent: \((str("description") ?? "working").oneLine(70))"
        case "TodoWrite": return "Updating the todo list"
        case "Skill": return "Using skill \(str("skill") ?? "")"
        default:
            if tool.hasPrefix("mcp__") {
                let parts = tool.components(separatedBy: "__").filter { !$0.isEmpty }
                if parts.count >= 3 { return "\(parts[2]) · \(parts[1])" }
            }
            return tool.isEmpty ? "Working" : "Using \(tool)"
        }
    }

    static func firstQuestion(_ input: [String: Any]) -> String? {
        guard let qs = input["questions"] as? [[String: Any]],
              let q = qs.first?["question"] as? String, !q.isEmpty else { return nil }
        return q.oneLine(200)
    }

    /// The app hosting the terminal Claude runs in (Terminal, iTerm2, VS Code, …).
    static func hostAppBundleId() -> String? {
        let env = ProcessInfo.processInfo.environment
        if let b = env["__CFBundleIdentifier"], !b.isEmpty, b != kBundleID { return b }
        switch env["TERM_PROGRAM"] ?? "" {
        case "Apple_Terminal": return "com.apple.Terminal"
        case "iTerm.app": return "com.googlecode.iterm2"
        case "ghostty": return "com.mitchellh.ghostty"
        case "WezTerm": return "com.github.wez.wezterm"
        case "WarpTerminal": return "dev.warp.Warp-Stable"
        case "vscode": return "com.microsoft.VSCode"
        case "Hyper": return "co.zeit.hyper"
        case "Tabby": return "org.tabby"
        default: return nil
        }
    }

    /// Starts the widget if the hook binary lives in an app bundle and the app isn't running.
    static func ensureAppRunning() {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app",
              NSRunningApplication.runningApplications(withBundleIdentifier: kBundleID).isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", bundle.path]
        try? p.run()
        p.waitUntilExit()
    }
}

/// Walks up from the hook process to find the claude process and its terminal.
enum ProcessTree {
    static let wrappers: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env", "login",
                                        "-sh", "-bash", "-zsh", "nice", "nohup", "timeout"]

    static func info(_ pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    static func name(_ k: kinfo_proc) -> String {
        var comm = k.kp_proc.p_comm
        return withUnsafeBytes(of: &comm) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    static func claudeProcess() -> (pid_t, String?) {
        var pid = getppid()
        for _ in 0..<10 {
            guard pid > 1, let k = info(pid) else { break }
            if !wrappers.contains(name(k)) {
                return (pid, ttyPath(k.kp_eproc.e_tdev))
            }
            pid = k.kp_eproc.e_ppid
        }
        return (getppid(), nil)
    }

    static func ttyPath(_ dev: dev_t) -> String? {
        guard dev != -1, let p = devname(dev, S_IFCHR) else { return nil }
        let s = String(cString: p)
        return (s.isEmpty || s.hasPrefix("?")) ? nil : "/dev/" + s
    }
}
