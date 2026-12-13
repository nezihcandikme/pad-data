import SwiftUI
import PencilKit

/// Owns the canvas for one question or note and knows how to save it.
/// Ink is stored in page units (paper width = 1000), so it looks the same in any orientation.
/// Work stays on the iPad while you write. Questions go to GitHub on Done; notes when you leave them.
@MainActor
final class PaperModel: NSObject, ObservableObject, PKCanvasViewDelegate {
    let itemID: String
    let isNote: Bool
    weak var store: Store?
    var question: Question
    var feedback: Feedback?
    var work: Work
    var title: String

    let canvas = PKCanvasView()
    let background = PaperBackgroundView(frame: .zero)
    let toolPicker = PKToolPicker()

    @Published var loaded = false
    private var k: CGFloat = 0                 // points per page unit right now
    private var heightUnits: Double
    private var pageRefs: [PageRef]
    private var dirty = false                  // ink changed since the last local save
    private var unsent = false                 // note ink changed since the last send
    private var saveTask: Task<Void, Never>?
    private var ignoreChanges = false
    private var pendingUnitsDrawing = false

    init(item: Item, store: Store) {
        itemID = item.id
        isNote = item.isNote
        self.store = store
        question = item.question
        feedback = item.feedback
        work = item.work ?? Work()
        title = item.title
        pageRefs = item.pageRefs
        heightUnits = 0
        super.init()
        heightUnits = minHeight()
        canvas.delegate = self
        canvas.drawingPolicy = .default        // Pencil draws; finger follows the tool picker's setting
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.overrideUserInterfaceStyle = .light   // dark ink on paper, even in dark mode
        canvas.alwaysBounceVertical = true
        canvas.tool = PKInkingTool(.pen, color: UIColor(red: 0.14, green: 0.12, blue: 0.10, alpha: 1), width: 2.5)
        canvas.insertSubview(background, at: 0)
        background.question = question
        background.feedback = feedback
        background.pages = pageRefs.map { PageArt(image: nil, h: $0.h) }
        toolPicker.overrideUserInterfaceStyle = .light
        toolPicker.addObserver(canvas)
    }

    private func minHeight() -> Double {
        let pages = PaperArt.pagesHeight(pageRefs.map { PageArt(image: nil, h: $0.h) })
        return max(1400, question.h ?? 0, work.h ?? 0, pages + (isNote ? 500 : 700))
    }

    /// Load page pictures and saved ink (the iPad's own copy first, else GitHub's).
    func load() async {
        guard let store else { return }
        var inkData = store.localDrawing(itemID)
        if inkData == nil { inkData = await store.data(at: "items/\(itemID)/solution.drawing") }
        if let d = inkData, let drawing = try? PKDrawing(data: d) {
            ignoreChanges = true
            canvas.drawing = k > 0 ? drawing.transformed(using: CGAffineTransform(scaleX: k, y: k)) : drawing
            if k == 0 { pendingUnitsDrawing = true }
            ignoreChanges = false
        }
        loaded = true
        await loadPages()
    }

    private func loadPages() async {
        guard let store else { return }
        let refs = pageRefs
        var arts = refs.map { PageArt(image: nil, h: $0.h) }
        for (i, r) in refs.enumerated() {
            if let d = await store.data(at: "items/\(itemID)/\(r.file)") {
                arts[i].image = UIImage(data: d)
                if refs == pageRefs { background.pages = arts }   // show each page as it arrives
            }
        }
    }

    /// Called whenever the available width changes.
    func layout(width: CGFloat, height: CGFloat) {
        guard width > 0 else { return }
        let newK = width / 1000
        if newK != k {
            ignoreChanges = true
            if pendingUnitsDrawing {
                canvas.drawing = canvas.drawing.transformed(using: CGAffineTransform(scaleX: newK, y: newK))
                pendingUnitsDrawing = false
            } else if k > 0 {
                let f = newK / k
                canvas.drawing = canvas.drawing.transformed(using: CGAffineTransform(scaleX: f, y: f))
            }
            ignoreChanges = false
            k = newK
        }
        canvas.frame = CGRect(x: 0, y: 0, width: width, height: height)
        resizePaper()
    }

    private func resizePaper() {
        guard k > 0 else { return }
        let size = CGSize(width: 1000 * k, height: CGFloat(heightUnits) * k)
        if background.frame.size != size { background.frame = CGRect(origin: .zero, size: size) }
        canvas.contentSize = size
    }

