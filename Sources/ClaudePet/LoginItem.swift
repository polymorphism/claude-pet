import Foundation
import ServiceManagement

/// ログイン時の自動起動（macOS の「ログイン項目」への登録）。
/// アプリ本体（.app）として動いているときだけ登録できる。
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static var statusText: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "有効"
        case .requiresApproval: return "承認待ち（システム設定 > 一般 > ログイン項目 で許可が必要）"
        case .notRegistered: return "無効"
        case .notFound: return "登録できません（アプリとして起動していません）"
        @unknown default: return "不明"
        }
    }

    /// 失敗したら理由を返す。成功なら nil。
    static func set(_ on: Bool) -> String? {
        do {
            if on {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else {
                if SMAppService.mainApp.status != .notRegistered { try SMAppService.mainApp.unregister() }
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// コマンドラインからの操作。
    static func run(_ argument: String) -> Bool {
        var failure: String?
        switch argument {
        case "on": failure = set(true)
        case "off": failure = set(false)
        default: break
        }
        if let failure { print("失敗しました: \(failure)") }
        print("ログイン時の起動: \(statusText)")
        return failure == nil
    }
}
