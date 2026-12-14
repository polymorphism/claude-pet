import AppKit

/// 文字入力のためにキーウィンドウになれる、枠なしの浮遊パネル。
final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Pet を描き、コマ送りとドラッグ・クリックを受け持つ。
final class PetView: NSView {
    var skin: PetSkin {
        didSet { restart() }
    }
    /// true なら動きを控えめにする。false なら常に動き続ける。
    var calm = true {
        didSet { if oldValue != calm { restart() } }
    }
    /// アプリが決めた動き。ドラッグ中は走る動きが優先される。
    var anim: Anim = .idle {
        didSet { if oldValue != anim { restart() } }
    }
    var onClick: (() -> Void)?
    var onDragEnd: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    /// カーソルが乗った（true）・離れた（false）。
    var onHover: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    private var dragAnim: Anim? {
        didSet { if oldValue != dragAnim { restart() } }
    }
    private var frameIndex = 0
    private var timer: Timer?
    private var downMouse = NSPoint.zero
    private var downOrigin = NSPoint.zero
    private var lastMouseX: CGFloat = 0
    private var moved = false

    /// いまの状態に対応する動き（ドラッグ中は走る動き）。
    private var current: Anim { dragAnim ?? anim }
    /// 実際に描いている行。待機中の気まぐれな動きでは current と違う行になる。
    private var playRow: Anim = .idle

