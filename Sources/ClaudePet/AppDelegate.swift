import AppKit
import ServiceManagement
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSMenuDelegate {
    private let defaults = UserDefaults.standard
    /// 吹き出しをクリックして広げている間は、幅も高さも画面に収まる範囲で大きくする。
    private var panelWidth: CGFloat { expanded ? 520 : 300 }
    private var bubbleMaxHeight: CGFloat = 320
    private var expanded = false
    /// 広げたときに出す全文（広げた時点の内容で固定する）。
    private var expandedText = ""
    /// いま出している通知の全文（吹き出しには冒頭だけ出している）。
    private var noticeFull = ""
    private var petInside = false
    private var bubbleInside = false
    /// 通知の吹き出しに出す行数の上限（見出し 1 行 + 回答 5 行）。
    private let noticeMaxLines = 6
    private var noticeSeconds: TimeInterval = 8

    private var panel: PetPanel!
    private var petView: PetView!
    private var bubble: BubbleView!
    /// メニューバーのアイコン（設定で消せる）。
    private var statusItem: NSStatusItem?

    private var skins: [PetSkin] = []
    private var seen: [String: SessionRecord] = [:]
    private var firstPollDone = false
    private var aggregate: PetState = .idle
    private var activeSessions = 0

    private let chat = ChatRunner()
    private var chatOpen = false
    private var chatBusy = false
    private var transcript = ""
    private var notice = ""
    private var failedUntil = Date.distantPast
    private var hideTimer: Timer?
    /// いま有効なセッションの記録（カーソルを合わせたときの一覧に使う）。
    private var live: [SessionRecord] = []
    private var hovering = false
    /// セッション ID → 裏で動いているコマンドとサブエージェント（3 秒ごとに調べ直す）。
    private var background: [String: Activity] = [:]
    private var scanning = false
    private var lastScan = Date.distantPast
    private var hoverTimer: Timer?
    /// スリープを止めている間だけ持っている印と、そのときの設定。
    private var awakeToken: NSObjectProtocol?
    private var awakeKey = ""

    // MARK: 設定

    private var scale: CGFloat {
        let value = defaults.double(forKey: "scale")
        return value > 0 ? value : 0.7
    }
    private var soundOn: Bool { defaults.object(forKey: "sound") as? Bool ?? true }
    private var calm: Bool { defaults.object(forKey: "calm") as? Bool ?? true }
    /// "off" / "working"（Claude の作業中だけ）/ "always"
    private var sleepMode: String { defaults.string(forKey: "sleepMode") ?? "off" }
    private var keepDisplayOn: Bool { defaults.bool(forKey: "keepDisplayOn") }
    /// true ならミニチャットを Claude の会話履歴に残さない。
    private var chatEphemeral: Bool { defaults.bool(forKey: "chatEphemeral") }
    private var testQuestions: [String] = []
    // 口調。persona はミニチャットの話し方を決めるプロンプト、残りは Pet 自身の決まり文句。
    private var persona: String { defaults.string(forKey: "persona") ?? "" }
    private var phraseDone: String { phrase("phraseDone", "終わりました") }
    private var phraseWaiting: String { phrase("phraseWaiting", "入力を待っています") }
    private var phraseHello: String { phrase("phraseHello", "なんでも聞いてください。") }
    private var phraseBackground: String { phrase("phraseBackground", "裏で作業を続けています") }
    private var phraseIdle: String { phrase("phraseIdle", "動いているタスクはありません。") }
    private func phrase(_ key: String, _ fallback: String) -> String {
        let value = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? fallback : value
    }
    private var menuBarOn: Bool { defaults.object(forKey: "menuBar") as? Bool ?? true }
    /// Pet を隠せるのは、メニューバーのアイコンがあるときだけ（どちらも無いと操作できなくなる）。
    private var petHidden: Bool { menuBarOn && defaults.bool(forKey: "petHidden") }
    private var chatModel: String { defaults.string(forKey: "chatModel") ?? "haiku" }
    private var petSize: NSSize {
        NSSize(width: petView.skin.cellSize.width * scale, height: petView.skin.cellSize.height * scale)
    }

    // MARK: 起動

    func applicationDidFinishLaunching(_ notification: Notification) {
        Paths.ensure()
        buildMainMenu()
        loadSkins()

        let selected = defaults.string(forKey: "skin")
        petView = PetView(skin: skins.first { $0.id == selected } ?? skins[0])
        petView.calm = calm
        petView.onClick = { [weak self] in self?.toggleChat() }
        petView.onDragEnd = { [weak self] in
            guard let self else { return }
            self.savePosition()
            self.relayout(anchor: self.currentAnchor())
        }
        petView.onMenu = { [weak self] event in self?.showMenu(event) }
        petView.onHover = { [weak self] inside in
            self?.petInside = inside
            self?.hoverChanged()
        }

        bubble = BubbleView(frame: .zero)
        bubble.isHidden = true
        bubble.input.delegate = self
        bubble.input.target = self
        bubble.input.action = #selector(sendChat)
        bubble.onClick = { [weak self] in self?.bubbleClicked() }
        bubble.onHover = { [weak self] inside in
            self?.bubbleInside = inside
            self?.hoverChanged()
        }

        panel = PetPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 400),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let content = NSView(frame: .zero)
        content.addSubview(petView)
        content.addSubview(bubble)
        panel.contentView = content

        relayout(anchor: restoredAnchor())
        applyVisibility()

        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        poll()

        // 動作確認用: 起動と同時に、カーソルが乗った状態にする。
        if ProcessInfo.processInfo.environment["CLAUDEPET_TEST_HOVER"] != nil {
            petInside = true
            hoverChanged()
        }
        // 動作確認用: 少し待ってから、吹き出しをクリックしたことにする。
        if ProcessInfo.processInfo.environment["CLAUDEPET_TEST_EXPAND"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.bubbleClicked() }
        }

        // 動作確認用: 起動と同時に口調の設定画面を開く。
        if ProcessInfo.processInfo.environment["CLAUDEPET_TEST_PERSONA"] != nil {
            DispatchQueue.main.async { [weak self] in self?.editPersona() }
        }

        // 動作確認用: 起動と同時にミニチャットへ 1 問投げる。
        if let question = ProcessInfo.processInfo.environment["CLAUDEPET_TEST_CHAT"], !question.isEmpty {
            // 「|」で区切ると、前の応答を待ってから順に投げる。
            testQuestions = question.split(separator: "|").map(String.init)
            openChat()
            bubble.input.stringValue = testQuestions.removeFirst()
            sendChat()
        }
    }

    /// アクセサリ型のアプリでも、入力欄でコピー・貼り付けのショートカットが効くようにする。
    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu?.addItem(withTitle: "ClaudePet を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "編集")
        edit.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    // MARK: メニューバーと Pet の表示

    private func applyVisibility() {
        if menuBarOn {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                let menu = NSMenu()
                menu.delegate = self
                item.menu = menu
                statusItem = item
            }
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        if petHidden { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        updateStatusItem()
    }

    /// メニューバーのアイコン。色で状態、数字で動いているタスクの数を表す。
    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let waiting = aggregate == .waiting
        let name = waiting ? "pawprint.circle.fill" : "pawprint.fill"
        if button.image?.accessibilityDescription != name {
            let image = NSImage(systemSymbolName: name, accessibilityDescription: name)
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
        }
        button.contentTintColor = waiting ? .systemOrange : (activeSessions > 0 ? .systemBlue : nil)
        let title = activeSessions > 0 ? " \(activeSessions)" : ""
        if button.title != title { button.title = title }
        button.toolTip = "ClaudePet"
    }

    /// メニューバーのアイコンを押したとき、その場で中身を作り直す。
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        populate(menu)
    }

    private func loadSkins() {
        var list: [PetSkin] = [BuiltinSkin()]
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: Paths.pets, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for dir in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if let skin = SpriteSkin(dir: dir) { list.append(skin) }
        }
        skins = list
    }

    // MARK: 配置

    /// 位置は「Pet の足元の中央」で覚える（大きさを変えても足元が動かないように）。
    private func restoredAnchor() -> NSPoint {
        if defaults.object(forKey: "anchorX") != nil {
            let point = NSPoint(x: defaults.double(forKey: "anchorX"), y: defaults.double(forKey: "anchorY"))
            if NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -40, dy: -40).contains(point) }) {
                return point
            }
        }
        let area = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        return NSPoint(x: area.maxX - panelWidth / 2 - 12, y: area.minY + 12)
    }

    private func currentAnchor() -> NSPoint {
        NSPoint(x: panel.frame.minX + petView.frame.midX, y: panel.frame.minY)
    }

    private func savePosition() {
        let anchor = currentAnchor()
        defaults.set(Double(anchor.x), forKey: "anchorX")
        defaults.set(Double(anchor.y), forKey: "anchorY")
    }

    private func relayout(anchor: NSPoint) {
        let size = petSize
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        let area = screen?.visibleFrame
        // 広げているときは、Pet の上から画面の上端まで使う。
        if expanded, let area {
            bubbleMaxHeight = max(320, area.maxY - anchor.y - size.height - 16)
        } else {
            bubbleMaxHeight = 320
        }
        // ウィンドウは Pet を中心に置くが、画面からはみ出すときは画面内に寄せる（Pet の位置は動かさない）。
        var x = anchor.x - panelWidth / 2
        if let area, area.width > panelWidth + 8 {
            x = min(max(x, area.minX + 4), area.maxX - panelWidth - 4)
        }
        panel.setFrame(
            NSRect(x: x, y: anchor.y, width: panelWidth, height: size.height + bubbleMaxHeight + 4), display: true)
        let petX = min(max(anchor.x - x - size.width / 2, 0), panelWidth - size.width)
        petView.frame = NSRect(x: petX, y: 0, width: size.width, height: size.height)
        bubble.tailX = petX + size.width / 2 - 8
        layoutBubble()
    }

    private func layoutBubble() {
        guard !bubble.isHidden else { return }
        let width = panelWidth - 16
        // いったん最大の高さで並べて本文の幅を確定させ、実際に折り返した高さを測ってから縮める。
        let scrollable = chatOpen || expanded
        bubble.frame = NSRect(x: 8, y: petSize.height + 2, width: width, height: bubbleMaxHeight)
        bubble.layoutContents(showInput: chatOpen, scrollable: scrollable)
        bubble.ellipsizeIfClipped()
        var height = bubble.measuredTextHeight() + BubbleView.chrome
        if chatOpen { height += BubbleView.inputBlock }
        height = min(bubbleMaxHeight, max(36, height))
        bubble.frame = NSRect(x: 8, y: petSize.height + 2, width: width, height: height)
        bubble.layoutContents(showInput: chatOpen, scrollable: scrollable)
        bubble.needsDisplay = true
    }

    // MARK: 吹き出し

    private func refreshBubble() {
        hideTimer?.invalidate()
        // 通知は行数を絞って末尾を「…」にする。チャットは全文を出してスクロールさせる。
        if expanded && !chatOpen {
            // 広げた表示: 行数を絞らず全文を出す。閉じるまで自動では消えず、中身も書き換えない。
            bubble.textView.textContainer?.maximumNumberOfLines = 0
            bubble.isHidden = false
            if bubble.textView.string != expandedText { bubble.setText(expandedText, scrollToEnd: false) }
            layoutBubble()
            return
        }
        let showStatus = hovering && !chatOpen
        bubble.textView.textContainer?.maximumNumberOfLines = chatOpen ? 0 : (showStatus ? 18 : noticeMaxLines)
        if showStatus {
            // カーソルが乗っている間は、通知より状況の一覧を優先する。通知は離れた後に出る。
            let text = statusText()
            bubble.isHidden = false
            if bubble.textView.string != text { bubble.setText(text) }
            layoutBubble()
            return
        }
        if chatOpen {
            var text = transcript
            if chatBusy { text += (text.isEmpty ? "" : "\n\n") + "A: …" }
            if text.isEmpty {
                text = chatEphemeral ? phraseHello + "（履歴に残しません）" : phraseHello
            }
            bubble.isHidden = false
            bubble.setText(text)
        } else if !notice.isEmpty {
            bubble.isHidden = false
            bubble.setText(notice)
            let timer = Timer(timeInterval: noticeSeconds, repeats: false) { [weak self] _ in
                self?.notice = ""
                self?.refreshBubble()
            }
            RunLoop.main.add(timer, forMode: .common)
            hideTimer = timer
        } else {
            bubble.isHidden = true
        }
        layoutBubble()
        bubble.textView.scrollToEndOfDocument(nil)
    }

    private func showNotice(_ text: String, full: String? = nil, sound: String, seconds: TimeInterval = 8) {
        noticeSeconds = seconds
        noticeFull = full ?? text
        if chatOpen {
            transcript += (transcript.isEmpty ? "" : "\n\n") + text
        } else {
            notice = text
        }
        refreshBubble()
        if soundOn { NSSound(named: sound)?.play() }
    }

    // MARK: カーソルを合わせたときの状況表示

    /// Pet か、状況を出している吹き出しにカーソルがある間は、状況表示を続ける。
    /// 通りすがりで出ないよう少し止まってから出し、Pet から吹き出しへ移る間に消えないよう少し待ってから消す。
    private func hoverChanged() {
        hoverTimer?.invalidate()
        let inside = petInside || (bubbleInside && hovering)
        guard inside != hovering else { return }
        let timer = Timer(timeInterval: inside ? 0.35 : 0.3, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.hovering = self.petInside || (self.bubbleInside && self.hovering)
            self.refreshBubble()
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    // MARK: 吹き出しを広げる

    /// 通知か状況表示の吹き出しをクリックしたら、広げて全文を出す。
    private func bubbleClicked() {
        guard !chatOpen, !bubble.isHidden else { return }
        if expanded {
            setExpanded(false)
            return
        }
        expandedText = hovering ? statusText(full: true) : (noticeFull.isEmpty ? notice : noticeFull)
        guard !expandedText.isEmpty else { return }
        setExpanded(true)
    }

    private func setExpanded(_ on: Bool) {
        let anchor = currentAnchor()
        expanded = on
        if !on {
            // 閉じたら、出しっぱなしだった通知も片付ける。
            notice = ""
            hovering = petInside
        }
        relayout(anchor: anchor)
        refreshBubble()
    }

    private func elapsed(since start: Double) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince1970 - start))
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3600 { return "\(seconds / 60) 分" }
        return "\(seconds / 3600) 時間 \(seconds % 3600 / 60) 分"
    }

    /// full が true なら、依頼文を省略せず、サブエージェントも全件出す（広げた表示用）。
    private func statusText(full: Bool = false) -> String {
        // 入力待ちを先に、その中では始めた順に並べる。
        let tasks = live.sorted {
            if $0.state != $1.state { return $0.state.priority > $1.state.priority }
            return ($0.startedAt ?? $0.updatedAt) < ($1.startedAt ?? $1.updatedAt)
        }
        var blocks: [String] = []
        for task in tasks {
            let waiting = task.state == .waiting
            let activity = background[task.sessionId] ?? Activity()
            let behind = task.state == .done && !activity.isEmpty
            var head = (waiting ? "▲ " : "● ") + (task.projectName.isEmpty ? "（場所不明）" : task.projectName)
            head += waiting ? " — 入力待ち" : (behind ? " — 裏で作業中" : " — 作業中")
            if let start = task.startedAt { head += "（\(elapsed(since: start))）" }
            var lines = [head]
            if let prompt = task.prompt {
                lines.append("「\(full || prompt.count <= 80 ? prompt : String(prompt.prefix(80)) + "…")」")
            }
            if waiting {
                if let message = task.message, !message.isEmpty { lines.append(message) }
            } else if behind {
                if activity.commands > 0 { lines.append("コマンド \(activity.commands) 件が実行中") }
            } else if let tool = task.tool {
                lines.append(task.detail.map { "\(tool): \($0)" } ?? tool)
            } else {
                lines.append("考え中")
            }
            // サブエージェントは 3 件まで中身を出し、残りは件数だけ。
            if !activity.agents.isEmpty {
                lines.append("サブエージェント \(activity.agents.count) 件")
                for agent in activity.agents.prefix(full ? 50 : 3) {
                    var text = "  ・" + (agent.type ?? "agent")
                    if let tool = agent.tool { text += " — " + (agent.detail.map { "\(tool): \($0)" } ?? tool) }
                    lines.append(text)
                }
            }
            blocks.append(lines.joined(separator: "\n"))
        }
        if chatBusy { blocks.append("● ミニチャット — 応答待ち") }
        return blocks.isEmpty ? phraseIdle : blocks.joined(separator: "\n\n")
    }

    // MARK: 状態の監視

    private func poll() {
        let now = Date().timeIntervalSince1970
        var best = PetState.idle
        var active = 0
        var alive = Set<String>()
        var current: [SessionRecord] = []
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.sessions, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let record = try? JSONDecoder().decode(SessionRecord.self, from: data)
            else { continue }
            let age = now - record.updatedAt
            let behind = record.state == .done && !(background[record.sessionId]?.isEmpty ?? true)
            if age > 24 * 3600 {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            // 完了した記録は、裏で動くコマンドを見分けるために残す。
            // ただし回答の冒頭は、通知を出し終えた 2 分後に消す。
            if record.state == .done, age > 120, record.message != nil {
                var trimmed = record
                trimmed.message = nil
                if let out = try? JSONEncoder().encode(trimmed) { try? out.write(to: file, options: .atomic) }
            }
            alive.insert(record.sessionId)
            let previous = seen[record.sessionId]
            seen[record.sessionId] = record
            // 起動前からあった記録や古い記録では知らせない。
            if firstPollDone, previous?.state != record.state, age < 15 {
                announce(record)
            }
            // 応答は終えたが裏でコマンドが動いている間は、作業中として数える。
            if behind {
                active += 1
                current.append(record)
                if PetState.running.priority > best.priority { best = .running }
                continue
            }
            guard age <= record.state.timeToLive else { continue }
            if record.state == .running || record.state == .waiting {
                active += 1
                current.append(record)
            }
            if record.state.priority > best.priority { best = record.state }
        }
        seen = seen.filter { alive.contains($0.key) }
        firstPollDone = true
        aggregate = best
        activeSessions = active
        live = current
        scanBackground(records: Array(seen.values))
        if hovering && !chatOpen { refreshBubble() }
        updateAnim()
        updateSleepGuard()
    }

    // MARK: スリープ防止

    /// 設定と作業状況に合わせて、放置によるスリープを止めたり戻したりする。
    /// ふたを閉じたときや、メニューから手動でスリープさせたときは止めない。
    private func updateSleepGuard() {
        let wanted: Bool
        switch sleepMode {
        case "always": wanted = true
        case "working": wanted = activeSessions > 0 || chatBusy
        default: wanted = false
        }
        let key = wanted ? (keepDisplayOn ? "display" : "system") : ""
        guard key != awakeKey else { return }
        if let awakeToken { ProcessInfo.processInfo.endActivity(awakeToken) }
        awakeToken = nil
        awakeKey = key
        guard wanted else { return }
        var options: ProcessInfo.ActivityOptions = [.idleSystemSleepDisabled]
        if keepDisplayOn { options.insert(.idleDisplaySleepDisabled) }
        awakeToken = ProcessInfo.processInfo.beginActivity(options: options, reason: "ClaudePet: スリープさせない設定")
    }

    /// 裏で動いているコマンドを、画面を止めないよう別スレッドで数える。
    private func scanBackground(records: [SessionRecord]) {
        guard !scanning, Date().timeIntervalSince(lastScan) >= 3 else { return }
        scanning = true
        lastScan = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let counts = BackgroundScanner.scan(records)
            DispatchQueue.main.async {
                self?.background = counts
                self?.scanning = false
            }
        }
    }

    private func announce(_ record: SessionRecord) {
        let project = record.projectName.isEmpty ? "" : "（\(record.projectName)）"
        switch record.state {
        case .waiting:
            let message = record.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            showNotice("▲ \(message.isEmpty ? phraseWaiting : message)\(project)", sound: "Ping")
        case .done:
            let answer = excerpt(record.message ?? "")
            // 応答を終えた時点で裏のコマンドが残っていれば、「完了」ではなく「続行中」と知らせる。
            let activity = BackgroundScanner.scan([record])[record.sessionId] ?? Activity()
            background[record.sessionId] = activity
            let behind = !activity.isEmpty
            let head = behind ? "● \(phraseBackground)\(project)" : "✓ \(phraseDone)\(project)"
            if answer.isEmpty {
                showNotice(head, sound: behind ? "Pop" : "Glass")
            } else {
                showNotice(
                    "\(head)\n\(answer)", full: "\(head)\n\n\(fullAnswer(record.message ?? ""))",
                    sound: behind ? "Pop" : "Glass", seconds: 20)
            }
        default:
            break
        }
    }

    /// 広げた表示用。日時だけの行を除くほかは、回答をそのまま出す。
    private func fullAnswer(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("🕐") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 回答の冒頭を吹き出し向けに整える。空行と日時だけの行を除き、5 行までにする。
    private func excerpt(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("🕐") && $0 != "---" }
            .map { line -> String in
                var cleaned = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                while cleaned.hasPrefix("#") { cleaned.removeFirst() }
                return cleaned.trimmingCharacters(in: .whitespaces)
            }
        return lines.prefix(5).joined(separator: "\n")
    }

    private func updateAnim() {
        let anim: Anim
        if Date() < failedUntil {
            anim = .failed
        } else {
            switch aggregate {
            case .waiting: anim = .waiting
            case .running: anim = .working
            case .failed: anim = .failed
            case .done: anim = .jumping
            case .greeting: anim = .waving
            case .idle: anim = chatBusy ? .working : .idle
            }
        }
        petView.anim = anim
        updateStatusItem()
    }

    // MARK: ミニチャット

    /// Pet のクリック。広げた吹き出しが出ていればそれを閉じ、そうでなければミニチャットを開閉する。
    private func toggleChat() {
        if expanded {
            setExpanded(false)
            return
        }
        chatOpen ? closeChat() : openChat()
    }

    @objc private func openChat() {
        if expanded { setExpanded(false) }
        chatOpen = true
        notice = ""
        refreshBubble()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(bubble.input)
    }

    private func closeChat() {
        chatOpen = false
        panel.makeFirstResponder(nil)
        refreshBubble()
    }

    @objc private func resetChat() {
        chat.reset()
        transcript = ""
        refreshBubble()
    }

    @objc private func sendChat() {
        let question = bubble.input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !chatBusy else { return }
        bubble.input.stringValue = ""
        transcript += (transcript.isEmpty ? "" : "\n\n") + "Q: " + question
        chatBusy = true
        refreshBubble()
        updateAnim()
        chat.ask(question, model: chatModel, ephemeral: chatEphemeral, persona: persona) { [weak self] result in
            guard let self else { return }
            self.chatBusy = false
            switch result {
            case .success(let answer):
                self.transcript += "\n\nA: " + (answer.isEmpty ? "（空の応答）" : answer)
            case .failure(let error):
                self.transcript += "\n\n! " + (error.errorDescription ?? "失敗しました")
                self.failedUntil = Date().addingTimeInterval(4)
            }
            self.refreshBubble()
            self.updateAnim()
            if !self.testQuestions.isEmpty {
                self.bubble.input.stringValue = self.testQuestions.removeFirst()
                self.sendChat()
            }
        }
    }

    /// 入力欄で Esc を押したら閉じる。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            closeChat()
            return true
        }
        return false
    }

    // MARK: メニュー

    private func showMenu(_ event: NSEvent) {
        let menu = NSMenu()
        populate(menu)
        NSMenu.popUpContextMenu(menu, with: event, for: petView)
    }

    /// 右クリックとメニューバーで共通のメニュー。
    private func populate(_ menu: NSMenu) {
        let status: String
        switch aggregate {
        case .waiting: status = "入力待ち"
        case .running: status = "作業中"
        case .done: status = "完了"
        case .failed: status = "失敗"
        case .greeting, .idle: status = "待機中"
        }
        let header = NSMenuItem(title: "Claude: \(status)（動作中 \(activeSessions) 件）", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        // 動いているタスクを 1 行ずつ（メニューバーから一目で分かるように）。
        for line in statusText().split(separator: "\n") where line.hasPrefix("▲ ") || line.hasPrefix("● ") {
            let entry = NSMenuItem(title: String(line), action: nil, keyEquivalent: "")
            entry.isEnabled = false
            menu.addItem(entry)
        }
        menu.addItem(.separator())

        menu.addItem(item(chatOpen ? "ミニチャットを閉じる" : "ミニチャットを開く", #selector(menuToggleChat)))
        menu.addItem(item("会話をリセット", #selector(resetChat)))
        let ephemeral = item("履歴に残さない", #selector(toggleEphemeral))
        ephemeral.state = chatEphemeral ? .on : .off
        menu.addItem(ephemeral)

        let modelMenu = NSMenu()
        for model in ["haiku", "sonnet", "opus"] {
            let entry = item(model, #selector(pickModel(_:)), model)
            entry.state = model == chatModel ? .on : .off
            modelMenu.addItem(entry)
        }
        menu.addItem(submenu("チャットのモデル", modelMenu))
        menu.addItem(item("口調を設定…", #selector(editPersona)))
        menu.addItem(.separator())

        let petMenu = NSMenu()
        for skin in skins {
            let entry = item(skin.name, #selector(pickSkin(_:)), skin.id)
            entry.state = skin.id == petView.skin.id ? .on : .off
            petMenu.addItem(entry)
        }
        petMenu.addItem(.separator())
        petMenu.addItem(item("画像・フォルダから取り込む…", #selector(importFromFile)))
        petMenu.addItem(item("~/.codex/pets から取り込む", #selector(importFromCodex)))
        menu.addItem(submenu("Pet", petMenu))

        let sizeMenu = NSMenu()
        for (title, value) in [("小", 0.5), ("中", 0.7), ("大", 1.0)] {
            let entry = item(title, #selector(pickScale(_:)), value)
            entry.state = abs(Double(scale) - value) < 0.01 ? .on : .off
            sizeMenu.addItem(entry)
        }
        menu.addItem(submenu("大きさ", sizeMenu))

        let calmItem = item("動きを控えめにする", #selector(toggleCalm))
        calmItem.state = calm ? .on : .off
        menu.addItem(calmItem)

        let sleepMenu = NSMenu()
        for (title, value) in [("オフ", "off"), ("Claude の作業中だけ", "working"), ("常に", "always")] {
            let entry = item(title, #selector(pickSleepMode(_:)), value)
            entry.state = value == sleepMode ? .on : .off
            sleepMenu.addItem(entry)
        }
        sleepMenu.addItem(.separator())
        let display = item("画面も消さない", #selector(toggleKeepDisplayOn))
        display.state = keepDisplayOn ? .on : .off
        sleepMenu.addItem(display)
        menu.addItem(submenu(awakeToken == nil ? "スリープさせない" : "スリープさせない（有効）", sleepMenu))

        let sound = item("通知音", #selector(toggleSound))
        sound.state = soundOn ? .on : .off
        menu.addItem(sound)
        menu.addItem(.separator())

        let showPet = item("Pet を表示", #selector(togglePet))
        showPet.state = petHidden ? .off : .on
        menu.addItem(showPet)
        let menuBar = item("メニューバーに表示", #selector(toggleMenuBar))
        menuBar.state = menuBarOn ? .on : .off
        menu.addItem(menuBar)
        let login = item("ログイン時に起動", #selector(toggleLoginItem))
        login.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(withTitle: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }

    @objc private func togglePet() {
        guard menuBarOn else { return }
        defaults.set(!defaults.bool(forKey: "petHidden"), forKey: "petHidden")
        applyVisibility()
    }

    @objc private func toggleMenuBar() {
        defaults.set(!menuBarOn, forKey: "menuBar")
        applyVisibility()
    }

    @objc private func toggleLoginItem() {
        if let failure = LoginItem.set(!LoginItem.isEnabled) {
            alert("ログイン時の起動を変更できませんでした", failure)
        } else if !LoginItem.isEnabled, SMAppService.mainApp.status == .requiresApproval {
            alert("承認が必要です", "システム設定 > 一般 > ログイン項目 で ClaudePet を許可してください。")
        }
    }

    private func item(_ title: String, _ action: Selector, _ represented: Any? = nil) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        entry.representedObject = represented
        return entry
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.submenu = menu
        return entry
    }

    @objc private func menuToggleChat() { toggleChat() }

    @objc private func pickModel(_ sender: NSMenuItem) {
        defaults.set(sender.representedObject as? String, forKey: "chatModel")
    }

    @objc private func pickSkin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        selectSkin(id)
    }

    private func selectSkin(_ id: String) {
        guard let skin = skins.first(where: { $0.id == id }) else { return }
        let anchor = currentAnchor()
        petView.skin = skin
        defaults.set(id, forKey: "skin")
        relayout(anchor: anchor)
    }

    @objc private func pickScale(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        let anchor = currentAnchor()
        defaults.set(value, forKey: "scale")
        relayout(anchor: anchor)
    }

    // MARK: 口調の設定

    @objc private func editPersona() {
        NSApp.activate(ignoringOtherApps: true)
        let width: CGFloat = 420

        func label(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: 11)
            field.textColor = .secondaryLabelColor
            return field
        }
        func line(_ value: String, _ placeholder: String) -> NSTextField {
            let field = NSTextField(string: value)
            field.placeholderString = placeholder
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            return field
        }

        let prompt = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 120))
        prompt.string = persona
        prompt.font = .systemFont(ofSize: 12.5)
        prompt.isRichText = false
        prompt.isAutomaticQuoteSubstitutionEnabled = false
        prompt.isAutomaticDashSubstitutionEnabled = false
        prompt.autoresizingMask = [.width]
        prompt.textContainerInset = NSSize(width: 4, height: 4)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 120))
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.documentView = prompt
        scroll.widthAnchor.constraint(equalToConstant: width).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 120).isActive = true

        let done = line(defaults.string(forKey: "phraseDone") ?? "", "終わりました")
        let waiting = line(defaults.string(forKey: "phraseWaiting") ?? "", "入力を待っています")
        let hello = line(defaults.string(forKey: "phraseHello") ?? "", "なんでも聞いてください。")
        let idle = line(defaults.string(forKey: "phraseIdle") ?? "", "動いているタスクはありません。")
        let behindField = line(defaults.string(forKey: "phraseBackground") ?? "", "裏で作業を続けています")

        let stack = NSStackView(views: [
            label("ミニチャットの口調（プロンプト。空なら指定なし）"), scroll,
            label("完了したときのひとこと"), done,
            label("入力を待っているときのひとこと"), waiting,
            label("ミニチャットを開いたときのひとこと"), hello,
            label("裏で作業が続いているときのひとこと"), behindField,
            label("動いているタスクがないときのひとこと"), idle,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(12, after: scroll)
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)

        let box = NSAlert()
        box.messageText = "口調を設定"
        box.informativeText = "ひとことを空にすると、もとの文言に戻ります。"
        box.accessoryView = stack
        box.addButton(withTitle: "保存")
        box.addButton(withTitle: "キャンセル")
        box.window.initialFirstResponder = prompt
        guard box.runModal() == .alertFirstButtonReturn else { return }

        defaults.set(prompt.string.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "persona")
        defaults.set(done.stringValue, forKey: "phraseDone")
        defaults.set(waiting.stringValue, forKey: "phraseWaiting")
        defaults.set(hello.stringValue, forKey: "phraseHello")
        defaults.set(idle.stringValue, forKey: "phraseIdle")
        defaults.set(behindField.stringValue, forKey: "phraseBackground")
        // 口調が変わるので、引き継いでいた会話は捨てる。
        resetChat()
    }

    /// 切り替えると会話の持ち方が変わるので、それまでの会話は捨てる。
    @objc private func toggleEphemeral() {
        defaults.set(!chatEphemeral, forKey: "chatEphemeral")
        resetChat()
    }

    @objc private func toggleCalm() {
        defaults.set(!calm, forKey: "calm")
        petView.calm = calm
    }

    @objc private func pickSleepMode(_ sender: NSMenuItem) {
        defaults.set(sender.representedObject as? String, forKey: "sleepMode")
        updateSleepGuard()
    }

    @objc private func toggleKeepDisplayOn() {
        defaults.set(!keepDisplayOn, forKey: "keepDisplayOn")
        updateSleepGuard()
    }

    @objc private func toggleSound() {
        defaults.set(!soundOn, forKey: "sound")
    }

    // MARK: Pet の取り込み

    @objc private func importFromFile() {
        NSApp.activate(ignoringOtherApps: true)
        let open = NSOpenPanel()
        open.message = "Pet のスプライトシート（PNG / WebP）か、pet.json の入ったフォルダを選んでください"
        open.canChooseFiles = true
        open.canChooseDirectories = true
        open.allowsMultipleSelection = false
        var types: [UTType] = [.png, .folder]
        if let webp = UTType("org.webmproject.webp") { types.append(webp) }
        open.allowedContentTypes = types
        guard open.runModal() == .OK, let url = open.url else { return }

        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let imported = isDir.boolValue ? importFolder(url) : importSheet(url)
        finishImport(imported.map { [$0] } ?? [])
    }

    @objc private func importFromCodex() {
        let source = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/pets")
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: source, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let imported = dirs.compactMap { importFolder($0) }
        if imported.isEmpty {
            alert(
                "取り込める Pet がありません",
                "~/.codex/pets に Pet のフォルダがありません。ChatGPT で自分の Pet のスプライトシートをダウンロードし、「画像・フォルダから取り込む…」で選んでください。")
            return
        }
        finishImport(imported)
    }

    /// フォルダごと ~/.claude-pet/pets に写す。読めない形なら写したものを消して nil。
    private func importFolder(_ source: URL) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        let name = source.lastPathComponent
        let target = Paths.pets.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        do {
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            return nil
        }
        guard SpriteSkin(dir: target) != nil else {
            try? FileManager.default.removeItem(at: target)
            return nil
        }
        return "sprite:" + name
    }

    /// 画像 1 枚から Pet のフォルダ（pet.json 付き）を作る。
    private func importSheet(_ source: URL) -> String? {
        guard let image = SpriteSkin.loadImage(source), SpriteSkin.layout(of: image) != nil else { return nil }
        let name = source.deletingPathExtension().lastPathComponent
        let target = Paths.pets.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        let sheetName = "spritesheet." + source.pathExtension.lowercased()
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: target.appendingPathComponent(sheetName))
            let manifest: [String: Any] = ["id": name, "displayName": name, "spritesheetPath": sheetName]
            try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted])
                .write(to: target.appendingPathComponent("pet.json"))
        } catch {
            try? FileManager.default.removeItem(at: target)
            return nil
        }
        return "sprite:" + name
    }

    private func finishImport(_ ids: [String]) {
        guard let first = ids.first else {
            alert(
                "取り込めませんでした",
                "Pet のスプライトシートは、192×208 のセルを横に 8 個並べた PNG か WebP（幅 1536 など）である必要があります。")
            return
        }
        loadSkins()
        selectSkin(first)
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let box = NSAlert()
        box.messageText = title
        box.informativeText = text
        box.runModal()
    }
}
