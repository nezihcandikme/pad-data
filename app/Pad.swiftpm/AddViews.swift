import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// Import a PDF. Homework: every page becomes a question. Notes or slides: one note with all pages.
struct ImportPDFView: View {
    enum Mode: String, Identifiable { case homework, notes; var id: String { rawValue } }

    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    var onDone: (String) -> Void

    @State private var picking = false
    @State private var doc: PDFDocument?
    @State private var fileName = ""
    @State private var subject = ""
    @State private var title = ""
    @State private var chosen: Set<Int> = []
    @State private var working = false
    @State private var progress = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button(doc == nil ? "Choose a PDF…" : "Choose another PDF…") { picking = true }
                    if doc != nil { Text(fileName).foregroundStyle(Theme.mute) }
                }
                Section("Details") {
                    SubjectField(subject: $subject)
                    TextField(mode == .homework ? "Title, e.g. Physics HW 7" : "Title, e.g. Lecture 12 · Momentum", text: $title)
                }
                if let doc {
                    Section("Pages (\(chosen.count) of \(doc.pageCount))") {
                        ScrollView(.horizontal) {
                            HStack(spacing: 10) {
                                ForEach(0..<doc.pageCount, id: \.self) { i in
                                    PageThumb(page: doc.page(at: i), number: i + 1, on: chosen.contains(i))
                                        .onTapGesture { if chosen.contains(i) { chosen.remove(i) } else { chosen.insert(i) } }
                                }
                            }.padding(.vertical, 6)
                        }
                    }
                }
                if !progress.isEmpty { Text(progress).foregroundStyle(Theme.mute) }
                if let error { Text(error).foregroundStyle(Theme.red) }
            }
            .navigationTitle(mode == .homework ? "Import homework" : "Import slides or notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { Task { await run() } }
                        .disabled(doc == nil || chosen.isEmpty || subject.isEmpty || working)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf]) { result in
                guard case .success(let url) = result else { return }
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url), let d = PDFDocument(data: data) {
                    doc = d
                    fileName = url.lastPathComponent
                    if title.isEmpty { title = url.deletingPathExtension().lastPathComponent }
                    chosen = Set(0..<d.pageCount)
                } else {
                    error = "Couldn't open that PDF."
                }
            }
        }
    }

    /// A page as a JPEG 1400 px wide, and its height in page units.
    private func render(_ page: PDFPage) -> (Data, Double)? {
        let b = page.bounds(for: .mediaBox)
        let ratio = b.height / max(b.width, 1)
        let img = page.thumbnail(of: CGSize(width: 1400, height: 1400 * ratio), for: .mediaBox)
        guard let jpg = img.jpegData(compressionQuality: 0.72) else { return nil }
        return (jpg, 1000 * Double(ratio))
    }

    private func run() async {
        guard let doc else { return }
        working = true
        error = nil
        let base = "\(mode == .homework ? "h" : "n")-\(ISO.stamp())"
        let pages = chosen.sorted()
        do {
            if mode == .notes {
                var files: [String: Data] = [:]
                var refs: [PageRef] = []
                for (n, i) in pages.enumerated() {
                    progress = "Preparing page \(n + 1) of \(pages.count)…"
                    guard let page = doc.page(at: i), let r = render(page) else { continue }
                    let (jpg, h) = r
                    let name = "page-\(n + 1).jpg"
                    files[name] = jpg
                    refs.append(PageRef(file: name, h: h))
                }
                progress = "Uploading…"
                var q = Question(subject: subject, title: title.isEmpty ? fileName : title, created: ISO.now(), source: "import")
                q.kind = "note"
                q.pages = refs
                try await store.addItem(id: base, question: q, files: files)
                onDone(base)
            } else {
                var first: String?
                for (n, i) in pages.enumerated() {
                    progress = "Uploading page \(n + 1) of \(pages.count)…"
                    guard let page = doc.page(at: i), let r = render(page) else { continue }
                    let (jpg, h) = r
                    let id = "\(base)-p\(i + 1)"
                    var q = Question(subject: subject, title: title.isEmpty ? "Page \(i + 1)" : "\(title) · p\(i + 1)",
                                     created: ISO.now() + String(format: "-%03d", 999 - n), source: "import")
                    q.pages = [PageRef(file: "page.jpg", h: h)]
                    try await store.addItem(id: id, question: q, files: ["page.jpg": jpg])
                    if first == nil { first = id }
                }
                if let first { onDone(first) }
            }
            working = false
            dismiss()
        } catch {
            self.error = error.localizedDescription
            working = false
        }
    }
}