    init(skin: PetSkin) {
        self.skin = skin
        super.init(frame: .zero)
        restart()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 控えめ: 状態が変わったときに 1 回だけ動き、あとは静止して、たまに 1 回動く。
    private var resting: Bool { calm && dragAnim == nil }

    private func restart() {
        frameIndex = 0
        playRow = current
        needsDisplay = true
        // 待機に戻っただけのときは動かさない。
        if resting && current == .idle { scheduleRest() } else { scheduleFrame() }
    }

    private func setTimer(_ wait: TimeInterval, _ fire: @escaping (PetView) -> Void) {
        timer?.invalidate()
        let next = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            if let self { fire(self) }
        }
        // ドラッグ中やメニュー表示中も動くよう common モードに入れる。
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func scheduleFrame() {
        setTimer(skin.frameDuration(playRow, frame: frameIndex)) { $0.advance() }
    }

    private func advance() {
        let count = skin.frameCount(playRow)
        needsDisplay = true
        if frameIndex + 1 < count {
            frameIndex += 1
            scheduleFrame()
            return
        }
        // 1 周した。
        guard resting else {
            frameIndex = 0
            scheduleFrame()
            return
        }
        playRow = current
        // 失敗は倒れた姿のまま、ほかは最初の姿に戻して止める。
        frameIndex = current == .failed ? skin.frameCount(.failed) - 1 : 0
        scheduleRest()
    }

    /// 次に動くまでの間隔。完了・挨拶・失敗は 1 回きりで、次の状態まで止まったまま。
    private func scheduleRest() {
        let range: ClosedRange<Double>
        switch current {
        case .idle: range = 20...45
        case .working, .review: range = 9...15
        case .waiting: range = 5...8
        default:
            timer?.invalidate()
            return
        }
        setTimer(.random(in: range)) { $0.startCycle() }
    }

    private func startCycle() {
        playRow = current
        if current == .idle {
            // 待機中はたいてい瞬き。ときどき前足を上げたり、うつむいたりする。
            let roll = Int.random(in: 0..<10)
            if roll >= 8 { playRow = .waving } else if roll >= 6 { playRow = .review }
        }
        frameIndex = 0
        needsDisplay = true
        scheduleFrame()
    }

    override func draw(_ dirtyRect: NSRect) {
        let count = skin.frameCount(playRow)
        skin.draw(playRow, frame: min(frameIndex, count - 1), in: bounds)

        // 止まっている間も状態が分かるよう、足元に小さな点を出す。
        let color: NSColor?
        switch anim {
        case .working, .review: color = .systemBlue
        case .waiting: color = .systemOrange
        case .failed: color = .systemRed
        default: color = nil
        }
        if let color {
            let dot = NSRect(x: bounds.maxX - 16, y: 4, width: 10, height: 10)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            color.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        // このアプリが前面でなくても、カーソルの出入りを受け取る。
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func mouseDown(with event: NSEvent) {
        downMouse = NSEvent.mouseLocation
        lastMouseX = downMouse.x
        downOrigin = window?.frame.origin ?? .zero
        moved = false
        onHover?(false)
    }

    override func mouseDragged(with event: NSEvent) {
        let now = NSEvent.mouseLocation
        let dx = now.x - downMouse.x, dy = now.y - downMouse.y
        if abs(dx) + abs(dy) > 4 { moved = true }
        guard moved else { return }
        window?.setFrameOrigin(NSPoint(x: downOrigin.x + dx, y: downOrigin.y + dy))
        if abs(now.x - lastMouseX) > 1 {
            dragAnim = now.x > lastMouseX ? .runRight : .runLeft
            lastMouseX = now.x
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragAnim = nil
        if moved { onDragEnd?() } else { onClick?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        onMenu?(event)
    }
}

/// Pet の上に出る吹き出し。通知の文面と、ミニチャットの履歴・入力欄を載せる。
final class BubbleView: NSView {
    static let tail: CGFloat = 8
    static let font = NSFont.systemFont(ofSize: 12.5)

    let scroll = NSScrollView()
    /// 高さを測るのに旧来のレイアウト機構を使うので、最初からそちらで作る（途中で切り替わると字間が崩れる）。
    let textView = NSTextView(usingTextLayoutManager: false)
    let input = NSTextField()
    /// 吹き出しがクリックされた（通知・状況表示のときだけ届く）。
    var onClick: (() -> Void)?
    /// カーソルが乗った（true）・離れた（false）。
    var onHover: ((Bool) -> Void)?
    /// しっぽの位置（左端からの距離）。nil なら中央。
    var tailX: CGFloat?
    /// true の間は、本文の上のクリックも吹き出し全体のクリックとして受ける（文字の選択はできない）。
    private var captureClicks = false
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        // 重ねて出る細いバーにして、本文の幅を削らないようにする。
        scroll.scrollerStyle = .overlay

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = BubbleView.font
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 2
        scroll.documentView = textView

        input.placeholderString = "Claude に聞く（Enter で送信・Esc で閉じる）"
        input.font = BubbleView.font
        input.bezelStyle = .roundedBezel
        input.focusRingType = .none
        input.isHidden = true

        addSubview(scroll)
        addSubview(input)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 本文の表示に使える幅（吹き出しの幅から余白を引いたもの）。
    static func textWidth(forBubbleWidth width: CGFloat) -> CGFloat { width - 24 }

    static func textHeight(_ text: String, bubbleWidth: CGFloat) -> CGFloat {
        let box = NSAttributedString(string: text, attributes: [.font: font]).boundingRect(
            with: NSSize(width: textWidth(forBubbleWidth: bubbleWidth) - 6, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(box.height) + 6
    }

    /// いまの幅で折り返した本文の高さ。行数の上限（通知のとき）も反映される。
    func measuredTextHeight() -> CGFloat {
        guard let manager = textView.layoutManager, let container = textView.textContainer else { return 20 }
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height) + textView.textContainerInset.height * 2 + 4
    }

    /// 行数の上限で切れているとき、見えている末尾を「…」に置き換える。
    /// （レイアウト側の「末尾を省略」指定は、行全体の字間を広げてしまうので使わない。）
    func ellipsizeIfClipped() {
        guard let manager = textView.layoutManager, let container = textView.textContainer,
              container.maximumNumberOfLines > 0
        else { return }
        manager.ensureLayout(for: container)
        let glyphs = manager.glyphRange(for: container)
        guard NSMaxRange(glyphs) < manager.numberOfGlyphs else { return }
        let visible = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let text = textView.string as NSString
        // 「…」を足しても行が増えないよう、2 文字ぶん削ってから付ける。
        let kept = text.substring(to: max(0, NSMaxRange(visible) - 2))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        apply(kept + "…")
    }

    /// 入力欄を出すときに余分に要る高さ。
    static let inputBlock: CGFloat = 30
    /// 本文以外（上下の余白としっぽ）の高さ。
    static let chrome: CGFloat = 16 + tail

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard captureClicks, let hit, hit !== input, !hit.isDescendant(of: input) else { return hit }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) { onClick?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    /// - showInput: 入力欄を出す（ミニチャット）
    /// - scrollable: 本文をスクロール・選択できるようにする（ミニチャットと、広げた表示）
    func layoutContents(showInput: Bool, scrollable: Bool) {
        captureClicks = !scrollable
        textView.isSelectable = scrollable
        input.isHidden = !showInput
        // スクロールバーはチャットのときだけ。通知と状況表示は全文が収まる高さにするので出さない
        // （出ると本文の幅が狭まり、折り返しが増えて下が切れる）。
        scroll.hasVerticalScroller = scrollable
        scroll.scrollerStyle = .overlay
        let bottom = BubbleView.tail + 8
        let inner = bounds.width - 24
        if showInput {
            input.frame = NSRect(x: 12, y: bottom, width: inner, height: 24)
        }
        let textBottom = bottom + (showInput ? BubbleView.inputBlock : 0)
        scroll.frame = NSRect(x: 12, y: textBottom, width: inner, height: max(0, bounds.height - 8 - textBottom))
        textView.frame.size.width = scroll.contentSize.width
        needsDisplay = true
    }

    /// 絵文字は入れない。絵文字があると、同じ行の空白や数字まで絵文字用の書体で描かれ、
    /// 字間が広がって読みにくくなる。目印は普通の記号に色を付けて表す。
    func setText(_ text: String, scrollToEnd: Bool = true) {
        let plain = String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            !(scalar.properties.isEmojiPresentation || scalar.value == 0xFE0F || scalar.value == 0x200D)
        }))
        apply(plain)
        if scrollToEnd { textView.scrollToEndOfDocument(nil) } else { textView.scrollToBeginningOfDocument(nil) }
    }

    /// 全体を標準の書体と文字色に戻してから、目印だけに色を付ける。
    private func apply(_ plain: String) {
        let attributed = NSAttributedString(
            string: plain, attributes: [.font: BubbleView.font, .foregroundColor: NSColor.labelColor])
        textView.textStorage?.setAttributedString(attributed)
        colorMarks()
    }

    /// 行頭の目印（▲ 入力待ち・● 作業中・✓ 完了・! 失敗）に色を付ける。
    private func colorMarks() {
        guard let storage = textView.textStorage else { return }
        let colors: [Character: NSColor] = ["▲": .systemOrange, "●": .systemBlue, "✓": .systemGreen, "!": .systemRed]
        let text = storage.string as NSString
        var location = 0
        while location < text.length {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            if line.length >= 2, text.character(at: line.location + 1) == 0x20,
               let mark = (text.substring(with: NSRange(location: line.location, length: 1))).first,
               let color = colors[mark] {
                storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: line.location, length: 1))
            }
            location = NSMaxRange(line)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let tail = BubbleView.tail
        let body = NSRect(x: 0.5, y: tail + 0.5, width: bounds.width - 1, height: bounds.height - tail - 1)
        let fill = NSColor.windowBackgroundColor.withAlphaComponent(0.97)
        let line = NSColor.labelColor.withAlphaComponent(0.25)

        let box = NSBezierPath(roundedRect: body, xRadius: 12, yRadius: 12)
        fill.setFill()
        box.fill()
        line.setStroke()
        box.stroke()

        // しっぽ。枠線の上から塗って、境目の線を消してから 2 辺だけ引く。
        let mid = min(max(tailX ?? bounds.midX, 20), bounds.width - 20)
        let wedge = NSBezierPath()
        wedge.move(to: NSPoint(x: mid - 7, y: tail + 1.5))
        wedge.line(to: NSPoint(x: mid, y: 1))
        wedge.line(to: NSPoint(x: mid + 7, y: tail + 1.5))
        wedge.close()
        fill.setFill()
        wedge.fill()
        let edges = NSBezierPath()
        edges.move(to: NSPoint(x: mid - 7, y: tail + 0.5))
        edges.line(to: NSPoint(x: mid, y: 1))
        edges.line(to: NSPoint(x: mid + 7, y: tail + 0.5))
        line.setStroke()
        edges.stroke()
    }
}
