import Foundation
import Security

struct WatchCredentials: Codable {
    let accountID: String
    let deviceID: String
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
}

struct PairingChallenge: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURIComplete: URL
    let expiresIn: Int
    let interval: Int
}

struct WatchAPI {
    enum Failure: Error {
        case configuration, invalidResponse
        case http(Int, String?)

        var retryable: Bool {
            switch self {
            case .http(let status, _): return status == 408 || status == 429 || status >= 500
            default: return false
            }
        }
    }

    private struct ErrorBody: Decodable { let error: String }
    private struct TokenBody: Decodable {
        let accountID: String
        let deviceID: String
        let accessToken: String
        let refreshToken: String
        let expiresIn: Int
    }

    private struct Manifest: Encodable {
        let startedAt: Date
        let endedAt: Date
        let segments: [Capture.Segment]
        let markers: [Capture.Marker]
        let location: Capture.Location?
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private let session: URLSession
    private let origin = URL(string: "https://api.eigenvertex.com")!
    private let prefix: String?

    init(bundle: Bundle = .main, session: URLSession? = nil) {
        let path = bundle.object(forInfoDictionaryKey: "EigenWatchAPIPath") as? String ?? ""
        let parts = path.split(separator: "/")
        let safeCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        prefix = !parts.isEmpty && parts.allSatisfy {
            $0.unicodeScalars.allSatisfy(safeCharacters.contains)
        } ? parts.joined(separator: "/") : nil
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.httpShouldSetCookies = false
        self.session = session ?? URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    var isConfigured: Bool { prefix != nil }

    func beginPairing() async throws -> PairingChallenge {
        let data = try await request("pairings", method: "POST", body: Data("{}".utf8))
        let challenge = try decode(PairingChallenge.self, from: data)
        let url = challenge.verificationURIComplete
        guard url.scheme == "https", url.host() == "app.eigenvertex.com", url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil,
              url.path == "/pair-watch", url.absoluteString.utf8.count <= 106,
              !url.absoluteString.contains(challenge.deviceCode),
              !challenge.userCode.isEmpty, challenge.userCode.count <= 16,
              !challenge.deviceCode.isEmpty, (1...1800).contains(challenge.expiresIn),
              (1...60).contains(challenge.interval) else { throw Failure.invalidResponse }
        return challenge
    }

    func poll(_ challenge: PairingChallenge) async throws -> WatchCredentials {
        try await token("pairings/token", body: ["device_code": challenge.deviceCode])
    }

    func refresh(_ credentials: WatchCredentials) async throws -> WatchCredentials {
        let updated = try await token("token/refresh", body: ["refresh_token": credentials.refreshToken])
        guard updated.accountID == credentials.accountID, updated.deviceID == credentials.deviceID else {
            throw Failure.invalidResponse
        }
        return updated
    }

    func revoke(_ credentials: WatchCredentials) async throws {
        _ = try await request("token/revoke", method: "POST",
                              body: JSONEncoder().encode(["refresh_token": credentials.refreshToken]))
    }

    private func token(_ path: String, body: [String: String]) async throws -> WatchCredentials {
        let data = try await request(path, method: "POST", body: JSONEncoder().encode(body))
        let token = try decode(TokenBody.self, from: data)
        guard !token.accountID.isEmpty, !token.deviceID.isEmpty, !token.accessToken.isEmpty,
              !token.refreshToken.isEmpty, token.expiresIn > 0 else { throw Failure.invalidResponse }
        return WatchCredentials(accountID: token.accountID, deviceID: token.deviceID, accessToken: token.accessToken,
                                refreshToken: token.refreshToken, expiresAt: Date().addingTimeInterval(Double(token.expiresIn)))
    }

    func upload(_ capture: Capture, store: CaptureStore, token: String) async throws -> Capture.Result {
        guard let endedAt = capture.endedAt else { throw Failure.invalidResponse }
        let path = "captures/\(capture.id.uuidString.lowercased())"
        let manifest = Manifest(startedAt: capture.date, endedAt: endedAt, segments: capture.segments,
                                markers: capture.markers, location: capture.location)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.keyEncodingStrategy = .convertToSnakeCase
        _ = try await request(path, method: "PUT", body: encoder.encode(manifest), token: token)
        for segment in capture.segments {
            try Task.checkCancellation()
            let audio = store.audioURL(for: capture, index: segment.index)
            _ = try await request("\(path)/segments/\(segment.index)", method: "PUT", file: audio, token: token)
        }
        let data = try await request("\(path)/complete", method: "PUT", token: token)
        return try decode(Capture.Result.self, from: data)
    }

    func status(_ capture: Capture, token: String) async throws -> Capture.Result {
        let data = try await request("captures/\(capture.id.uuidString.lowercased())", method: "GET", token: token)
        return try decode(Capture.Result.self, from: data)
    }

    private func request(_ path: String, method: String, body: Data? = nil,
                         file: URL? = nil, token: String? = nil) async throws -> Data {
        guard let prefix else { throw Failure.configuration }
        var request = URLRequest(url: origin.appending(path: "\(prefix)/\(path)"))
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }

        let data: Data
        let response: URLResponse
        if let file {
            request.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
            (data, response) = try await session.upload(for: request, fromFile: file)
        } else {
            (data, response) = try await session.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let error = try? JSONDecoder().decode(ErrorBody.self, from: data)
            throw Failure.http(http.statusCode, error?.error)
        }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        // Keep acronym capitalization in Swift while the wire format uses snake case.
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { path in
            let key = path.last!.stringValue
            let parts = key.split(separator: "_")
            let name = (parts.first.map(String.init) ?? key) + parts.dropFirst().map {
                switch $0 {
                case "id": return "ID"
                case "uri": return "URI"
                default: return $0.prefix(1).uppercased() + $0.dropFirst()
                }
            }.joined()
            return WireKey(stringValue: name)
        }
        return try decoder.decode(type, from: data)
    }

    private struct WireKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
}

enum WatchKeychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.eigenvertex.watch.credentials",
        kSecAttrAccount as String: "device"
    ]

    static func load() throws -> WatchCredentials? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = item as? Data else { throw CocoaError(.coderReadCorrupt) }
        return try JSONDecoder().decode(WatchCredentials.self, from: data)
    }

    static func save(_ credentials: WatchCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let values = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            try check(SecItemAdd(item as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
