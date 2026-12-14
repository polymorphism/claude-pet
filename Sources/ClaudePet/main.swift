import AppKit

// サブコマンド:
//   ClaudePet hook             Claude Code の hook から呼ばれ、標準入力のイベントを状態ファイルに書く
//   ClaudePet install-hooks    ~/.claude/settings.json に hook を登録する
//   ClaudePet uninstall-hooks  登録した hook を外す
//   ClaudePet login-item on|off|status  ログイン時の自動起動を切り替える・確かめる
// 引数なしなら常駐アプリとして起動する。
let arguments = CommandLine.arguments
if arguments.count > 1 {
    switch arguments[1] {
    case "hook":
        HookCLI.run()
        exit(0)
    case "install-hooks":
        exit(HooksInstaller.install() ? 0 : 1)
    case "uninstall-hooks":
        exit(HooksInstaller.uninstall() ? 0 : 1)
    case "login-item":
        exit(LoginItem.run(arguments.count > 2 ? arguments[2] : "status") ? 0 : 1)
    default:
        break
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
