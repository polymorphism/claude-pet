import Foundation

/// アプリが使うフォルダ。すべて ~/.claude-pet の下に置く。
enum Paths {
    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude-pet")
    /// セッションごとの状態ファイル（hook が書き、アプリが読む）
    static let sessions = root.appendingPathComponent("sessions")
    /// 取り込んだ Pet（pet.json + スプライトシート）
    static let pets = root.appendingPathComponent("pets")
    /// ミニチャットの作業フォルダ
    static let chat = root.appendingPathComponent("chat")

    static func ensure() {
        for dir in [sessions, pets, chat] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

enum PetState: String, Codable {
    case idle, greeting, done, failed, running, waiting

    /// 複数セッションがあるとき、数字の大きい状態を表示する。
    var priority: Int {
        switch self {
        case .idle: return 0
        case .greeting: return 1
        case .done: return 2
        case .failed: return 3
        case .running: return 4
        case .waiting: return 5
        }
    }

    /// 更新が止まってからこの秒数を過ぎた状態は無視する。
    var timeToLive: Double {
        switch self {
        case .idle: return 0
        case .greeting: return 4
        case .done, .failed: return 6
        case .running: return 15 * 60
        case .waiting: return 30 * 60
        }
    }
}

/// 動いているサブエージェント 1 件ぶんの記録。
struct AgentInfo: Codable {
    var id: String
    var type: String?
    var startedAt: Double
    var updatedAt: Double
    var tool: String? = nil
    var detail: String? = nil
}

struct SessionRecord: Codable {
    var sessionId: String
    var state: PetState
    var cwd: String?
    var message: String?
    var tool: String?
    var updatedAt: Double
    /// いまの依頼の冒頭（1 行にまとめたもの）。
    var prompt: String? = nil
    /// いまの依頼を受け取った時刻。
    var startedAt: Double? = nil
    /// 実行中のツールの中身（説明・ファイル名・コマンドの冒頭など）。
    var detail: String? = nil
    /// hook で開始を受け取り、まだ終了を受け取っていないサブエージェント。
    var agents: [AgentInfo]? = nil
    /// このセッションの会話記録の場所（サブエージェントの記録ファイルを探すのに使う）。
    var transcriptPath: String? = nil

    var projectName: String {
        guard let cwd, !cwd.isEmpty else { return "" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }
}
