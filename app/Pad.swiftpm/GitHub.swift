import Foundation
import Security

struct GitHubError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { "GitHub \(status): \(message)" }
}

/// Tiny GitHub REST client for one repository.
struct GitHub {
    var owner: String
    var repo: String
    var branch: String
    var token: String

    private func url(_ path: String, query: String = "") -> URL {
        URL(string: "https://api.github.com/repos/\(owner)/\(repo)/\(path)\(query)")!
    }

    private func request(_ url: URL, method: String = "GET", body: Data? = nil) async throws -> Data {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw GitHubError(status: code, message: msg ?? "request failed")
        }
        return data
    }

    /// Cheap check for new commits. With the last ETag, an unchanged branch answers 304,
    /// which GitHub doesn't count against the rate limit, so this can run every few seconds.
    func head(etag: String?) async throws -> (sha: String?, etag: String?) {
        var r = URLRequest(url: url("git/ref/heads/\(branch)"))
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let etag { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let http = resp as? HTTPURLResponse
        if http?.statusCode == 304 { return (nil, etag) }
        guard let code = http?.statusCode, (200..<300).contains(code) else {
            throw GitHubError(status: http?.statusCode ?? 0, message: "head check failed")
        }
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return ((obj["object"] as? [String: Any])?["sha"] as? String, http?.value(forHTTPHeaderField: "ETag"))
    }

    /// Every file in the branch: path -> blob sha.
    func tree() async throws -> [String: String] {
        let data = try await request(url("git/trees/\(branch)", query: "?recursive=1"))
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = obj["tree"] as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for e in entries where (e["type"] as? String) == "blob" {
            if let p = e["path"] as? String, let s = e["sha"] as? String { out[p] = s }
        }
        return out
    }

    func blob(_ sha: String) async throws -> Data {
        let data = try await request(url("git/blobs/\(sha)"))
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = obj["content"] as? String,
              let bytes = Data(base64Encoded: content, options: .ignoreUnknownCharacters)
        else { throw GitHubError(status: 0, message: "bad blob") }
        return bytes
    }

    private func encodePath(_ path: String) -> String {
        path.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? String($0)
        }.joined(separator: "/")
    }

    /// Current sha of a file, or nil if it does not exist.
    func sha(of path: String) async throws -> String? {
        do {
            let data = try await request(url("contents/\(encodePath(path))", query: "?ref=\(branch)"))
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["sha"] as? String
        } catch let e as GitHubError where e.status == 404 {
            return nil
        }
    }

    private func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// Write several files in ONE commit. Returns path -> new blob sha.
    @discardableResult
    func commit(_ files: [String: Data], message: String) async throws -> [String: String] {
        func once() async throws -> [String: String] {
            let ref = json(try await request(url("git/ref/heads/\(branch)")))
            guard let head = (ref["object"] as? [String: Any])?["sha"] as? String else {
                throw GitHubError(status: 0, message: "no branch \(branch)")
            }
            let commitObj = json(try await request(url("git/commits/\(head)")))
            guard let baseTree = (commitObj["tree"] as? [String: Any])?["sha"] as? String else {
                throw GitHubError(status: 0, message: "no tree")
            }
            var shas: [String: String] = [:]
            var entries: [[String: Any]] = []
            for (path, data) in files {
                let body = try JSONSerialization.data(withJSONObject: ["content": data.base64EncodedString(), "encoding": "base64"])
                let blob = json(try await request(url("git/blobs"), method: "POST", body: body))
                guard let sha = blob["sha"] as? String else { throw GitHubError(status: 0, message: "blob failed") }
                shas[path] = sha
                entries.append(["path": path, "mode": "100644", "type": "blob", "sha": sha])
            }
            let treeBody = try JSONSerialization.data(withJSONObject: ["base_tree": baseTree, "tree": entries])
            guard let tree = json(try await request(url("git/trees"), method: "POST", body: treeBody))["sha"] as? String else {
                throw GitHubError(status: 0, message: "tree failed")
            }
            let cBody = try JSONSerialization.data(withJSONObject: ["message": message, "tree": tree, "parents": [head]])
            guard let newCommit = json(try await request(url("git/commits"), method: "POST", body: cBody))["sha"] as? String else {
                throw GitHubError(status: 0, message: "commit failed")
            }
            let refBody = try JSONSerialization.data(withJSONObject: ["sha": newCommit, "force": false])
            _ = try await request(url("git/refs/heads/\(branch)"), method: "PATCH", body: refBody)
            return shas
        }
        do {
            return try await once()
        } catch let e as GitHubError where e.status == 422 || e.status == 409 {
            // Someone (Claude) pushed in between: build the commit again on top of theirs.
            return try await once()
        }
    }

    /// Create or replace a file. Returns the new blob sha.
    @discardableResult
    func put(_ path: String, _ content: Data, message: String, sha: String?) async throws -> String {
        func attempt(_ s: String?) async throws -> String {
            var body: [String: Any] = ["message": message, "content": content.base64EncodedString(), "branch": branch]
            if let s { body["sha"] = s }
            let data = try await request(url("contents/\(encodePath(path))"), method: "PUT",
                                         body: try JSONSerialization.data(withJSONObject: body))
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return ((obj?["content"] as? [String: Any])?["sha"] as? String) ?? ""
        }
        do {
            return try await attempt(sha)
        } catch let e as GitHubError where e.status == 409 || e.status == 422 {
            // Our sha was stale (or missing): look it up and try once more.
            return try await attempt(try await self.sha(of: path))
        }
    }
}

/// Minimal Keychain wrapper for the GitHub token.
enum Keychain {
    static let service = "com.nezih.pad"

    static func set(_ value: String, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
