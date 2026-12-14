import CryptoKit
import SoundbrennerAppUI
import Foundation

struct TeamMember: Codable, Equatable, Sendable {
    let id: String
    let name: String
    var avatarURL: URL? = nil
    var email: String? = nil
}

struct TeamMonthlyUsage: Codable, Equatable, Sendable {
    let month: String
    let requests: Int
    let imagesGenerated: Int
    let adReviews: Int
}

struct TeamSession: Codable, Sendable {
    let token: String
    let member: TeamMember
    let expiresAt: Int64
    let monthlyLimitCents: Int
    var loginEmail: String? = nil
    var teamBillingAvailable: Bool? = nil
    var currentMonthUsage: TeamMonthlyUsage? = nil

    var accountEmail: String? { member.email ?? loginEmail }

    var supportsTeamBilling: Bool { teamBillingAvailable ?? true }

    var hasExpiry: Bool { expiresAt != 9_007_199_254_740_991 }

    var isExpired: Bool {
        isExpired(at: .now)
    }

    func isExpired(at date: Date) -> Bool {
        hasExpiry && date.timeIntervalSince1970 * 1_000 >= Double(expiresAt)
    }
}

enum GenerationCredential: Sendable {
    case personalOpenAI(String)
    case team(String)
    case gemini(String)

    func openAIRequest(_ path: String, method: String) throws -> URLRequest {
        let base: URL
        let token: String
        switch self {
        case .personalOpenAI(let key):
            base = URL(string: "https://api.openai.com")!
            token = key
        case .team(let session):
            base = TeamAccessService.baseURL
            token = session
        case .gemini:
            throw AppError.missingAPIKey
        }
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    func geminiGenerateRequest(model: String) throws -> (request: URLRequest, usesTeamProxy: Bool) {
        switch self {
        case .team(let session):
            var request = URLRequest(url: TeamAccessService.baseURL.appending(path: "v1/gemini/generate"))
            request.httpMethod = "POST"
            request.setValue("Bearer \(session)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            return (request, true)
        case .gemini(let apiKey):
            var request = URLRequest(
                url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!
            )
            request.httpMethod = "POST"
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            return (request, false)
        case .personalOpenAI:
            throw AppError.missingGeminiAPIKey
        }
    }
}

struct TeamAccessError: LocalizedError {
    let status: Int
    let message: String
    var code: String? = nil
    var errorDescription: String? { message }
    var isInvalidSession: Bool {
        guard status == 401 else { return false }
        if let code { return code == "invalid_session" }
        return [
            "Your Soundbrenner session has expired. Sign in again.",
            "Sign in to Mediaforge again.",
        ].contains(message)
    }
}

final class MediaforgeNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum TeamAccessService {
    static let baseURL: URL = {
#if DEBUG
        if let raw = ProcessInfo.processInfo.environment["MEDIAFORGE_LOCAL_TEAM_URL"],
           let url = URL(string: raw),
           url.scheme == "http", ["127.0.0.1", "localhost", "::1"].contains(url.host ?? ""),
           url.user == nil, url.password == nil, url.query == nil, url.fragment == nil {
            return url
        }
#endif
        return URL(string: "https://mediaforge-api.soundbrenner.workers.dev")!
    }()

    private struct Status: Decodable {
        let member: TeamMember
        let expiresAt: Int64
        let monthlyLimitCents: Int
        let teamBillingAvailable: Bool?
        let currentMonthUsage: TeamMonthlyUsage?
    }

    private struct ErrorEnvelope: Decodable {
        struct Detail: Decodable { let message: String; let code: String? }
        let error: Detail
    }

    private static let session = URLSession(
        configuration: .ephemeral, delegate: MediaforgeNoRedirectDelegate(), delegateQueue: nil
    )

    @MainActor
    static func signInWithGoogle() async throws -> TeamSession {
        struct Pending: Decodable { let pending: Bool? }
        return try await MacGoogleSignIn.run {
            try await send("account/google/start", method: "POST", timeout: 20)
        } finish: { proof in
            let body = try JSONEncoder().encode(["proof": proof])
            let data = try await responseData("account/google/finish", method: "POST", body: body, timeout: 30)
            if try JSONDecoder().decode(Pending.self, from: data).pending == true { return nil }
            return try JSONDecoder().decode(TeamSession.self, from: data)
        }
    }

    static func verify(_ session: TeamSession) async throws -> TeamSession {
        let status: Status = try await send("account/session", token: session.token, timeout: 12)
        return TeamSession(
            token: session.token,
            member: status.member,
            expiresAt: status.expiresAt,
            monthlyLimitCents: status.monthlyLimitCents,
            loginEmail: session.loginEmail,
            teamBillingAvailable: status.teamBillingAvailable ?? session.teamBillingAvailable,
            currentMonthUsage: status.currentMonthUsage ?? session.currentMonthUsage
        )
    }

    static func signOut(_ token: String) async throws {
        struct Confirmation: Decodable { let signedOut: Bool }
        let _: Confirmation = try await send("account/logout", method: "POST", token: token)
    }

    static func isAuthenticatedPortrait(_ url: URL) -> Bool {
        url.scheme == baseURL.scheme && url.host == baseURL.host && url.port == baseURL.port && url.path == "/account/portrait"
    }

    static func cachedPortraitFile(for url: URL) -> URL? {
        guard isAuthenticatedPortrait(url),
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return caches.appendingPathComponent("Mediaforge/Avatars/\(digest).jpg", isDirectory: false)
    }

    static func loadPortrait(url: URL, token: String) async -> URL? {
        guard let fileURL = cachedPortraitFile(for: url) else { return url }
        if FileManager.default.fileExists(atPath: fileURL.path) { return fileURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              !data.isEmpty else { return nil }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private static func send<T: Decodable>(
        _ path: String,
        method: String = "GET",
        token: String? = nil,
        body: Data? = nil,
        timeout: TimeInterval = 150
    ) async throws -> T {
        let data = try await responseData(path, method: method, token: token, body: body, timeout: timeout)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func responseData(
        _ path: String, method: String, token: String? = nil, body: Data? = nil, timeout: TimeInterval
    ) async throws -> Data {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppError.invalidResponse }
        let decoder = JSONDecoder()
        guard (200..<300).contains(http.statusCode) else {
            let detail = try? decoder.decode(ErrorEnvelope.self, from: data)
            throw TeamAccessError(status: http.statusCode, message: detail?.error.message ?? "Mediaforge team sign-in is unavailable.", code: detail?.error.code)
        }
        return data
    }
}
