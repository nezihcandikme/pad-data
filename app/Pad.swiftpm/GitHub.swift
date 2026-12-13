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
