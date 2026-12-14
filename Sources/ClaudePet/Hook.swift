import Foundation

/// Claude Code の hook として呼ばれる側。標準入力の JSON を読み、
/// セッションごとの状態ファイルを書き換えるだけで、標準出力には何も出さない
/// （UserPromptSubmit の標準出力は会話に差し込まれるため）。
enum HookCLI {
    static func run() {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let event = obj["hook_event_name"] as? String,
              let sessionId = obj["session_id"] as? String, !sessionId.isEmpty
        else { return }

        let cwd = obj["cwd"] as? String
        // ミニチャット自身が動かす Claude は Pet の状態に数えない。
        if let cwd, cwd.hasPrefix(Paths.chat.path) { return }

        Paths.ensure()
        let safeId = sessionId.replacingOccurrences(of: "/", with: "_")
        let file = Paths.sessions.appendingPathComponent(safeId + ".json")

        // 依頼文と開始時刻は、同じ依頼の間は前の記録から引き継ぐ。
        let previous = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SessionRecord.self, from: $0) }
        let now = Date().timeIntervalSince1970
        var prompt = previous?.prompt
        var startedAt = previous?.startedAt
        var detail: String?

        var agents = previous?.agents ?? []
        let transcriptPath = (obj["transcript_path"] as? String) ?? previous?.transcriptPath

        func save(_ record: SessionRecord) {
            var record = record
            record.agents = agents.isEmpty ? nil : agents
            record.transcriptPath = transcriptPath
            if let out = try? JSONEncoder().encode(record) {
                try? out.write(to: file, options: .atomic)
            }
        }

        // サブエージェントの開始・終了と、サブエージェントの中でのツール実行。
        // 親セッションの状態（作業中・完了など）は変えず、サブエージェントの一覧だけ書き換える。
        let agentId = obj["agent_id"] as? String
        let insideAgent = agentId != nil && (event == "PreToolUse" || event == "PostToolUse")
        if event == "SubagentStart" || event == "SubagentStop" || insideAgent {
            let id = agentId ?? "unknown"
            let type = obj["agent_type"] as? String
            switch event {
            case "SubagentStart":
                agents.removeAll { $0.id == id }
                agents.append(AgentInfo(id: id, type: type, startedAt: now, updatedAt: now))
            case "SubagentStop":
                if agentId != nil {
                    agents.removeAll { $0.id == id }
                } else if !agents.isEmpty {
                    agents.removeFirst()
                }
            default:
                var info = agents.first { $0.id == id }
                    ?? AgentInfo(id: id, type: type, startedAt: now, updatedAt: now)
                info.updatedAt = now
                info.tool = event == "PreToolUse" ? obj["tool_name"] as? String : nil
                info.detail = event == "PreToolUse" ? toolDetail(obj["tool_input"] as? [String: Any]) : nil
                agents.removeAll { $0.id == id }
                agents.append(info)
            }
            save(previous ?? SessionRecord(
                sessionId: sessionId, state: .running, cwd: cwd, message: nil, tool: nil, updatedAt: now))
            return
        }

        let state: PetState
        var message: String?
        var tool: String?
        switch event {
        case "SessionStart":
            state = .greeting
        case "UserPromptSubmit":
            state = .running
            prompt = oneLine(obj["prompt"] as? String, limit: 600)
            startedAt = now
        case "PreToolUse":
            state = .running
            tool = obj["tool_name"] as? String
            detail = toolDetail(obj["tool_input"] as? [String: Any])
        case "PostToolUse":
            // ツールが終わった後は、次の手を考えている状態。
            state = .running
        case "Notification":
            // 「入力がないまま放置」の通知は、すでに完了を知らせているので状態を変えない。
            if (obj["notification_type"] as? String) == "idle_prompt" { return }
            state = .waiting
            message = obj["message"] as? String
        case "Stop":
            state = .done
            message = lastAnswer(obj)
        case "SessionEnd":
            // 完了直後に終了した場合（claude -p など）は、完了の通知を出せるよう記録を残す。
            // 残した記録は期限切れで無視され、後でアプリが片付ける。
            if let data = try? Data(contentsOf: file),
               let last = try? JSONDecoder().decode(SessionRecord.self, from: data),
               last.state == .done, Date().timeIntervalSince1970 - last.updatedAt < 10 {
                return
            }
            try? FileManager.default.removeItem(at: file)
            return
        default:
            return
        }

        var record = SessionRecord(
            sessionId: sessionId, state: state, cwd: cwd, message: message, tool: tool, updatedAt: now)
        record.prompt = prompt
        record.startedAt = startedAt
        record.detail = detail
        save(record)
    }
}

