import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// Import a homework PDF: every page becomes a question you solve on top of.
struct ImportPDFView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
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
                    TextField("Title, e.g. Physics HW 7", text: $title)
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
            .navigationTitle("Import homework")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { Task { await importPages() } }
                        .disabled(doc == nil || chosen.isEmpty || working)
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

    private func importPages() async {
        guard let doc else { return }
        working = true
        error = nil
        let base = "h-\(ISO.stamp())"
        var firstID: String?
        let pages = chosen.sorted()
        for (n, i) in pages.enumerated() {
            guard let page = doc.page(at: i) else { continue }
            progress = "Uploading page \(n + 1) of \(pages.count)…"
            let b = page.bounds(for: .mediaBox)
            let size = CGSize(width: 1400, height: 1400 * b.height / max(b.width, 1))
            let img = page.thumbnail(of: size, for: .mediaBox)
            guard let jpg = img.jpegData(compressionQuality: 0.75) else { continue }
            let pageH = 1000 * Double(b.height / max(b.width, 1))
            let id = "\(base)-p\(i + 1)"
            let q = Question(subject: subject.isEmpty ? "Homework" : subject,
                             topic: pages.count > 1 ? "Page \(i + 1)" : nil,
                             title: title.isEmpty ? "Page \(i + 1)" : "\(title) · p\(i + 1)",
                             text: nil, fig: nil, h: pageH + 700, page: "page.jpg", pageH: pageH,
                             created: ISO.now() + String(format: "-%03d", 999 - n), source: "import")
            do {
                try await store.addItem(id: id, question: q, pageJPEG: jpg)
                if firstID == nil { firstID = id }
            } catch {
                self.error = error.localizedDescription
                working = false
                return
            }
        }
        working = false
        if let firstID { onDone(firstID) }
        dismiss()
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

/// Type a question yourself.
struct NewQuestionView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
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
                    TextField("Topic (optional)", text: $topic)
                    TextField("Title (optional)", text: $title)
                }
                Section("Question") {
                    TextEditor(text: $text).frame(minHeight: 160)
                }
                if let error { Text(error).foregroundStyle(Theme.red) }
            }
            .navigationTitle("New question")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await add() } }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working)
                }
            }
        }
    }

    private func add() async {
        working = true
        let id = "m-\(ISO.stamp())"
        let q = Question(subject: subject.isEmpty ? "Other" : subject, topic: topic.isEmpty ? nil : topic,
                         title: title.isEmpty ? nil : title, text: text, fig: nil, h: 1600,
                         page: nil, pageH: nil, created: ISO.now(), source: "me")
        do {
            try await store.addItem(id: id, question: q, pageJPEG: nil)
            onDone(id)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
        working = false
    }
}

/// Text field with quick picks from subjects you already have.
struct SubjectField: View {
    @EnvironmentObject var store: Store
    @Binding var subject: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Subject, e.g. PreCalc", text: $subject)
            let picks = store.subjects.filter { $0 != subject }
            if !picks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(picks, id: \.self) { s in
                            Button(s) { subject = s }
                                .font(.caption)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .overlay(Capsule().stroke(Theme.ink.opacity(0.25)))
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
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
