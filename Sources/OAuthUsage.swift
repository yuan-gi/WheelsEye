import Foundation

// 11-27 pet0.0：从桌宠的 src/Usage.swift 拷来（方案 2：冒充 Claude Code 的 OAuth 登录读额度）。
// 只在 Wheel's eye「高级」里打开后才用，默认关。登录信息存 ~/Library/Application Support/WheelsEye/auth.json。
import CryptoKit
import Security

// 一个额度窗口：用了百分之几、什么时候重置
struct UsageWindow {
    var pct: Double
    var resetsAt: Date?
}

struct UsageSnapshot {
    var session: UsageWindow   // 5 小时
    var week: UsageWindow      // 本周
    var fetchedAt: Date
}

enum UsageError: Error {
    case notLoggedIn
    case http(Int, String)
    case badResponse
    case network(String)
    case noPendingLogin

    var describe: String {
        switch self {
        case .notLoggedIn: return "还没登录或登录已过期"
        case .http(let code, let body): return "服务器返回 \(code) \(body)"
        case .badResponse: return "服务器返回的内容看不懂"
        case .network(let m): return "网络问题：\(m)"
        case .noPendingLogin: return "先点「打开浏览器登录」"
        }
    }
}

// 登录（和 Claude Code 同一套 OAuth 流程，参考开源项目 Clauddy，MIT 协议）+ 读取额度
final class UsageService {
    static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    static let redirect = "https://platform.claude.com/oauth/code/callback"
    static let authorizeURL = "https://claude.ai/oauth/authorize"
    static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let scope = "org:create_api_key user:profile user:inference"
    static let userAgent = "claude-cli/2.1.181 (external, cli)"

    struct Tokens: Codable {
        var access_token: String
        var refresh_token: String?
        var expires_at: Double // 毫秒
    }

    private var tokens: Tokens?
    private var pendingVerifier: String?
    private var pendingState: String?
    private var refreshWaiters: [(Result<String, UsageError>) -> Void] = []

    init() {
        if let data = try? Data(contentsOf: WheelsEyePaths.auth) {
            tokens = try? JSONDecoder().decode(Tokens.self, from: data)
        }
    }

    var isLoggedIn: Bool { tokens != nil }
    var hasPendingLogin: Bool { pendingVerifier != nil }