struct PageThumb: View {
    let page: PDFPage?
    let number: Int
    let on: Bool

    var body: some View {
        VStack(spacing: 4) {
            if let page {
                Image(uiImage: page.thumbnail(of: CGSize(width: 90, height: 120), for: .mediaBox))
                    .resizable().scaledToFit().frame(width: 90, height: 120)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(on ? Theme.ink : Theme.mute.opacity(0.3), lineWidth: on ? 2 : 1))
                    .opacity(on ? 1 : 0.45)
            }
            Text("\(number)").font(.caption).foregroundStyle(Theme.mute)
        }
    }
}

/// A blank notebook for lesson notes, or a question you type yourself.
struct NewItemView: View {
    enum Kind: String, Identifiable { case notebook, question; var id: String { rawValue } }

    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let kind: Kind
    var onDone: (String) -> Void

    @State private var subject = ""
    @State private var topic = ""
    @State private var title = ""
    @State private var text = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    SubjectField(subject: $subject)
                    TextField(kind == .notebook ? "Title, e.g. Physics · Dec 15 lesson" : "Title (optional)", text: $title)
                    TextField("Topic (optional)", text: $topic)
                }
                if kind == .question {
                    Section("Question") { TextEditor(text: $text).frame(minHeight: 160) }
                }
                if let error { Text(error).foregroundStyle(Theme.red) }
            }
            .navigationTitle(kind == .notebook ? "New notebook" : "New question")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(kind == .notebook ? "Create" : "Add") { Task { await add() } }
                        .disabled(!ready || working)
                }
            }
        }
    }

    private var ready: Bool {
        guard !subject.isEmpty else { return false }
        return kind == .notebook ? !title.isEmpty : !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func add() async {
        working = true
        let id = "\(kind == .notebook ? "n" : "m")-\(ISO.stamp())"
        var q = Question(subject: subject, topic: topic.isEmpty ? nil : topic, title: title.isEmpty ? nil : title,
                         created: ISO.now(), source: "me")
        if kind == .notebook { q.kind = "note"; q.h = 2800 } else { q.text = text; q.h = 1600 }
        do {
            try await store.addItem(id: id, question: q, files: [:])
            onDone(id)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
        working = false
    }
}

/// Folder picker: the four main folders plus any others, or type a new one.
struct SubjectField: View {
    @EnvironmentObject var store: Store
    @Binding var subject: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(store.folders, id: \.self) { s in
                        Button(s) { subject = s }
                            .font(.subheadline)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(subject == s ? Theme.ink : Color.clear, in: Capsule())
                            .foregroundStyle(subject == s ? Theme.paper : Theme.ink)
                            .overlay(Capsule().stroke(Theme.ink.opacity(0.25)))
                            .buttonStyle(.plain)
                    }
                }
            }
            TextField("Folder", text: $subject)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var owner = ""
    @State private var repo = ""
    @State private var branch = ""
    @State private var token = ""
    @State private var testing = false
    @State private var result: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Owner", text: $owner).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Repository", text: $repo).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Branch", text: $branch).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("GitHub repository") }
                Section {
                    SecureField(store.token.isEmpty ? "Paste token" : "Saved — paste to replace", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Access token") } footer: {
                    Text("GitHub → Settings → Developer settings → Fine-grained tokens. Only the pad-data repo, with Contents: Read and write. It stays in this iPad's Keychain.")
                }
                if let result { Text(result).foregroundStyle(result.hasPrefix("Connected") ? Theme.green : Theme.red) }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(testing ? "Connecting…" : "Save") { Task { await save() } }.disabled(testing)
                }
            }
            .onAppear { owner = store.owner; repo = store.repo; branch = store.branch }
        }
    }

    private func save() async {
        testing = true
        store.owner = owner.trimmingCharacters(in: .whitespaces)
        store.repo = repo.trimmingCharacters(in: .whitespaces)
        store.branch = branch.trimmingCharacters(in: .whitespaces).isEmpty ? "main" : branch.trimmingCharacters(in: .whitespaces)
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { Keychain.set(t, for: "token") }
        do {
            _ = try await store.gh.tree()
            result = "Connected"
            await store.refresh()
            testing = false
            dismiss()
        } catch {
            result = error.localizedDescription
            testing = false
        }
    }
}
