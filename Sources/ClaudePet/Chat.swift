import Foundation

enum ChatError: LocalizedError {
    case claudeNotFound
    case launchFailed(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .claudeNotFound:
            return "claude コマンドが見つかりません（~/.local/bin などを探しました）。"
        case .launchFailed(let reason):
            return "claude を起動できませんでした: \(reason)"
        case .failed(let reason):
            return reason.isEmpty ? "応答を取得できませんでした。" : reason
        }
    }
}

/// ミニチャット。`claude -p` を 1 回ずつ起動する。
/// - 通常: Claude 側に会話が保存され、2 通目以降は `--resume` で引き継ぐ。
/// - 履歴に残さない: `--no-session-persistence` で保存させず、それまでのやりとりは
///   このアプリのメモリ上だけで持ち、毎回の質問に添えて渡す。
final class ChatRunner {
    private(set) var sessionId: String?
    /// 履歴に残さないモードでのやりとり。アプリを終了するかリセットすると消える。
    private var memory: [(question: String, answer: String)] = []

    func reset() {
        sessionId = nil
        memory = []
    }

    private func promptWithMemory(_ question: String) -> String {
        guard !memory.isEmpty else { return question }
        var text = "これまでのやりとり:\n"
        for turn in memory.suffix(12) {
            text += "\n質問: \(turn.question)\n回答: \(turn.answer)\n"
        }
        return text + "\n上のやりとりを踏まえて、次の質問に答えてください。\n\n質問: \(question)"
    }

    static func findClaude() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func ask(_ prompt: String, model: String, ephemeral: Bool, persona: String, completion: @escaping (Result<String, ChatError>) -> Void) {
        guard let exe = ChatRunner.findClaude() else {
            completion(.failure(.claudeNotFound))
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        var system = "この回答はデスクトップの小さな吹き出しに表示される。記号による装飾を使わず、短い平文で答える。日時の行は書かない。"
        if !persona.isEmpty {
            system += "\n\n次の口調・人格で話す（ほかの指示より優先する）:\n" + persona
        }
        var args = ["-p", "--output-format", "json", "--model", model, "--append-system-prompt", system]
        if ephemeral {
            // 会話を保存させないだけでなく、ツールと外部連携も切る。
            // ツールが使えると、Claude が自分のメモリのファイルに内容を書き残せてしまう。
            args += ["--no-session-persistence", "--strict-mcp-config", "--tools", ""]
        } else if let sessionId {
            args += ["--resume", sessionId]
        }
        let input = ephemeral ? promptWithMemory(prompt) : prompt
        process.arguments = args
        process.currentDirectoryURL = Paths.chat

        // Finder から起動したアプリは PATH が最小限なので補う。
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        process.environment = env

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<(String, String?), ChatError>
            do {
                try process.run()
                // 質問は引数ではなく標準入力で渡す（「-」で始まる文面を誤解させないため）。
                stdin.fileHandleForWriting.write(Data(input.utf8))
                try? stdin.fileHandleForWriting.close()
                let out = stdout.fileHandleForReading.readDataToEndOfFile()
                let err = stderr.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                result = ChatRunner.parse(out, stderr: err)
            } catch {
                result = .failure(.launchFailed(error.localizedDescription))
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let (text, session)):
                    if ephemeral {
                        self?.memory.append((prompt, text))
                    } else if let session {
                        self?.sessionId = session
                    }
                    completion(.success(text))
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    private static func parse(_ out: Data, stderr: Data) -> Result<(String, String?), ChatError> {
        let json = try? JSONSerialization.jsonObject(with: out)
        var object = json as? [String: Any]
        if object == nil, let list = json as? [[String: Any]] {
            object = list.last { ($0["type"] as? String) == "result" }
        }
        guard let object else {
            let detail = String(data: stderr.isEmpty ? out : stderr, encoding: .utf8) ?? ""
            return .failure(.failed(String(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))))
        }
        // 利用者の設定で付く日時だけの行は、吹き出しでは邪魔なので落とす。
        let text = (object["result"] as? String ?? "")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("🕐") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if (object["is_error"] as? Bool) == true {
            return .failure(.failed(text))
        }
        return .success((text, object["session_id"] as? String))
    }
}
