import Foundation
import SwiftUI

/// Holds everything the app knows and talks to GitHub.
@MainActor
final class Store: ObservableObject {
    @Published var items: [Item] = []
    @Published var status: String = ""
    @Published var syncing = false
    @Published var lastError: String?
    @Published var newestID: String?          // set when a new question arrives

    @AppStorage("owner") var owner = "nezihcandikme"
    @AppStorage("repo") var repo = "pad-data"
    @AppStorage("branch") var branch = "main"

    var token: String { Keychain.get("token") ?? "" }
    var isConfigured: Bool { !token.isEmpty && !owner.isEmpty && !repo.isEmpty }
    var gh: GitHub { GitHub(owner: owner, repo: repo, branch: branch, token: token) }

    /// path -> sha, from the last tree fetch (updated after our own writes)
    private var shas: [String: String] = [:]
    private var saveChain: Task<Void, Never>?
    private var knownIDs: Set<String> = []
    private var firstLoad = true

    // MARK: blob cache on disk, keyed by sha

    private let cacheDir: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("blobs")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    private func cached(_ sha: String) -> Data? { try? Data(contentsOf: cacheDir.appendingPathComponent(sha)) }
    private func store(_ data: Data, sha: String) { try? data.write(to: cacheDir.appendingPathComponent(sha)) }

    func data(at path: String) async -> Data? {
        guard let sha = shas[path] else { return nil }
        if let d = cached(sha) { return d }
        do {
            let d = try await gh.blob(sha)
            store(d, sha: sha)
            return d
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func has(_ path: String) -> Bool { shas[path] != nil }

    // MARK: refresh

    func refresh() async {
        guard isConfigured, !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            let tree = try await gh.tree()
            shas = tree
            var ids = Set<String>()
            for p in tree.keys where p.hasPrefix("items/") {
                let parts = p.split(separator: "/")
                if parts.count >= 3 { ids.insert(String(parts[1])) }
            }
            var out: [Item] = []
            let dec = JSONDecoder()
            for id in ids {
                guard let qd = await data(at: "items/\(id)/question.json"),
                      let q = try? dec.decode(Question.self, from: qd) else { continue }
                var item = Item(id: id, question: q)
                if let wd = await data(at: "items/\(id)/work.json") { item.work = try? dec.decode(Work.self, from: wd) }
                if let fd = await data(at: "items/\(id)/feedback.json") { item.feedback = try? dec.decode(Feedback.self, from: fd) }
                // keep local work (timer, done) if it is newer than what GitHub has
                if let local = items.first(where: { $0.id == id })?.work,
                   (local.updated ?? "") > (item.work?.updated ?? "") { item.work = local }
                out.append(item)
            }
            out.sort { ($0.question.created ?? $0.id) > ($1.question.created ?? $1.id) }
            let fresh = Set(out.map(\.id))
            if !firstLoad, let newest = out.first(where: { !knownIDs.contains($0.id) && $0.question.source == "claude" }) {
                newestID = newest.id
            }
            knownIDs = fresh
            firstLoad = false
            items = out
            lastError = nil
            status = "Synced \(Date().formatted(date: .omitted, time: .shortened))"
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: writes (serialised so commits never race each other)

    private func enqueue(_ job: @escaping @MainActor () async -> Void) {
        let prev = saveChain
        saveChain = Task { @MainActor in
            await prev?.value
            await job()
        }
    }

    private func write(_ path: String, _ data: Data, _ msg: String) async throws {
        let newSha = try await gh.put(path, data, message: msg, sha: shas[path])
        if !newSha.isEmpty { shas[path] = newSha; store(data, sha: newSha) }
    }

    func saveWork(id: String, work: Work, drawing: Data?, image: Data?) {
        if let i = items.firstIndex(where: { $0.id == id }) { items[i].work = work }
        enqueue { [weak self] in
            guard let self else { return }
            do {
                if let drawing { try await self.write("items/\(id)/solution.drawing", drawing, "pad: ink \(id)") }
                if let image { try await self.write("items/\(id)/solution.jpg", image, "pad: page \(id)") }
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try await self.write("items/\(id)/work.json", try enc.encode(work), "pad: work \(id)")
                self.status = "Saved \(Date().formatted(date: .omitted, time: .shortened))"
                self.lastError = nil
            } catch {
                self.lastError = "Not saved: \(error.localizedDescription)"
            }
        }
    }

    /// Add a question you made yourself (typed or from a PDF page).
    func addItem(id: String, question: Question, pageJPEG: Data?) async throws {
        if let pageJPEG { try await write("items/\(id)/page.jpg", pageJPEG, "pad: import \(id)") }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try await write("items/\(id)/question.json", try enc.encode(question), "pad: add \(id)")
        knownIDs.insert(id)
        items.insert(Item(id: id, question: question), at: 0)
    }

    func delete(_ item: Item) async {
        // Only remove from the list locally; data stays on GitHub as history.
        items.removeAll { $0.id == item.id }
    }

    var subjects: [String] {
        Array(Set(items.map(\.subject))).sorted()
    }
}
