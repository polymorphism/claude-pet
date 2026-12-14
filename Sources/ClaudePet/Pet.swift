import AppKit
import ImageIO

/// Pet の動き。数値はスプライトシートの行番号（ChatGPT / Codex の Pet と同じ並び）。
enum Anim: Int {
    case idle = 0
    case runRight = 1
    case runLeft = 2
    case waving = 3
    case jumping = 4
    case failed = 5
    case waiting = 6
    case working = 7
    case review = 8
}

protocol PetSkin: AnyObject {
    var id: String { get }
    var name: String { get }
    var cellSize: CGSize { get }
    func frameCount(_ anim: Anim) -> Int
    func frameDuration(_ anim: Anim, frame: Int) -> TimeInterval
    func draw(_ anim: Anim, frame: Int, in rect: CGRect)
}

// MARK: - 取り込んだスプライトシート

/// 192×208 のセルを 8 列に並べたスプライトシート（PNG / WebP）を読む。
/// 行数は 9（標準）・11（視線つき）・17（拡張）のどれでもよく、0〜8 行目だけを使う。
/// 各行のコマ数は版によって違うので、左から続く「何か描かれているセル」の数で決める。
final class SpriteSkin: PetSkin {
    static let columns = 8

    let id: String
    let name: String
    let cellSize: CGSize
    private let image: CGImage
    private let cellW: Int
    private let cellH: Int
    private var counts: [Int] = []
    private var cache: [Int: CGImage] = [:]

    /// `dir` は pet.json とスプライトシートが入ったフォルダ。
    init?(dir: URL) {
        var sheetName: String?
        var displayName = dir.lastPathComponent
        let manifest = dir.appendingPathComponent("pet.json")
        if let data = try? Data(contentsOf: manifest),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            sheetName = obj["spritesheetPath"] as? String
            if let n = obj["displayName"] as? String, !n.isEmpty { displayName = n }
        }
        let fm = FileManager.default
        var sheetURL: URL?
        if let sheetName {
            let url = dir.appendingPathComponent(sheetName)
            if fm.fileExists(atPath: url.path) { sheetURL = url }
        }
        if sheetURL == nil {
            sheetURL = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
                .first { ["png", "webp"].contains($0.pathExtension.lowercased()) }
        }
        guard let sheetURL, let image = SpriteSkin.loadImage(sheetURL),
              let layout = SpriteSkin.layout(of: image)
        else { return nil }

        self.id = "sprite:" + dir.lastPathComponent
        self.name = displayName
        self.image = image
        self.cellW = layout.cellW
        self.cellH = layout.cellH
        self.cellSize = CGSize(width: 192, height: 208)
        self.counts = SpriteSkin.countFrames(image, cellW: layout.cellW, cellH: layout.cellH, rows: layout.rows)
    }

    static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// 8 列・セル比 192:208 のシートならセルの大きさと行数を返す。
    static func layout(of image: CGImage) -> (cellW: Int, cellH: Int, rows: Int)? {
        guard image.width % columns == 0 else { return nil }
        let cellW = image.width / columns
        guard (cellW * 208) % 192 == 0 else { return nil }
        let cellH = cellW * 208 / 192
        guard cellH > 0, image.height % cellH == 0 else { return nil }
        let rows = image.height / cellH
        guard rows >= 1 else { return nil }
        return (cellW, cellH, rows)
    }

    private static func countFrames(_ image: CGImage, cellW: Int, cellH: Int, rows: Int) -> [Int] {
        let w = image.width, h = image.height
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let base = ctx.data
        else { return Array(repeating: 1, count: 9) }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = base.bindMemory(to: UInt8.self, capacity: w * h * 4)

        func hasInk(row: Int, col: Int) -> Bool {
            var y = row * cellH
            while y < (row + 1) * cellH {
                var x = col * cellW
                while x < (col + 1) * cellW {
                    if pixels[(y * w + x) * 4 + 3] > 12 { return true }
                    x += 3
                }
                y += 3
            }
            return false
        }

        var result: [Int] = []
        for row in 0..<9 {
            guard row < rows else { result.append(0); continue }
            var n = 0
            while n < columns, hasInk(row: row, col: n) { n += 1 }
            result.append(n)
        }
        return result
    }

    /// その動きの行が空なら idle の行で代用する。
    private func row(for anim: Anim) -> Int {
        counts[anim.rawValue] > 0 ? anim.rawValue : 0
    }

    func frameCount(_ anim: Anim) -> Int {
        max(1, counts[row(for: anim)])
    }

    func frameDuration(_ anim: Anim, frame: Int) -> TimeInterval {
        let last = frame == frameCount(anim) - 1
        if anim == .idle { return (frame == 0 || last) ? 0.30 : 0.14 }
        return last ? 0.24 : 0.13
    }

    func draw(_ anim: Anim, frame: Int, in rect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = row(for: anim)
        let key = r * SpriteSkin.columns + frame
        let cell: CGImage?
        if let cached = cache[key] {
            cell = cached
        } else {
            cell = image.cropping(to: CGRect(x: frame * cellW, y: r * cellH, width: cellW, height: cellH))
            cache[key] = cell
        }
        guard let cell else { return }
        ctx.interpolationQuality = .high
        ctx.draw(cell, in: rect)
    }
}

