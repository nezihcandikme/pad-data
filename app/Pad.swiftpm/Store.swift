import Foundation
import SwiftUI

/// Holds everything the app knows and talks to GitHub.
/// Work in progress stays on the iPad; it goes to GitHub only when you tap Done.
@MainActor
final class Store: ObservableObject {
    @Published var items: [Item] = []
    @Published var status: String = ""
    @Published var syncing = false
    @Published var lastError: String?
    @Published var newestID: String?          // set when a new question or note from Claude arrives
    @Published var liveNoteID: String?        // set when Claude updates one of its notes (live cheat sheet)
    @Published var liveTick = 0               // bumps on every live update, so the same id fires again

    @AppStorage("owner") var owner = "nezihcandikme"
    @AppStorage("repo") var repo = "pad-data"
    @AppStorage("branch") var branch = "main"

    var token: String { Keychain.get("token") ?? "" }
    var isConfigured: Bool { !token.isEmpty && !owner.isEmpty && !repo.isEmpty }
    var gh: GitHub { GitHub(owner: owner, repo: repo, branch: branch, token: token) }

    /// The four main folders, always shown in this order.
    static let mainFolders = ["PreCalc", "Physics", "Chem", "Bio"]

    private var shas: [String: String] = [:]   // path -> sha from the last tree fetch
    private var knownIDs: Set<String> = []
    private var firstLoad = true
    private var submitChain: Task<Void, Never>?
    private var headSHA: String?
    private var headETag: String?

    /// Called every 2 s while the app is open: refresh only when the branch moved.
    func poll() async {
        guard isConfigured, !syncing else { return }
        do {
            let h = try await gh.head(etag: headETag)
            headETag = h.etag
            if let sha = h.sha, sha != headSHA {
                headSHA = sha
                await refresh()
            }
        } catch {
            // stay quiet; the next poll retries
        }
    }

    // MARK: folders

    var folders: [String] {
        let extra = Set(items.map(\.folder)).subtracting(Store.mainFolders).sorted()
        return Store.mainFolders + extra
    }

    func itemsIn(_ folder: String) -> [Item] {
        let list = items.filter { $0.folder == folder }
        return list.filter { !$0.isDone } + list.filter { $0.isDone }
    }

    // MARK: blob cache (by sha) and local work (by question)

    private let cacheDir: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("blobs")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    private func localDir(_ id: String) -> URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("work").appendingPathComponent(id)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private func cached(_ sha: String) -> Data? { try? Data(contentsOf: cacheDir.appendingPathComponent(sha)) }
    private func cache(_ data: Data, sha: String) { try? data.write(to: cacheDir.appendingPathComponent(sha)) }

    func data(at path: String) async -> Data? {
        guard let sha = shas[path] else { return nil }
        if let d = cached(sha) { return d }
        do {
            let d = try await gh.blob(sha)
            cache(d, sha: sha)
            return d
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func localDrawing(_ id: String) -> Data? { try? Data(contentsOf: localDir(id).appendingPathComponent("solution.drawing")) }

    private func localWork(_ id: String) -> Work? {
        guard let d = try? Data(contentsOf: localDir(id).appendingPathComponent("work.json")) else { return nil }
        return try? JSONDecoder().decode(Work.self, from: d)
    }

    /// Save on the iPad only (called often while you write).
    func saveLocal(id: String, work: Work, drawing: Data?) {
        if let i = items.firstIndex(where: { $0.id == id }) { items[i].work = work }
        let dir = localDir(id)
        if let drawing { try? drawing.write(to: dir.appendingPathComponent("solution.drawing"), options: .atomic) }
        if let d = try? JSONEncoder().encode(work) { try? d.write(to: dir.appendingPathComponent("work.json"), options: .atomic) }
    }

    /// Send the finished work to GitHub in one commit (called when you tap Done).
    func submit(id: String, title: String, work: Work, drawing: Data, images: [Data]) {
        saveLocal(id: id, work: work, drawing: drawing)
        let prev = submitChain
        submitChain = Task { @MainActor in
            await prev?.value
            status = "Sending to Claude…"
            do {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                var files: [String: Data] = ["items/\(id)/solution.drawing": drawing,
                                             "items/\(id)/work.json": try enc.encode(work)]
                for (i, img) in images.enumerated() { files["items/\(id)/view-\(i + 1).jpg"] = img }
                let new = try await gh.commit(files, message: title)
                for (p, s) in new { shas[p] = s; if let d = files[p] { cache(d, sha: s) } }
                status = "Sent \(Date().formatted(date: .omitted, time: .shortened))"
                lastError = nil
            } catch {
                lastError = "Not sent: \(error.localizedDescription). Tap Done again to retry."
            }
        }
    }

    // MARK: refresh

    func refresh() async {
        guard isConfigured, !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            let tree = try await gh.tree()
            let oldShas = shas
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
                // work on this iPad that is newer than GitHub's wins
                if let local = localWork(id), (local.updated ?? "") > (item.work?.updated ?? "") { item.work = local }
                out.append(item)
            }
            out.sort { ($0.question.created ?? $0.id) > ($1.question.created ?? $1.id) }
            if !firstLoad, let newest = out.first(where: { !knownIDs.contains($0.id) && $0.question.source == "claude" }) {
                newestID = newest.id
            } else if !firstLoad, let live = out.first(where: {
                $0.isNote && $0.question.source == "claude" && knownIDs.contains($0.id)
                    && oldShas["items/\($0.id)/question.json"] != tree["items/\($0.id)/question.json"] }) {
                liveNoteID = live.id
                liveTick += 1
            }
            knownIDs = Set(out.map(\.id))
            firstLoad = false
            items = out
            lastError = nil
            if !status.hasPrefix("Sending") { status = "Synced \(Date().formatted(date: .omitted, time: .shortened))" }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Add a question you made yourself (typed or a PDF page), in one commit.
    /// `extra` = more files for the item's folder, by name (page pictures).
    func addItem(id: String, question: Question, files extra: [String: Data]) async throws {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        var files: [String: Data] = ["items/\(id)/question.json": try enc.encode(question)]
        for (name, d) in extra { files["items/\(id)/\(name)"] = d }
        let new = try await gh.commit(files, message: "add: \(question.title ?? id)")
        for (p, s) in new { shas[p] = s; if let d = files[p] { cache(d, sha: s) } }
        knownIDs.insert(id)
        items.insert(Item(id: id, question: question), at: 0)
    }
}