    private func saveTokens(_ t: Tokens?) {
        tokens = t
        let path = WheelsEyePaths.auth.path
        if let t = t, let data = try? JSONEncoder().encode(t) {
            FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        } else {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    func logout() {
        saveTokens(nil)
    }

    // 让下一次请求先刷新 token（收到 401 时用）
    func expireAccessToken() {
        guard var t = tokens else { return }
        t.expires_at = 0
        saveTokens(t)
    }

    private static func base64url(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func randomString(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return base64url(Data(bytes))
    }

    // 第 1 步：生成浏览器授权网址
    func beginLogin() -> URL {
        let verifier = Self.randomString(32)
        let challenge = Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomString(32)
        pendingVerifier = verifier
        pendingState = state
        var c = URLComponents(string: Self.authorizeURL)!
        c.queryItems = [
            URLQueryItem(name: "code", value: "true"),
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirect),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        return c.url!
    }

    // 第 2 步：用网页上复制回来的「code#state」换 token
    func completeLogin(pasted: String, _ done: @escaping (Result<Void, UsageError>) -> Void) {
        let raw = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let verifier = pendingVerifier else {
            done(.failure(.noPendingLogin))
            return
        }
        let parts = raw.components(separatedBy: "#")
        let code = parts[0]
        let state = parts.count > 1 ? parts[1] : (pendingState ?? "")
        let body: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "state": state,
            "code_verifier": verifier,
            "client_id": Self.clientID,
            "redirect_uri": Self.redirect,
        ]
        Self.send(Self.jsonPost(Self.tokenURL, body)) { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .failure(let e):
                done(.failure(e))
            case .success(let j):
                guard let access = j["access_token"] as? String else {
                    done(.failure(.badResponse))
                    return
                }
                let expiresIn = Self.number(j["expires_in"]) ?? 3600
                self.saveTokens(Tokens(access_token: access,
                                       refresh_token: j["refresh_token"] as? String,
                                       expires_at: Date().timeIntervalSince1970 * 1000 + expiresIn * 1000))
                self.pendingVerifier = nil
                self.pendingState = nil
                done(.success(()))
            }
        }
    }

    private func withValidToken(_ done: @escaping (Result<String, UsageError>) -> Void) {
        guard let t = tokens else {
            done(.failure(.notLoggedIn))
            return
        }
        if t.expires_at - Date().timeIntervalSince1970 * 1000 > 60_000 {
            done(.success(t.access_token))
            return
        }
        guard let rt = t.refresh_token else {
            done(.failure(.notLoggedIn))
            return
        }
        refreshWaiters.append(done)
        if refreshWaiters.count > 1 { return } // 已经有一个刷新在路上了
        let body = ["grant_type": "refresh_token", "refresh_token": rt, "client_id": Self.clientID]
        Self.send(Self.jsonPost(Self.tokenURL, body)) { [weak self] r in
            guard let self = self else { return }
            let result: Result<String, UsageError>
            switch r {
            case .success(let j):
                if let access = j["access_token"] as? String {
                    let expiresIn = Self.number(j["expires_in"]) ?? 3600
                    self.saveTokens(Tokens(access_token: access,
                                           refresh_token: (j["refresh_token"] as? String) ?? rt,
                                           expires_at: Date().timeIntervalSince1970 * 1000 + expiresIn * 1000))
                    result = .success(access)
                } else {
                    result = .failure(.badResponse)
                }
            case .failure(let e):
                if case .http(let code, _) = e, code == 400 || code == 401 || code == 403 {
                    result = .failure(.notLoggedIn)
                } else {
                    result = .failure(e)
                }
            }
            let waiters = self.refreshWaiters
            self.refreshWaiters = []
            for w in waiters { w(result) }
        }
    }

    // 第 3 步：读取额度
    func fetchUsage(_ done: @escaping (Result<UsageSnapshot, UsageError>) -> Void) {
        withValidToken { r in
            switch r {
            case .failure(let e):
                done(.failure(e))
            case .success(let token):
                var req = URLRequest(url: Self.usageURL)
                req.timeoutInterval = 20
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
                req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
                Self.send(req) { r2 in
                    switch r2 {
                    case .failure(let e):
                        done(.failure(e))
                    case .success(let j):
                        if let snap = Self.parseUsage(j) {
                            done(.success(snap))
                        } else {
                            done(.failure(.badResponse))
                        }
                    }
                }
            }
        }
    }

    static func parseUsage(_ j: [String: Any]) -> UsageSnapshot? {
        func window(_ any: Any?) -> UsageWindow? {
            guard let o = any as? [String: Any], let u = number(o["utilization"]) else { return nil }
            return UsageWindow(pct: u, resetsAt: parseDate(o["resets_at"] as? String))
        }
        var session = window(j["five_hour"])
        var week = window(j["seven_day"])
        if let limits = j["limits"] as? [[String: Any]] {
            for l in limits {
                guard let kind = l["kind"] as? String, let p = number(l["percent"]) else { continue }
                let w = UsageWindow(pct: p, resetsAt: parseDate(l["resets_at"] as? String))
                if kind == "session" && session == nil { session = w }
                if kind == "weekly_all" && week == nil { week = w }
            }
        }
        if session == nil && week == nil {
            // 没有在用的窗口时服务器可能给 null，这时当作 0%
            if j["five_hour"] == nil && j["seven_day"] == nil && j["limits"] == nil { return nil }
        }
        return UsageSnapshot(session: session ?? UsageWindow(pct: 0, resetsAt: nil),
                             week: week ?? UsageWindow(pct: 0, resetsAt: nil),
                             fetchedAt: Date())
    }

    static func number(_ a: Any?) -> Double? {
        if let n = a as? NSNumber { return n.doubleValue }
        return nil
    }

    static func parseDate(_ s: String?) -> Date? {
        guard var s = s else { return nil }
        if let r = s.range(of: #"\.\d+"#, options: .regularExpression) {
            s.removeSubrange(r)
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    private static func jsonPost(_ url: URL, _ body: [String: String]) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    // 发请求，结果一律回到主线程
    private static func send(_ req: URLRequest, _ done: @escaping (Result<[String: Any], UsageError>) -> Void) {
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let result: Result<[String: Any], UsageError>
            if let err = err {
                result = .failure(.network(err.localizedDescription))
            } else {
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let body = data ?? Data()
                if !(200..<300).contains(status) {
                    let text = String(data: body, encoding: .utf8) ?? ""
                    result = .failure(.http(status, String(text.prefix(160))))
                } else if let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
                    result = .success(obj)
                } else {
                    result = .failure(.badResponse)
                }
            }
            DispatchQueue.main.async { done(result) }
        }.resume()
    }
}