extension HookCLI {
    /// 改行や連続する空白を詰めて 1 行にし、長ければ切る。
    static func oneLine(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let flat = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if flat.isEmpty { return nil }
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    /// ツールが何をしているかを表す短い文。説明 → ファイル名 → コマンド → 検索語 の順で探す。
    static func toolDetail(_ input: [String: Any]?) -> String? {
        guard let input else { return nil }
        if let text = oneLine(input["description"] as? String, limit: 60) { return text }
        if let path = input["file_path"] as? String, !path.isEmpty {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        for key in ["command", "pattern", "query", "url", "prompt"] {
            if let text = oneLine(input[key] as? String, limit: 60) { return text }
        }
        return nil
    }

    /// 完了時の Claude の最後の回答（長いものは先頭だけ）。取れなければ nil。
    static func lastAnswer(_ obj: [String: Any]) -> String? {
        var text = obj["last_assistant_message"] as? String ?? ""
        if text.isEmpty, let path = obj["transcript_path"] as? String {
            text = lastAnswerInTranscript(path) ?? ""
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(20000))
    }

    /// 会話記録（1 行 1 件の JSON）の末尾から、最後の assistant の文章を探す。
    private static func lastAnswerInTranscript(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let window: UInt64 = 400_000
        try? handle.seek(toOffset: size > window ? size - window : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        for line in lines.reversed() {
            guard let entry = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  (entry["type"] as? String) == "assistant",
                  (entry["isSidechain"] as? Bool) != true,
                  let message = entry["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]]
            else { continue }
            let text = content.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return nil
    }
}

/// ~/.claude/settings.json への hook の登録と解除。
enum HooksInstaller {
    static let events = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop", "SessionEnd",
        "SubagentStart", "SubagentStop",
    ]
    static var settingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    private static func isOurs(_ group: [String: Any]) -> Bool {
        guard let hooks = group["hooks"] as? [[String: Any]] else { return false }
        return hooks.contains { hook in
            guard let command = hook["command"] as? String else { return false }
            return command.contains("ClaudePet") && command.hasSuffix(" hook")
        }
    }

    private static func load() -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return [:] }
        guard let data = try? Data(contentsOf: settingsURL),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            print("settings.json を読めません。何も変更していません: \(settingsURL.path)")
            return nil
        }
        return root
    }

    private static func save(_ root: [String: Any]) -> Bool {
        let backup = settingsURL.deletingLastPathComponent().appendingPathComponent("settings.json.claude-pet.bak")
        // 控えは最初の 1 回だけ取る。登録し直すたびに上書きすると、登録前の状態が残らない。
        if FileManager.default.fileExists(atPath: settingsURL.path),
           !FileManager.default.fileExists(atPath: backup.path) {
            try? FileManager.default.copyItem(at: settingsURL, to: backup)
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return false }
        do {
            try FileManager.default.createDirectory(
                at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: settingsURL, options: .atomic)
            return true
        } catch {
            print("書き込みに失敗しました: \(error.localizedDescription)")
            return false
        }
    }

    /// hook を外した設定を返す。形が想定と違う項目があれば nil。
    private static func stripped(_ root: [String: Any]) -> (root: [String: Any], hooks: [String: Any])? {
        var hooks: [String: Any] = [:]
        if let existing = root["hooks"] {
            guard let dict = existing as? [String: Any] else {
                print("settings.json の hooks が想定外の形です。何も変更していません。")
                return nil
            }
            hooks = dict
        }
        for event in events {
            guard let value = hooks[event] else { continue }
            guard var groups = value as? [[String: Any]] else {
                print("settings.json の hooks.\(event) が想定外の形です。何も変更していません。")
                return nil
            }
            groups.removeAll(where: isOurs)
            if groups.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = groups }
        }
        return (root, hooks)
    }

    static func install() -> Bool {
        guard let exe = Bundle.main.executablePath, let loaded = load(),
              var (root, hooks) = stripped(loaded)
        else { return false }
        let command = "\"\(exe)\" hook"
        for event in events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            groups.append(["hooks": [["type": "command", "command": command, "timeout": 5]]])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        guard save(root) else { return false }
        print("hook を登録しました: \(command)")
        print("元の設定の控え: ~/.claude/settings.json.claude-pet.bak")
        return true
    }

    static func uninstall() -> Bool {
        guard let loaded = load(), let stripped = stripped(loaded) else { return false }
        var root = stripped.root
        let hooks = stripped.hooks
        if hooks.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = hooks }
        guard save(root) else { return false }
        print("hook を外しました。")
        return true
    }
}
