import Foundation

/// One drawing instruction from Claude, in page units (the paper is 1000 units wide).
/// k: "line" | "arrow" | "circle" | "dot" | "rect" | "text" | "axes"
struct Prim: Codable, Hashable {
    var k: String
    var p: [Double]?          // line/arrow points: x,y,x,y,...
    var x: Double?
    var y: Double?
    var r: Double?            // circle radius
    var w: Double?            // rect width
    var h: Double?            // rect height
    var lw: Double?           // line width
    var t: String?            // text
    var size: Double?         // text size
    var dash: Bool?
    var fill: Bool?
    var color: String?        // optional hex like "#2f4f6b"
    // axes
    var ox: Double?
    var oy: Double?
    var x0: Double?
    var x1: Double?
    var y0: Double?
    var y1: Double?
    var xt: [Tick]?
    var yt: [Tick]?
    var lx: String?
    var ly: String?
}

struct Tick: Codable, Hashable {
    var x: Double?
    var y: Double?
    var t: String?
}

/// items/<id>/question.json
struct Question: Codable, Hashable {
    var subject: String?
    var topic: String?
    var title: String?
    var text: String?
    var fig: [Prim]?
    var h: Double?            // paper height in page units
    var page: String?         // file name of an imported page image (e.g. "page.jpg")
    var pageH: Double?        // height of that image in page units
    var created: String?      // ISO date, used for ordering
    var source: String?       // "claude" | "import" | "me"
    var kind: String?         // "question" (default) | "note"
    var pages: [PageRef]?     // several page images stacked down the paper (notes, slides)
}

/// One page image inside an item folder, `h` = its height in page units.
struct PageRef: Codable, Hashable {
    var file: String
    var h: Double
    var v: String?            // content hash: a changed page gets a new v, so the app reloads it
}

/// items/<id>/work.json — written by the app
struct Work: Codable, Hashable {
    var seconds: Int = 0
    var done: Bool = false
    var answer: String?
    var h: Double?
    var strokes: Int?
    var updated: String?
    var views: Int?           // how many view-N.jpg pictures were sent

    init() {}

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        seconds = (try? c.decode(Int.self, forKey: .seconds)) ?? 0
        done = (try? c.decode(Bool.self, forKey: .done)) ?? false
        answer = try? c.decode(String.self, forKey: .answer)
        h = try? c.decode(Double.self, forKey: .h)
        strokes = try? c.decode(Int.self, forKey: .strokes)
        updated = try? c.decode(String.self, forKey: .updated)
        views = try? c.decode(Int.self, forKey: .views)
    }
}

/// items/<id>/feedback.json — written by Claude
struct Feedback: Codable, Hashable {
    var text: String?
    var verdict: String?      // "correct" | "partial" | "wrong"
    var red: [Prim]?
}

struct Item: Identifiable, Hashable {
    let id: String
    var question: Question
    var work: Work?
    var feedback: Feedback?

    var subject: String { (question.subject?.isEmpty == false ? question.subject! : "Other") }

    /// Which sidebar folder this question lives in.
    var folder: String {
        let s = subject.lowercased()
        if s.contains("calc") || s.contains("math") { return "PreCalc" }
        if s.contains("phys") { return "Physics" }
        if s.contains("chem") { return "Chem" }
        if s.contains("bio") { return "Bio" }
        return subject
    }
    var title: String {
        if let t = question.title, !t.isEmpty { return t }
        let first = (question.text ?? "").split(separator: "\n").first.map(String.init) ?? ""
        return first.isEmpty ? id : String(first.prefix(60))
    }
    var isDone: Bool { work?.done ?? false }
    var isNote: Bool { question.kind == "note" }

    /// All page images, top to bottom (a single imported page counts too).
    var pageRefs: [PageRef] {
        if let p = question.pages, !p.isEmpty { return p }
        if let f = question.page { return [PageRef(file: f, h: question.pageH ?? 1400)] }
        return []
    }
}

enum ISO {
    static let f: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    static func now() -> String { f.string(from: Date()) }
    static func stamp() -> String {
        let d = DateFormatter()
        d.dateFormat = "yyyyMMdd-HHmmss"
        d.locale = Locale(identifier: "en_US_POSIX")
        return d.string(from: Date())
    }
}

func timeString(_ s: Int) -> String {
    let m = s / 60, sec = s % 60
    if m >= 60 { return String(format: "%d:%02d:%02d", m / 60, m % 60, sec) }
    return String(format: "%d:%02d", m, sec)
}