// MARK: - 内蔵の Pet

/// 画像を持たず、その場で描く丸い生きもの。取り込んだ Pet がなくても動くようにするためのもの。
final class BuiltinSkin: PetSkin {
    let id = "builtin"
    let name = "ぷに（内蔵）"
    let cellSize = CGSize(width: 192, height: 208)

    func frameCount(_ anim: Anim) -> Int { 8 }

    func frameDuration(_ anim: Anim, frame: Int) -> TimeInterval {
        anim == .idle ? 0.18 : 0.1
    }

    func draw(_ anim: Anim, frame: Int, in rect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width / 192, y: rect.height / 208)

        let t = Double(frame) / 8 * 2 * .pi
        var bob = 0.0        // 上方向へのずれ
        var squash = 1.0     // 1 より小さいと平たくなる
        var lean = 0.0       // 左右へのずれ
        var eyeDX = 0.0
        var blink = false
        var crossEyes = false
        var body = NSColor(calibratedRed: 0.93, green: 0.53, blue: 0.36, alpha: 1)

        switch anim {
        case .idle:
            squash = 1 + 0.025 * sin(t)
            blink = frame == 5
        case .working, .review:
            squash = 1 + 0.06 * sin(t * 2)
            eyeDX = 5 * sin(t)
        case .waiting:
            bob = 5 * abs(sin(t))
            lean = 3 * sin(t)
        case .jumping:
            bob = 38 * abs(sin(t / 2))
            squash = 1 + 0.10 * sin(t / 2) - (frame == 0 ? 0.12 : 0)
        case .waving:
            lean = 2 * sin(t)
        case .failed:
            squash = 0.86
            crossEyes = true
            body = NSColor(calibratedRed: 0.62, green: 0.60, blue: 0.60, alpha: 1)
        case .runRight:
            lean = 8; eyeDX = 7; bob = 4 * abs(sin(t * 2))
        case .runLeft:
            lean = -8; eyeDX = -7; bob = 4 * abs(sin(t * 2))
        }

        let cx = 96.0 + lean
        let baseY = 34.0 + bob
        let w = 124.0 * (1 + (1 - squash) * 0.6)
        let h = 104.0 * squash

        // 影（高く跳ぶほど小さく薄く）
        let shadowScale = max(0.45, 1 - bob / 70)
        NSColor.black.withAlphaComponent(0.16 * shadowScale).setFill()
        NSBezierPath(ovalIn: NSRect(x: 96 - 50 * shadowScale, y: 22, width: 100 * shadowScale, height: 14)).fill()

        // 足
        body.blended(withFraction: 0.25, of: .black)?.setFill()
        for dx in [-28.0, 28.0] {
            NSBezierPath(ovalIn: NSRect(x: cx + dx - 15, y: baseY - 7, width: 30, height: 18)).fill()
        }

        // 振っている手
        if anim == .waving {
            let angle = 0.5 + 0.45 * sin(t * 2)
            let ax = cx + w / 2 - 6 + 26 * cos(angle)
            let ay = baseY + h * 0.55 + 26 * sin(angle)
            body.blended(withFraction: 0.12, of: .black)?.setFill()
            NSBezierPath(ovalIn: NSRect(x: ax - 13, y: ay - 13, width: 26, height: 26)).fill()
        }

        // 体
        let bodyRect = NSRect(x: cx - w / 2, y: baseY, width: w, height: h)
        let radius = min(w, h) * 0.46
        body.setFill()
        NSBezierPath(roundedRect: bodyRect, xRadius: radius, yRadius: radius).fill()
        NSColor.white.withAlphaComponent(0.22).setFill()
        NSBezierPath(ovalIn: NSRect(x: cx - w * 0.30, y: baseY + h * 0.66, width: w * 0.30, height: h * 0.16)).fill()

