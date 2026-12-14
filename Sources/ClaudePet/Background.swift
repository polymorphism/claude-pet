import Darwin
import Foundation

/// あるセッションで、Claude の応答とは別に動いているもの。
struct Activity {
    /// 裏で動いているコマンドの数。
    var commands = 0
    /// 動いているサブエージェント（hook で把握したものと、記録ファイルの更新から見つけたもの）。
    var agents: [AgentInfo] = []

    var isEmpty: Bool { commands == 0 && agents.isEmpty }
}

/// Claude が応答を終えた後も動き続けているコマンドとサブエージェントを調べる。
enum BackgroundScanner {
    /// hook が終了を受け取り損ねたサブエージェントを、この秒数だけ動きがなければ終わったものとみなす。
    static let agentTimeout: Double = 10 * 60
    /// hook で把握していない記録ファイルは、この秒数以内に書き込みがあれば動いているとみなす。
    static let fileFreshness: Double = 90

    static func scan(_ sessions: [SessionRecord]) -> [String: Activity] {
        guard !sessions.isEmpty else { return [:] }
        var result: [String: Activity] = [:]
        for (id, count) in commandCounts(sessions) {
            result[id, default: Activity()].commands = count
        }
        for session in sessions {
            let agents = liveAgents(session)
            if !agents.isEmpty { result[session.sessionId, default: Activity()].agents = agents }
        }
        return result
    }

    // MARK: サブエージェント

    /// サブエージェントの記録ファイル（agent-<id>.jsonl）が置かれるフォルダ。
    private static func agentsDirectory(_ session: SessionRecord) -> URL? {
        if let path = session.transcriptPath, path.hasSuffix(".jsonl") {
            return URL(fileURLWithPath: String(path.dropLast(".jsonl".count))).appendingPathComponent("subagents")
        }
        // 会話記録の場所が分からないとき（hook 登録前から動いていたセッションなど）は、作業フォルダから組み立てる。
        guard let cwd = session.cwd, !cwd.isEmpty else { return nil }
        let folder = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects/\(folder)/\(session.sessionId)/subagents")
    }

    private static func liveAgents(_ session: SessionRecord) -> [AgentInfo] {
        let now = Date().timeIntervalSince1970
        var modified: [String: Double] = [:]
        if let dir = agentsDirectory(session),
           let files = try? FileManager.default.contentsOfDirectory(
               at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for file in files where file.pathExtension == "jsonl" && file.lastPathComponent.hasPrefix("agent-") {
                let id = String(file.deletingPathExtension().lastPathComponent.dropFirst("agent-".count))
                if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    modified[id] = date.timeIntervalSince1970
                }
            }
        }

        var live: [AgentInfo] = []
        var known = Set<String>()
        for agent in session.agents ?? [] {
            known.insert(agent.id)
            let lastSeen = max(agent.updatedAt, modified[agent.id] ?? 0)
            if now - lastSeen < agentTimeout { live.append(agent) }
        }
        for (id, time) in modified where !known.contains(id) && now - time < fileFreshness {
            live.append(AgentInfo(id: id, type: nil, startedAt: time, updatedAt: time))
        }
        return live.sorted { $0.startedAt < $1.startedAt }
    }

    // MARK: コマンド

    /// Claude Code が起動するシェルは、コマンドラインに `~/.claude/shell-snapshots/` を含む。
    /// どのセッションのものかは、次の順で決める。
    ///  1. コマンドラインにセッション ID が含まれていれば、そのセッション
    ///  2. プロセスの作業フォルダが、セッションの作業フォルダの中にあれば、そのセッション（いちばん深いもの）
    private static func commandCounts(_ sessions: [SessionRecord]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for (pid, command) in claudeShells() {
            if let hit = sessions.first(where: { command.contains($0.sessionId) }) {
                counts[hit.sessionId, default: 0] += 1
                continue
            }
            guard let dir = workingDirectory(of: pid) else { continue }
            let owner = sessions
                .filter { record in
                    guard let cwd = record.cwd, !cwd.isEmpty else { return false }
                    return dir == cwd || dir.hasPrefix(cwd.hasSuffix("/") ? cwd : cwd + "/")
                }
                .max { ($0.cwd?.count ?? 0) < ($1.cwd?.count ?? 0) }
            if let owner { counts[owner.sessionId, default: 0] += 1 }
        }
        return counts
    }

    private static func claudeShells() -> [(pid_t, String)] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axww", "-o", "pid=,command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        var shells: [(pid_t, String)] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard line.contains("/.claude/shell-snapshots/") else { continue }
            let trimmed = line.drop { $0 == " " }
            guard let space = trimmed.firstIndex(of: " "), let pid = pid_t(trimmed[..<space]) else { continue }
            shells.append((pid, String(trimmed[space...])))
        }
        return shells
    }

    private static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }
}