    /// New data from GitHub while open: Claude's feedback, or a live note getting new pages.
    func update(question: Question, feedback: Feedback?, pageRefs newRefs: [PageRef]) {
        if question != self.question { self.question = question; background.question = question }
        if feedback != self.feedback { self.feedback = feedback; background.feedback = feedback }
        if newRefs != pageRefs {
            let old = pageRefs
            pageRefs = newRefs
            background.pages = newRefs.map { PageArt(image: nil, h: $0.h) }
            heightUnits = max(heightUnits, minHeight())
            resizePaper()
            Task { await loadPages() }
            // glide to the first page that is new or changed, so you see what Claude just added
            let first = newRefs.indices.first { $0 >= old.count || old[$0] != newRefs[$0] }
            if let first, first > 0, k > 0 {
                let top = newRefs.prefix(first).reduce(0.0) { $0 + $1.h + PaperArt.pageGap }
                let y = min(CGFloat(top) * k, max(0, canvas.contentSize.height - canvas.bounds.height))
                canvas.setContentOffset(CGPoint(x: 0, y: y), animated: true)
            }
        }
    }

    func showTools() {
        toolPicker.setVisible(true, forFirstResponder: canvas)
        canvas.becomeFirstResponder()
    }

    // MARK: drawing changes

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !ignoreChanges, loaded, k > 0 else { return }
        // grow the paper when writing near the bottom
        let b = canvas.drawing.bounds
        if !b.isEmpty, Double(b.maxY / k) > heightUnits - 250 {
            heightUnits += 700
            resizePaper()
        }
        dirty = true
        unsent = true
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { self.save() }
        }
    }

    // MARK: saving

    func setAnswer(_ a: String) { work.answer = a.isEmpty ? nil : a }
    func tick() { work.seconds += 1 }

    /// Ink in page units.
    private func unitsDrawing() -> PKDrawing {
        guard k > 0 else { return canvas.drawing }
        return canvas.drawing.transformed(using: CGAffineTransform(scaleX: 1 / k, y: 1 / k))
    }

    /// Pictures of the whole paper (pages + figure + ink + red marks), cut into slices
    /// 1600 units tall so Claude can read them. Blank slices at the end are skipped.
    private func renderImages(_ ink: PKDrawing) -> [Data] {
        let w: CGFloat = 1000, slice: CGFloat = 1600, scale: CGFloat = 1.25
        let pagesBottom = CGFloat(PaperArt.pagesHeight(background.pages))
        let figBottom: CGFloat = question.fig?.isEmpty == false ? 700 : 0
        let used = max(ink.bounds.isEmpty ? 0 : ink.bounds.maxY + 60, pagesBottom, figBottom, 600)
        let pages = background.pages
        var out: [Data] = []
        var top: CGFloat = 0
        while top < used {
            let h = min(slice, used - top)
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = scale
            let img = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { r in
                let ctx = r.cgContext
                ctx.translateBy(x: 0, y: -top)
                let rect = CGRect(x: 0, y: top, width: w, height: h)
                PaperArt.draw(in: ctx, width: w, height: CGFloat(heightUnits), question: question,
                              feedback: nil, pages: pages, clip: rect)
                var inkImage = UIImage()
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    inkImage = ink.image(from: rect, scale: scale)
                }
                inkImage.draw(in: rect)
                PaperArt.prims(feedback?.red ?? [], color: Palette.red, k: 1, ctx: ctx)
            }
            if let d = img.jpegData(compressionQuality: 0.78) { out.append(d) }
            top += slice
        }
        return out
    }

    /// Saves on this iPad only.
    func save() {
        guard loaded, let store else { return }
        saveTask?.cancel()
        work.h = heightUnits
        work.updated = ISO.now()
        var drawingData: Data?
        if dirty {
            let ink = unitsDrawing()
            work.strokes = ink.strokes.count
            drawingData = ink.dataRepresentation()
        }
        dirty = false
        store.saveLocal(id: itemID, work: work, drawing: drawingData)
    }

    /// Questions: Done freezes the timer and sends everything. Not done: keep working locally.
    func setDone(_ done: Bool) {
        work.done = done
        if done { send() } else { save() }
    }

    /// Notes: send when you leave the note, if anything changed.
    func leave() {
        if isNote && unsent { send() } else { save() }
    }

    private func send() {
        guard loaded, let store else { return }
        saveTask?.cancel()
        work.h = heightUnits
        work.updated = ISO.now()
        let ink = unitsDrawing()
        work.strokes = ink.strokes.count
        let images = renderImages(ink)
        work.views = images.count
        dirty = false
        unsent = false
        store.submit(id: itemID, title: (isNote ? "notes: " : "done: ") + title, work: work,
                     drawing: ink.dataRepresentation(), images: images)
    }
}

/// SwiftUI wrapper around the canvas.
struct PaperView: UIViewRepresentable {
    @ObservedObject var model: PaperModel

    func makeUIView(context: Context) -> PaperContainer {
        let v = PaperContainer()
        v.model = model
        v.addSubview(model.canvas)
        return v
    }

    func updateUIView(_ uiView: PaperContainer, context: Context) {
        uiView.setNeedsLayout()
    }
}

final class PaperContainer: UIView {
    weak var model: PaperModel?

    override func layoutSubviews() {
        super.layoutSubviews()
        model?.layout(width: bounds.width, height: bounds.height)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { model?.showTools() }
    }
}
