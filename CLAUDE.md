# CLAUDE.md

このリポジトリで作業する Claude Code 向けの手引き。応答・コメント・文書は日本語で書く。

## 概要

ClaudePet は、Claude の作業状況を知らせる macOS のデスクトップ常駐 Pet（Swift / AppKit、SwiftPM）。
Claude Code の hook が書く状態ファイルを読み、Pet の動き・吹き出し・音で知らせる。機能の一覧は [README.md](README.md)。

## コマンド

```bash
swift build -c release      # ビルドだけ（素早い確認用）
./scripts/build-app.sh      # build/ClaudePet.app を作る
./scripts/install.sh        # ~/Applications に置き、hook を登録して起動する
```

- `install.sh` は `~/.claude/settings.json` を書き換える。利用者の了承なしに実行しない。
- コードだけ入れ替えるときは、hook の再登録は要らない（hook の種類を増やしたときだけ `install-hooks` をやり直す）。

```bash
pkill -x ClaudePet; rm -rf ~/Applications/ClaudePet.app && cp -R build/ClaudePet.app ~/Applications/ && open ~/Applications/ClaudePet.app
```

## 構成

1 つの実行ファイルが、常駐アプリと hook の両方を兼ねる（[main.swift](Sources/ClaudePet/main.swift) が引数で分ける）。

| ファイル | 役割 |
|----------|------|
| [Hook.swift](Sources/ClaudePet/Hook.swift) | `ClaudePet hook`。標準入力の hook イベントを状態ファイルに書く。hook の登録・解除もここ |
| [Store.swift](Sources/ClaudePet/Store.swift) | 置き場所（`~/.claude-pet/`）と、状態ファイルの形（`SessionRecord` / `AgentInfo`） |
| [Background.swift](Sources/ClaudePet/Background.swift) | 応答を終えた後も動くコマンドとサブエージェントの検知 |
| [AppDelegate.swift](Sources/ClaudePet/AppDelegate.swift) | 0.5 秒ごとの監視、状態の重ね合わせ、吹き出し、メニュー、設定 |
| [Views.swift](Sources/ClaudePet/Views.swift) | 浮遊パネル、Pet の描画とコマ送り、吹き出し |
| [Pet.swift](Sources/ClaudePet/Pet.swift) | スプライトシートの読み込みと、内蔵 Pet の描画 |
| [LoginItem.swift](Sources/ClaudePet/LoginItem.swift) | ログイン時の自動起動（ログイン項目への登録） |
| [Chat.swift](Sources/ClaudePet/Chat.swift) | ミニチャット（`claude -p` の起動） |

データの流れ: hook → `~/.claude-pet/sessions/<session>.json` → `AppDelegate.poll()` → 動き・吹き出し。
設定は UserDefaults（`dev.local.ClaudePet`）。

## 守ること

- **hook は標準出力に何も出さない。** UserPromptSubmit の標準出力は会話に差し込まれる。失敗しても黙って終わる。
- **hook は速く終える。** すべてのツール実行のたびに走る。重い処理はアプリ側でやる。
- **状態ファイルの項目は、省略可能な形で足す。** 古い版が書いたファイルも読めるようにする（`var x: T? = nil`）。
- **吹き出しに絵文字を入れない。** 同じ行の空白と数字まで絵文字用の書体で描かれ、字間が崩れる。目印は ▲ ● ✓ ! に色を付ける（ADR 0007）。
- **本文の省略は自前で付ける。** テキストコンテナの「末尾を省略」指定は使わない（ADR 0007）。
- **他社の Pet の絵を同梱しない。** 形式の互換だけを取る（ADR 0001）。
- **利用者の好みはコードに埋め込まない。** 口調や決まり文句は設定に入れ、既定は中立にする（ADR 0006）。
- **`~/.claude/settings.json` の控えを上書きしない。**

## 動作確認

見た目に関わる変更は、ビルドが通るだけで済ませず、実際の画面で確かめる。
手でマウスを動かせないので、起動時の環境変数で状態を作って `screencapture` で撮る。

| 環境変数 | 動き |
|----------|------|
| `CLAUDEPET_TEST_HOVER=1` | 起動と同時に、カーソルが乗った状態にする |
| `CLAUDEPET_TEST_EXPAND=1` | 3 秒後に、吹き出しをクリックしたことにする |
| `CLAUDEPET_TEST_CHAT="質問1\|質問2"` | ミニチャットを開いて順に投げる |
| `CLAUDEPET_TEST_PERSONA=1` | 口調の設定画面を開く |

hook のイベントは、JSON を標準入力に流して作る。

```bash
printf '{"hook_event_name":"UserPromptSubmit","session_id":"test-1","cwd":"/tmp/demo","prompt":"テスト"}' | build/ClaudePet.app/Contents/MacOS/ClaudePet hook
```

- 試験用の状態ファイル（`~/.claude-pet/sessions/test-*.json`）は、終わったら消す。
- 環境変数つきで直接起動した試験用のプロセスは、終わったら止めて、通常の起動（`open`）に戻す。
- 利用者が実際に使っている最中のことがある。起動し直す回数は少なくする。
- ミニチャットの試験は実際に Claude を呼ぶ。回数を絞る。
- 確認できなかったこと（実際のマウス操作など）は、そのとおり伝える。

## ADR

実装方針を伴う変更は、同じ作業で `docs/adr/NNNN-<短いタイトル>.md` に残す（連番）。
ステータス・日付・コンテキスト・決定事項・理由と代替案・影響を書く。
以前の決定を変えるときは新しい ADR を起こし、相互にリンクする。
