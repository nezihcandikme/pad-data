import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var selection: String?
    @State private var open: Set<String> = Set(Store.mainFolders)
    @State private var showSettings = false
    @State private var importMode: ImportPDFView.Mode?
    @State private var newKind: NewItemView.Kind?

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            if let id = selection, let item = store.items.first(where: { $0.id == id }) {
                QuestionView(item: item, store: store)
                    .id(item.id)
            } else {
                emptyDetail
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(item: $importMode) { mode in ImportPDFView(mode: mode, onDone: { select($0) }) }
        .sheet(item: $newKind) { kind in NewItemView(kind: kind, onDone: { select($0) }) }
        .task {
            if !store.isConfigured { showSettings = true }
            await store.refresh()
            if selection == nil { selection = store.items.first(where: { !$0.isDone && !$0.isNote })?.id }
        }
        .task(id: phase) {
            // Watch for Claude's changes every 2 s while the app is open (free when nothing changed).
            guard phase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await store.poll()
            }
        }
        .onChange(of: store.newestID) { _, new in
            guard let new, let item = store.items.first(where: { $0.id == new }) else { return }
            open.insert(item.folder)
            let current = store.items.first(where: { $0.id == selection })
            if current == nil || current!.isDone || current!.isNote { selection = new }
        }
        .onChange(of: store.liveTick) { _, _ in
            // Claude is updating a cheat sheet during a lesson: bring it to the front,
            // unless you are in the middle of a question.
            guard let id = store.liveNoteID, let item = store.items.first(where: { $0.id == id }) else { return }
            open.insert(item.folder)
            let current = store.items.first(where: { $0.id == selection })
            if current == nil || current!.isDone || current!.isNote { selection = id }
        }
        .onChange(of: store.items.map(\.id)) { _, ids in
            // an item Claude removed disappears from the screen too
            if let s = selection, !ids.contains(s) { selection = nil }
        }
    }

    private func select(_ id: String) {
        if let item = store.items.first(where: { $0.id == id }) { open.insert(item.folder) }
        selection = id
    }

    private var sidebar: some View {
        List(selection: $selection) {
            ForEach(store.folders, id: \.self) { folder in
                let all = store.itemsIn(folder)
                let notes = all.filter(\.isNote)
                let questions = all.filter { !$0.isNote }
                let todo = questions.filter { !$0.isDone }.count
                DisclosureGroup(isExpanded: Binding(
                    get: { open.contains(folder) },
                    set: { if $0 { open.insert(folder) } else { open.remove(folder) } })
                ) {
                    if all.isEmpty {
                        Text("Empty").font(.callout).foregroundStyle(Theme.mute)
                    }
                    ForEach(notes) { Row(item: $0).tag($0.id) }
                    ForEach(questions) { Row(item: $0).tag($0.id) }
                } label: {
                    HStack {
                        Image(systemName: open.contains(folder) ? "folder.fill" : "folder")
                            .foregroundStyle(Color(red: 0.42, green: 0.30, blue: 0.20))
                        Text(folder).font(.headline).foregroundStyle(Theme.ink)
                        Spacer()
                        if todo > 0 {
                            Text("\(todo)")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Theme.ink, in: Capsule())
                                .foregroundStyle(Theme.paper)
                        }
                    }
                }
            }
            if !store.isConfigured {
                Text("Connect GitHub in Settings to start.").font(.callout).foregroundStyle(Theme.mute)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.sidebar)
        .navigationTitle("Pad")
        .safeAreaInset(edge: .bottom) {
            HStack {
                if let e = store.lastError {
                    Text(e).foregroundStyle(Theme.red).lineLimit(2)
                } else {
                    Text(store.syncing ? "Syncing…" : store.status).foregroundStyle(Theme.mute)
                }
                Spacer()
            }
            .font(.caption)
            .padding(.horizontal).padding(.vertical, 8)
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(store.syncing)
                    .accessibilityLabel("Refresh")
                Menu {
                    Button { newKind = .notebook } label: { Label("New notebook", systemImage: "book.closed") }
                    Button { importMode = .notes } label: { Label("Import slides or notes (PDF)", systemImage: "doc.richtext") }
                    Divider()
                    Button { importMode = .homework } label: { Label("Import homework (PDF)", systemImage: "doc") }
                    Button { newKind = .question } label: { Label("New question", systemImage: "square.and.pencil") }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add")
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
            }
        }
    }

    private var emptyDetail: some View {
        ZStack {
            Theme.paper.ignoresSafeArea()
            VStack(spacing: 8) {
                Image(systemName: "pencil.and.scribble").font(.system(size: 40)).foregroundStyle(Theme.mute)
                Text("Pick a question or a note").foregroundStyle(Theme.mute)
            }
        }
    }
}

struct Row: View {
    let item: Item

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if item.isNote {
                Image(systemName: item.question.source == "claude" ? "book.closed.fill" : "book.closed")
                    .font(.caption).foregroundStyle(Theme.mute)
            } else {
                Circle().fill(dotColor).frame(width: 8, height: 8)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).lineLimit(2)
                    .foregroundStyle(item.isDone ? Theme.mute : Theme.ink)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(Theme.mute)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let t = item.question.topic, !t.isEmpty { parts.append(t) }
        if item.isNote {
            let n = item.pageRefs.count
            if n > 0 { parts.append("\(n) page\(n == 1 ? "" : "s")") }
        } else if let s = item.work?.seconds, s > 0 {
            parts.append(timeString(s))
        }
        return parts.joined(separator: " · ")
    }

    private var dotColor: Color {
        switch item.feedback?.verdict {
        case "correct": return Theme.green
        case "partial": return Theme.amber
        case "wrong": return Theme.red
        default: break
        }
        if item.isDone { return Theme.ink }
        if (item.work?.strokes ?? 0) > 0 { return Theme.mute }
        return Theme.mute.opacity(0.3)
    }
}
