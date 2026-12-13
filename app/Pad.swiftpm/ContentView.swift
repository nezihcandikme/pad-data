import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var selection: String?
    @State private var showSettings = false
    @State private var showImport = false
    @State private var showNew = false
    @State private var filter: String = "All"

    private var subjects: [String] { ["All"] + store.subjects }

    private var visible: [Item] {
        filter == "All" ? store.items : store.items.filter { $0.subject == filter }
    }
    private var todo: [Item] { visible.filter { !$0.isDone } }
    private var history: [Item] { visible.filter { $0.isDone } }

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
        .sheet(isPresented: $showImport) { ImportPDFView(onDone: { id in selection = id }) }
        .sheet(isPresented: $showNew) { NewQuestionView(onDone: { id in selection = id }) }
        .task {
            if !store.isConfigured { showSettings = true }
            await store.refresh()
            if selection == nil { selection = store.items.first(where: { !$0.isDone })?.id }
        }
        .task(id: phase) {
            // Look for new questions and feedback every 15 s while the app is open.
            guard phase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                await store.refresh()
            }
        }
        .onChange(of: store.newestID) { _, new in
            guard let new else { return }
            let current = store.items.first(where: { $0.id == selection })
            if current == nil || current!.isDone { selection = new }
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            if !todo.isEmpty {
                Section("To do") {
                    ForEach(todo) { Row(item: $0).tag($0.id) }
                }
            }
            if !history.isEmpty {
                Section("History") {
                    ForEach(history) { Row(item: $0).tag($0.id) }
                }
            }
            if store.items.isEmpty && !store.syncing {
                Text(store.isConfigured ? "No questions yet. Ask Claude for some, or import your homework."
                                        : "Connect GitHub in Settings to start.")
                    .font(.callout).foregroundStyle(Theme.mute)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.sidebar)
        .navigationTitle("Pad")
        .safeAreaInset(edge: .top) {
            if subjects.count > 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(subjects, id: \.self) { s in
                            Button(s) { filter = s }
                                .font(.subheadline)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(filter == s ? Theme.ink : Color.clear, in: Capsule())
                                .foregroundStyle(filter == s ? Theme.paper : Theme.ink)
                                .overlay(Capsule().stroke(Theme.ink.opacity(0.2)))
                        }
                    }.padding(.horizontal)
                }.padding(.vertical, 6)
            }
        }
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
                Menu {
                    Button { showImport = true } label: { Label("Import homework PDF", systemImage: "doc") }
                    Button { showNew = true } label: { Label("New question", systemImage: "square.and.pencil") }
                } label: { Image(systemName: "plus") }
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
            }
        }
    }

    private var emptyDetail: some View {
        ZStack {
            Theme.paper.ignoresSafeArea()
            VStack(spacing: 8) {
                Image(systemName: "pencil.and.scribble").font(.system(size: 40)).foregroundStyle(Theme.mute)
                Text("Pick a question").foregroundStyle(Theme.mute)
            }
        }
    }
}

struct Row: View {
    let item: Item

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).lineLimit(2).foregroundStyle(Theme.ink)
                Text(subtitle).font(.caption).foregroundStyle(Theme.mute)
            }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        var parts = [item.subject]
        if let t = item.question.topic, !t.isEmpty { parts.append(t) }
        if let s = item.work?.seconds, s > 0 { parts.append(timeString(s)) }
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
