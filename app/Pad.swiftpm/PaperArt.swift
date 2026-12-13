import UIKit

/// Colours of the app (warm Scandinavian, paper-first).
enum Palette {
    static let paper = UIColor(red: 0.937, green: 0.914, blue: 0.871, alpha: 1)     // #EFE9DE
    static let grid = UIColor(red: 0.24, green: 0.20, blue: 0.16, alpha: 0.07)
    static let gridBold = UIColor(red: 0.24, green: 0.20, blue: 0.16, alpha: 0.14)
    static let figure = UIColor(red: 0.184, green: 0.310, blue: 0.420, alpha: 1)   // #2F4F6B
    static let red = UIColor(red: 0.710, green: 0.251, blue: 0.165, alpha: 1)      // #B5402A
}

extension UIColor {
    convenience init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                  blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}

/// Draws the paper: background, grid, imported page, Claude's figure and red marks.
/// All coordinates are page units; `k` converts units to points.
enum PaperArt {
    static let pageGap: Double = 24

    /// Total height (units) taken by stacked pages.
    static func pagesHeight(_ pages: [PageArt]) -> Double {
        pages.isEmpty ? 0 : pages.reduce(0) { $0 + $1.h } + pageGap * Double(pages.count - 1)
    }

    static func draw(in ctx: CGContext, width: CGFloat, height: CGFloat, question: Question,
                     feedback: Feedback?, pages: [PageArt], clip: CGRect? = nil) {
        let k = width / 1000
        Palette.paper.setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // grid every 25 units, stronger every 125
        var v: CGFloat = 25
        while v < max(1000, height / k) {
            let bold = Int(v) % 125 == 0
            ctx.setStrokeColor((bold ? Palette.gridBold : Palette.grid).cgColor)
            ctx.setLineWidth(1)
            if v < 1000 { ctx.move(to: CGPoint(x: v * k, y: 0)); ctx.addLine(to: CGPoint(x: v * k, y: height)) }
            if v * k < height { ctx.move(to: CGPoint(x: 0, y: v * k)); ctx.addLine(to: CGPoint(x: width, y: v * k)) }
            ctx.strokePath()
            v += 25
        }

        var top: Double = 0
        for p in pages {
            let r = CGRect(x: 0, y: CGFloat(top) * k, width: width, height: CGFloat(p.h) * k)
            if clip == nil || clip!.intersects(r) {
                if let img = p.image {
                    UIColor.white.setFill(); ctx.fill(r)
                    img.draw(in: r)
                } else {
                    UIColor(white: 1, alpha: 0.5).setFill(); ctx.fill(r)
                }
            }
            top += p.h + pageGap
        }

        prims(question.fig ?? [], color: Palette.figure, k: k, ctx: ctx)
        prims(feedback?.red ?? [], color: Palette.red, k: k, ctx: ctx)
    }

