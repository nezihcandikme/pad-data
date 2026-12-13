import SwiftUI
import UIKit

/// One question (with timer and Done) or one note (notes, slides, Claude's cheat sheets).
struct QuestionView: View {
    let item: Item
    @StateObject private var model: PaperModel
    @Environment(\.scenePhase) private var phase
    @State private var seconds: Int
    @State private var done: Bool
    @State private var answer: String
    @State private var showFeedback = true
    @State private var toast: String?

    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    @MainActor
    init(item: Item, store: Store) {
        self.item = item
        _model = StateObject(wrappedValue: PaperModel(item: item, store: store))
        _seconds = State(initialValue: item.work?.seconds ?? 0)
        _done = State(initialValue: item.work?.done ?? false)
        _answer = State(initialValue: item.work?.answer ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !item.isNote, let fb = item.feedback, fb.text?.isEmpty == false {
                feedbackCard(fb)
            }
            Divider().overlay(Theme.ink.opacity(0.15))
            ZStack(alignment: .top) {
                PaperView(model: model)
                if !model.loaded { ProgressView().tint(Theme.mute).padding(.top, 40) }
                if let toast {
                    Text(toast)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Theme.ink, in: Capsule())
                        .foregroundStyle(Theme.paper)
                        .padding(.top, 14)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .background(Theme.paper)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
        .onReceive(clock) { _ in
            guard !item.isNote, phase == .active, !done, model.loaded else { return }
            model.tick()
            seconds = model.work.seconds
            if seconds % 30 == 0 { model.save() }      // on the iPad only
        }
        .onChange(of: item.feedback) { _, fb in model.update(question: item.question, feedback: fb, pageRefs: item.pageRefs) }
        .onChange(of: item.question) { _, q in model.update(question: q, feedback: item.feedback, pageRefs: item.pageRefs) }
        .onChange(of: phase) { _, p in if p != .active { model.leave() } }
        .onDisappear { model.leave() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Label(meta, systemImage: item.isNote ? "book.closed" : "pencil.line")
                    .font(.subheadline).foregroundStyle(Theme.mute)
                Spacer()
                if !item.isNote {
                    Label(timeString(seconds), systemImage: done ? "timer.circle.fill" : "timer")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(done ? Theme.mute : Theme.ink)
                    Button(action: toggleDone) {
                        Label(done ? "Done" : "Mark done", systemImage: done ? "checkmark.circle.fill" : "circle")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(done ? Theme.ink : Color.clear, in: Capsule())
                            .foregroundStyle(done ? Theme.paper : Theme.ink)
                            .overlay(Capsule().stroke(Theme.ink.opacity(done ? 0 : 0.3)))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(item.title).font(.title2.weight(.semibold)).foregroundStyle(Theme.ink)
            if !item.isNote, let text = item.question.text, !text.isEmpty {
                ScrollView {
                    Text(markdown(text))
                        .font(.system(size: 19))
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !item.isNote {
                TextField("Final answer (optional)", text: $answer)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    .disabled(done)
                    .onChange(of: answer) { _, a in model.setAnswer(a) }
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 12)
    }

    private func toggleDone() {
        done.toggle()
        model.setAnswer(answer)
        model.setDone(done)
        if done {
            // A ready-made line to paste into the Claude chat.
            UIPasteboard.general.string = "done: \(item.title) (\(timeString(seconds)))"
            show("Sent. Paste in Claude: “done: \(item.title)”")
        }
    }

    private func show(_ s: String) {
        withAnimation { toast = s }
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            withAnimation { toast = nil }
        }
    }

    private func feedbackCard(_ fb: Feedback) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Rectangle().fill(verdictColor(fb.verdict)).frame(width: 3)
            VStack(alignment: .leading, spacing: 4) {
                Button { showFeedback.toggle() } label: {
                    HStack {
                        Text(verdictLabel(fb.verdict)).font(.subheadline.weight(.semibold))
                        Image(systemName: showFeedback ? "chevron.up" : "chevron.down").font(.caption)
                    }
                    .foregroundStyle(verdictColor(fb.verdict))
                }.buttonStyle(.plain)
                if showFeedback {
                    ScrollView {
                        Text(markdown(fb.text ?? ""))
                            .font(.callout).foregroundStyle(Theme.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 12)
    }

    private var meta: String {
        var parts = [item.folder]
        if let t = item.question.topic, !t.isEmpty { parts.append(t) }
        return parts.joined(separator: " · ")
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }

    private func verdictColor(_ v: String?) -> Color {
        switch v {
        case "correct": return Theme.green
        case "wrong": return Theme.red
        case "partial": return Theme.amber
        default: return Theme.red
        }
    }

    private func verdictLabel(_ v: String?) -> String {
        switch v {
        case "correct": return "Correct"
        case "wrong": return "Not quite"
        case "partial": return "Partly right"
        default: return "Claude's notes"
        }
    }
}