        // ほっぺ
        NSColor(calibratedRed: 1, green: 0.45, blue: 0.5, alpha: 0.45).setFill()
        for dx in [-38.0, 38.0] {
            NSBezierPath(ovalIn: NSRect(x: cx + dx - 9 + eyeDX * 0.4, y: baseY + h * 0.33, width: 18, height: 11)).fill()
        }

        // 目
        let eyeY = baseY + h * 0.52
        let ink = NSColor(calibratedWhite: 0.13, alpha: 1)
        ink.setFill()
        ink.setStroke()
        for dx in [-22.0, 22.0] {
            let ex = cx + dx + eyeDX
            if crossEyes {
                let p = NSBezierPath()
                p.lineWidth = 4
                p.lineCapStyle = .round
                p.move(to: NSPoint(x: ex - 7, y: eyeY - 7)); p.line(to: NSPoint(x: ex + 7, y: eyeY + 7))
                p.move(to: NSPoint(x: ex - 7, y: eyeY + 7)); p.line(to: NSPoint(x: ex + 7, y: eyeY - 7))
                p.stroke()
            } else if blink {
                NSBezierPath(roundedRect: NSRect(x: ex - 8, y: eyeY - 2, width: 16, height: 4), xRadius: 2, yRadius: 2).fill()
            } else {
                NSBezierPath(ovalIn: NSRect(x: ex - 7, y: eyeY - 10, width: 14, height: 20)).fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: ex - 1, y: eyeY + 2, width: 5, height: 5)).fill()
                ink.setFill()
            }
        }

        // 口
        let mouthY = baseY + h * 0.33
        let mouth = NSBezierPath()
        mouth.lineWidth = 3
        mouth.lineCapStyle = .round
        switch anim {
        case .waiting:
            NSBezierPath(ovalIn: NSRect(x: cx + eyeDX - 5, y: mouthY - 6, width: 10, height: 11)).fill()
        case .failed:
            mouth.move(to: NSPoint(x: cx - 9, y: mouthY - 4))
            mouth.curve(to: NSPoint(x: cx + 9, y: mouthY - 4),
                        controlPoint1: NSPoint(x: cx - 4, y: mouthY + 3), controlPoint2: NSPoint(x: cx + 4, y: mouthY + 3))
            mouth.stroke()
        default:
            mouth.move(to: NSPoint(x: cx + eyeDX - 8, y: mouthY))
            mouth.curve(to: NSPoint(x: cx + eyeDX + 8, y: mouthY),
                        controlPoint1: NSPoint(x: cx + eyeDX - 4, y: mouthY - 7),
                        controlPoint2: NSPoint(x: cx + eyeDX + 4, y: mouthY - 7))
            mouth.stroke()
        }

        // 頭の上の飾り
        let topY = baseY + h
        switch anim {
        case .working, .review:
            // 考え中の 3 つの点（順に大きくなる）
            for i in 0..<3 {
                let active = (frame / 2) % 4 > i
                let r = active ? 7.0 : 4.5
                NSColor.labelColor.withAlphaComponent(active ? 0.85 : 0.35).setFill()
                NSBezierPath(ovalIn: NSRect(x: cx - 24 + Double(i) * 24 - r, y: topY + 20 - r, width: r * 2, height: r * 2)).fill()
            }
        case .waiting:
            let mark = NSAttributedString(string: "?", attributes: [
                .font: NSFont.systemFont(ofSize: 40, weight: .heavy),
                .foregroundColor: NSColor.systemYellow,
                .strokeColor: NSColor.black.withAlphaComponent(0.55),
                .strokeWidth: -3.0,
            ])
            mark.draw(at: NSPoint(x: cx + 30, y: topY - 6 + 4 * sin(t)))
        case .jumping:
            NSColor.systemYellow.setFill()
            for (i, dx) in [-58.0, 0.0, 58.0].enumerated() {
                let r = 4.0 + 3.0 * abs(sin(t + Double(i)))
                let y = topY + 16 + (i == 1 ? 12.0 : 0.0)
                NSBezierPath(ovalIn: NSRect(x: cx + dx - r, y: y - r, width: r * 2, height: r * 2)).fill()
            }
        default:
            break
        }
    }
}