    static func prims(_ list: [Prim], color: UIColor, k: CGFloat, ctx: CGContext) {
        for o in list {
            let col = UIColor(hex: o.color) ?? color
            ctx.saveGState()
            ctx.setStrokeColor(col.cgColor)
            ctx.setFillColor(col.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let lw = CGFloat(o.lw ?? 2.2) * k
            switch o.k {
            case "line":
                polyline(o.p ?? [], k: k, lw: lw, dash: o.dash ?? false, ctx: ctx)
            case "arrow":
                if let p = o.p, p.count >= 4 { arrow(p[0], p[1], p[2], p[3], k: k, lw: lw, ctx: ctx) }
            case "circle", "dot":
                let r = CGFloat(o.k == "dot" ? 5 : (o.r ?? 10)) * k
                let c = CGPoint(x: CGFloat(o.x ?? 0) * k, y: CGFloat(o.y ?? 0) * k)
                let rect = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
                if o.k == "dot" || (o.fill ?? false) { ctx.fillEllipse(in: rect) }
                else { ctx.setLineWidth(lw); ctx.strokeEllipse(in: rect) }
            case "rect":
                ctx.setLineWidth(lw)
                let rect = CGRect(x: CGFloat(o.x ?? 0) * k, y: CGFloat(o.y ?? 0) * k,
                                  width: CGFloat(o.w ?? 0) * k, height: CGFloat(o.h ?? 0) * k)
                if o.fill ?? false { ctx.fill(rect) } else { ctx.stroke(rect) }
            case "text":
                text(o.t ?? "", x: o.x ?? 0, y: o.y ?? 0, size: o.size ?? 22, color: col, k: k)
            case "axes":
                axes(o, color: col, k: k, ctx: ctx)
            default:
                break
            }
            ctx.restoreGState()
        }
    }

    static func polyline(_ p: [Double], k: CGFloat, lw: CGFloat, dash: Bool, ctx: CGContext) {
        guard p.count >= 4 else { return }
        ctx.setLineWidth(lw)
        if dash { ctx.setLineDash(phase: 0, lengths: [8 * k, 6 * k]) }
        ctx.move(to: CGPoint(x: CGFloat(p[0]) * k, y: CGFloat(p[1]) * k))
        var i = 2
        while i + 1 < p.count {
            ctx.addLine(to: CGPoint(x: CGFloat(p[i]) * k, y: CGFloat(p[i + 1]) * k))
            i += 2
        }
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }

    static func arrow(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, k: CGFloat, lw: CGFloat, ctx: CGContext) {
        polyline([x1, y1, x2, y2], k: k, lw: lw, dash: false, ctx: ctx)
        let a = atan2(y2 - y1, x2 - x1), h = 14.0
        polyline([x2 - h * cos(a - 0.4), y2 - h * sin(a - 0.4), x2, y2, x2 - h * cos(a + 0.4), y2 - h * sin(a + 0.4)],
                 k: k, lw: lw, dash: false, ctx: ctx)
    }

    /// (x, y) is the left end of the first line's baseline, like canvas fillText.
    static func text(_ s: String, x: Double, y: Double, size: Double, color: UIColor, k: CGFloat) {
        let font = UIFont.systemFont(ofSize: CGFloat(size) * k)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        for (i, line) in s.components(separatedBy: "\n").enumerated() {
            let baseline = (CGFloat(y) + CGFloat(i) * CGFloat(size) * 1.3) * k
            (line as NSString).draw(at: CGPoint(x: CGFloat(x) * k, y: baseline - font.ascender), withAttributes: attrs)
        }
    }

    static func axes(_ o: Prim, color: UIColor, k: CGFloat, ctx: CGContext) {
        let ox = o.ox ?? 0, oy = o.oy ?? 0
        arrow(o.x0 ?? 0, oy, o.x1 ?? 0, oy, k: k, lw: 1.8 * k, ctx: ctx)
        arrow(ox, o.y0 ?? 0, ox, o.y1 ?? 0, k: k, lw: 1.8 * k, ctx: ctx)
        for t in o.xt ?? [] {
            let x = t.x ?? 0
            polyline([x, oy - 6, x, oy + 6], k: k, lw: 1.5 * k, dash: false, ctx: ctx)
            text(t.t ?? "", x: x - 6, y: oy + 28, size: 16, color: color, k: k)
        }
        for t in o.yt ?? [] {
            let y = t.y ?? 0
            polyline([ox - 6, y, ox + 6, y], k: k, lw: 1.5 * k, dash: false, ctx: ctx)
            text(t.t ?? "", x: ox - 34, y: y + 6, size: 16, color: color, k: k)
        }
        if let lx = o.lx { text(lx, x: (o.x1 ?? 0) - 10, y: oy - 14, size: 20, color: color, k: k) }
        if let ly = o.ly { text(ly, x: ox + 12, y: (o.y1 ?? 0) + 8, size: 20, color: color, k: k) }
    }
}

/// Tiles appear at once instead of fading in.
final class FastTiledLayer: CATiledLayer {
    override class func fadeDuration() -> CFTimeInterval { 0 }
}

/// One stacked page: its picture (nil while loading) and height in units.
struct PageArt {
    var image: UIImage?
    var h: Double
}

/// The view behind the ink. Tiled, so very long notes don't use huge amounts of memory.
final class PaperBackgroundView: UIView {
    override class var layerClass: AnyClass { FastTiledLayer.self }

    private let lock = NSLock()
    private var snapshot = (question: Question(), feedback: Feedback?.none, pages: [PageArt]())

    var question: Question { get { read().question } set { write { $0.question = newValue } } }
    var feedback: Feedback? { get { read().feedback } set { write { $0.feedback = newValue } } }
    var pages: [PageArt] { get { read().pages } set { write { $0.pages = newValue } } }

    private func read() -> (question: Question, feedback: Feedback?, pages: [PageArt]) {
        lock.lock(); defer { lock.unlock() }; return snapshot
    }
    private func write(_ f: (inout (question: Question, feedback: Feedback?, pages: [PageArt])) -> Void) {
        lock.lock(); f(&snapshot); lock.unlock()
        setNeedsDisplay()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
        isUserInteractionEnabled = false
        if let t = layer as? CATiledLayer {
            t.tileSize = CGSize(width: 1024, height: 1024)
            t.levelsOfDetail = 1
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    // CATiledLayer calls this on background threads, one tile at a time.
    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let s = read()
        let b = layer.bounds
        ctx.clip(to: rect)
        PaperArt.draw(in: ctx, width: b.width, height: b.height,
                      question: s.question, feedback: s.feedback, pages: s.pages, clip: rect)
    }
}
