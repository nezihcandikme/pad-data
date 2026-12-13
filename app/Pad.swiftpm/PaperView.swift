import SwiftUI
import PencilKit

/// Owns the canvas for one question and knows how to save it.
/// Ink is stored on GitHub in page units (paper width = 1000), so it looks the same in any orientation.
@MainActor
final class PaperModel: NSObject, ObservableObject, PKCanvasViewDelegate {
    let itemID: String
    weak var store: Store?
    var question: Question
    var feedback: Feedback?
    var work: Work

    let canvas = PKCanvasView()
    let background = PaperBackgroundView(frame: .zero)
    let toolPicker = PKToolPicker()

    @Published var loaded = false
    private var k: CGFloat = 0                // points per page unit right now
    private var heightUnits: Double
    private var dirty = false
    private var saveTask: Task<Void, Never>?
    private var ignoreChanges = false

    init(item: Item, store: Store) {
        itemID = item.id
        self.store = store
        question = item.question
        feedback = item.feedback
        work = item.work ?? Work()
        heightUnits = max(1400, item.question.h ?? 0, item.work?.h ?? 0, (item.question.pageH ?? 0) + 600)
        super.init()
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
        toolPicker.overrideUserInterfaceStyle = .light
        toolPicker.addObserver(canvas)
    }

    /// Load the saved ink and page image from GitHub (or the cache).
    func load() async {
        guard let store else { return }
        if let page = question.page, let d = await store.data(at: "items/\(itemID)/\(page)") {
            background.pageImage = UIImage(data: d)
        }
        if let d = await store.data(at: "items/\(itemID)/solution.drawing"),
           let drawing = try? PKDrawing(data: d) {
            ignoreChanges = true
            canvas.drawing = k > 0 ? drawing.transformed(using: CGAffineTransform(scaleX: k, y: k)) : drawing
            if k == 0 { pendingUnitsDrawing = true }
            ignoreChanges = false
        }
        loaded = true
    }
    private var pendingUnitsDrawing = false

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

    func update(question: Question, feedback: Feedback?) {
        if question != self.question { self.question = question; background.question = question }
        if feedback != self.feedback { self.feedback = feedback; background.feedback = feedback }
    }

    func showTools() {
        toolPicker.setVisible(true, forFirstResponder: canvas)
        canvas.becomeFirstResponder()
    }

    // MARK: drawing changes

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        drawingChanged()
    }

    private func drawingChanged() {
        guard !ignoreChanges, loaded, k > 0 else { return }
        // grow the paper when writing near the bottom
        let bottomUnits = Double(canvas.drawing.bounds.maxY / k)
        if canvas.drawing.bounds.isEmpty == false, bottomUnits > heightUnits - 250 {
            heightUnits += 700
            resizePaper()
        }
        dirty = true
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { self.save() }
        }
    }

    // MARK: saving

    func setDone(_ done: Bool) { work.done = done; save() }
    func setAnswer(_ a: String) { work.answer = a.isEmpty ? nil : a }
    func tick() { work.seconds += 1 }

    /// Ink in page units.
    private func unitsDrawing() -> PKDrawing {
        guard k > 0 else { return canvas.drawing }
        return canvas.drawing.transformed(using: CGAffineTransform(scaleX: 1 / k, y: 1 / k))
    }

    /// A picture of the whole page (paper + figure + ink + red marks), 1000 units wide.
    private func renderImage(_ ink: PKDrawing) -> Data? {
        let w: CGFloat = 1000
        let h = CGFloat(max(heightUnits, Double(ink.bounds.maxY) + 80))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.4
        let img = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { r in
            PaperArt.draw(in: r.cgContext, width: w, height: h, question: question, feedback: nil,
                          pageImage: background.pageImage)
            var inkImage = UIImage()
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                inkImage = ink.image(from: CGRect(x: 0, y: 0, width: w, height: h), scale: 1.4)
            }
            inkImage.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            PaperArt.prims(feedback?.red ?? [], color: Palette.red, k: 1, ctx: r.cgContext)
        }
        return img.jpegData(compressionQuality: 0.8)
    }

    /// Saves time and status always; ink only if it changed.
    func save(force: Bool = false) {
        guard loaded, let store else { return }
        saveTask?.cancel()
        let inkChanged = dirty
        work.h = heightUnits
        work.updated = ISO.now()
        var drawingData: Data?
        var image: Data?
        if inkChanged || force {
            let ink = unitsDrawing()
            work.strokes = ink.strokes.count
            drawingData = ink.dataRepresentation()
            image = renderImage(ink)
        }
        dirty = false
        store.saveWork(id: itemID, work: work, drawing: drawingData, image: image)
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
        if window != nil {
            model?.showTools()
        }
    }
}
