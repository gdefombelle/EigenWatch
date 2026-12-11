import CryptoKit
import Foundation
import Security

struct WatchCredentials: Codable {
    let accountID: String
    let deviceID: String
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
}

struct PairingChallenge: Codable {
    let requestID: String
    let userCode: String
    let verificationURI: URL
    let verificationURIComplete: URL
    let expiresIn: Int
    let interval: Int
}

struct WatchAPI {
    enum UploadStage {
        case preparing, segments(sent: Int, total: Int), finalizing
    }

    typealias UploadProgress = @MainActor (UploadStage) -> Void

    enum Failure: Error {
        case configuration, invalidResponse
        case http(Int, String?)
        case missingSegments([Int])
        case pollDelay(Int)
        case rateLimited(Int)

        var retryable: Bool {
            switch self {
            case .http(let status, _): return status == 408 || status == 429 || status >= 500
            default: return false
            }
        }
    }

    private struct ErrorBody: Decodable {
        let error: String?
        let detail: String?
        let interval: Int?
        let missingSegments: [Int]?

        private enum CodingKeys: String, CodingKey {
            case error, detail, interval
            case missingSegments = "missing_segments"
        }
    }
    private struct TokenBody: Decodable {
        let userID: String?
        let deviceID: String?
        let clientID: String?
        let tokenType: String
        let accessToken: String
        let refreshToken: String
        let expiresIn: Int
    }

    private struct Manifest: Encodable {
        struct Segment: Encodable {
            let index: Int
            let durationMs: Int
            let sizeBytes: Int?
        }

        struct Marker: Encodable {
            let atMs: Int
        }

        struct Location: Encodable {
            let lat: Double
            let lng: Double
            let accuracyM: Double?
        }

        let startedAt: Date
        let endedAt: Date
        let timezone: String
        let segments: [Segment]
        let markers: [Marker]
        let location: Location?
    }

    private struct CaptureResponse: Decodable {
        enum State: String, Decodable { case receiving, processing, completed, failed }

        let captureID: UUID
        let state: State
        let sessionID: UUID?
        let title: String?
        let missingSegments: [Int]?

        var result: Capture.Result? {
            let status: Capture.Result.ProcessingStatus
            switch state {
            case .receiving: return nil
            case .processing: status = .processing
            case .completed: status = .ready
            case .failed: status = .failed
            }
            return Capture.Result(title: title, status: status, projectName: nil, threadName: nil)
        }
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

    var isCaptureUploadConfigured: Bool { prefix != nil }

    static func makeVerifier() throws -> String {
        var bytes = Data(count: 32)
        let result = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard result == errSecSuccess else { throw Failure.configuration }
        return base64URL(bytes)
    }

    private static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func beginPairing(verifier: String) async throws -> PairingChallenge {
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let payload = ["code_challenge": challenge, "code_challenge_method": "S256", "device_name": "Eigen Watch"]
        let data = try await request("v1/watch-pairing/requests", method: "POST", body: JSONEncoder().encode(payload))
        let pairing = try decode(PairingChallenge.self, from: data)
        let studioPairURL = "https://studio.eigenvertex.com/pair"
        let alphabet = Set("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        guard pairing.userCode.count == 6, pairing.userCode.allSatisfy(alphabet.contains),
              pairing.verificationURI.absoluteString == studioPairURL,
              pairing.verificationURIComplete.absoluteString == "\(studioPairURL)?code=\(pairing.userCode)",
              (10...128).contains(pairing.requestID.utf8.count),
              (1...300).contains(pairing.expiresIn),
              (1...60).contains(pairing.interval) else { throw Failure.invalidResponse }
        return pairing
    }

    func poll(_ challenge: PairingChallenge, verifier: String) async throws -> WatchCredentials {
        let payload = ["request_id": challenge.requestID, "code_verifier": verifier]
        let data = try await request("v1/watch-pairing/token", method: "POST", body: JSONEncoder().encode(payload))
        return try credentials(from: data)
    }

    func refresh(_ current: WatchCredentials) async throws -> WatchCredentials {
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "client_id", value: "eigen-watch"),
            URLQueryItem(name: "refresh_token", value: current.refreshToken)
        ]
        guard let query = form.percentEncodedQuery else { throw Failure.configuration }
        let body = Data(query.replacingOccurrences(of: "+", with: "%2B").utf8)
        let data = try await request("v1/auth/token", method: "POST", body: body,
                                     contentType: "application/x-www-form-urlencoded")
        let updated = try credentials(from: data, current: current)
        guard updated.accountID == current.accountID, updated.deviceID == current.deviceID else {
            throw Failure.invalidResponse
        }
        return updated
    }

    func revoke(_ credentials: WatchCredentials) async throws {
        _ = try await request("v1/watch-pairing/revoke", method: "POST",
                              body: JSONEncoder().encode(["refresh_token": credentials.refreshToken]))
    }

    private func credentials(from data: Data, current: WatchCredentials? = nil) throws -> WatchCredentials {
        let token = try decode(TokenBody.self, from: data)
        guard token.tokenType.caseInsensitiveCompare("Bearer") == .orderedSame,
              (token.clientID ?? current.map { _ in "eigen-watch" }) == "eigen-watch",
              let accountID = token.userID ?? current?.accountID, !accountID.isEmpty,
              let deviceID = token.deviceID ?? current?.deviceID, !deviceID.isEmpty,
              !token.accessToken.isEmpty, !token.refreshToken.isEmpty,
              token.expiresIn > 0 else { throw Failure.invalidResponse }
        return WatchCredentials(accountID: accountID, deviceID: deviceID, accessToken: token.accessToken,
                                refreshToken: token.refreshToken, expiresAt: Date().addingTimeInterval(Double(token.expiresIn)))
    }

    func upload(_ capture: Capture, store: CaptureStore, token: String,
                progress: UploadProgress? = nil) async throws -> Capture.Result {
        guard let endedAt = capture.endedAt else { throw Failure.invalidResponse }
        let path = try capturePath(capture)
        let response = try await putManifest(capture, endedAt: endedAt, path: path, store: store, token: token)
        if let result = response.result { return result }
        guard let missing = response.missingSegments else { throw Failure.invalidResponse }
        return try await complete(capture, path: path, missing: missing, store: store, token: token, progress: progress)
    }

    func uploadClosedSegments(_ capture: Capture, store: CaptureStore, token: String) async throws {
        guard capture.endedAt == nil, !capture.segments.isEmpty else { throw Failure.invalidResponse }
        let path = try capturePath(capture)
        // The current contract requires an end date. Stop replaces this provisional date.
        let provisionalEnd = max(Date.now, capture.date.addingTimeInterval(capture.duration))
        let response = try await putManifest(capture, endedAt: provisionalEnd, path: path, store: store, token: token)
        if response.result != nil { return }
        guard let missing = response.missingSegments else { throw Failure.invalidResponse }
        try await sendSegments(missing, for: capture, path: path, store: store, token: token, progress: nil)
    }

    private func putManifest(_ capture: Capture, endedAt: Date, path: String, store: CaptureStore,
                             token: String) async throws -> CaptureResponse {
        let timezone = TimeZone.current
        let manifest = Manifest(
            startedAt: capture.date, endedAt: endedAt, timezone: timezone.identifier,
            segments: try capture.segments.map { segment in
                let audio = store.audioURL(for: capture, index: segment.index)
                let size = (try? audio.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 > 0 ? $0 : nil }
                return Manifest.Segment(index: segment.index, durationMs: max(1, try milliseconds(segment.duration)),
                                        sizeBytes: size)
            },
            markers: try capture.markers.map { Manifest.Marker(atMs: try milliseconds($0.offset)) },
            location: capture.location.map {
                Manifest.Location(lat: $0.latitude, lng: $0.longitude,
                                  accuracyM: $0.horizontalAccuracy >= 0 ? $0.horizontalAccuracy : nil)
            }
        )
        let encoder = JSONEncoder()
        let dateFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: timezone)
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(dateFormat.format(date))
        }
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try await request(path, method: "PUT", body: encoder.encode(manifest), token: token)
        return try captureResponse(from: data, for: capture)
    }

    private func milliseconds(_ seconds: TimeInterval) throws -> Int {
        guard let value = Int(exactly: (seconds * 1_000).rounded()), value >= 0 else {
            throw Failure.invalidResponse
        }
        return value
    }

    private func sendSegments(_ indexes: [Int], for capture: Capture, path: String, store: CaptureStore,
                              token: String, progress: UploadProgress?) async throws {
        let expected = Set(capture.segments.map(\.index))
        let missing = Set(indexes)
        guard missing.isSubset(of: expected) else { throw Failure.invalidResponse }
        var sent = expected.count - missing.count
        if !missing.isEmpty { await progress?(.segments(sent: sent, total: expected.count)) }
        for index in missing.sorted() {
            try Task.checkCancellation()
            let audio = store.audioURL(for: capture, index: index)
            _ = try await request("\(path)/segments/\(index)", method: "PUT", file: audio, token: token)
            sent += 1
            await progress?(.segments(sent: sent, total: expected.count))
        }
    }

    private func complete(_ capture: Capture, path: String, missing: [Int], store: CaptureStore,
                          token: String, progress: UploadProgress?) async throws -> Capture.Result {
        try await sendSegments(missing, for: capture, path: path, store: store, token: token, progress: progress)
        await progress?(.finalizing)
        let data: Data
        do {
            data = try await request("\(path)/complete", method: "POST", token: token)
        } catch Failure.missingSegments(let missing) {
            guard !missing.isEmpty else { throw Failure.invalidResponse }
            try await sendSegments(missing, for: capture, path: path, store: store, token: token, progress: progress)
            await progress?(.finalizing)
            data = try await request("\(path)/complete", method: "POST", token: token)
        }
        guard let result = try captureResponse(from: data, for: capture).result else { throw Failure.invalidResponse }
        return result
    }

    func status(_ capture: Capture, store: CaptureStore, token: String) async throws -> Capture.Result {
        let path = try capturePath(capture)
        let data = try await request(path, method: "GET", token: token)
        let response = try captureResponse(from: data, for: capture)
        if let result = response.result { return result }
        guard let missing = response.missingSegments else { throw Failure.invalidResponse }
        return try await complete(capture, path: path, missing: missing, store: store, token: token, progress: nil)
    }

    private func capturePath(_ capture: Capture) throws -> String {
        guard let prefix else { throw Failure.configuration }
        return "\(prefix)/captures/\(capture.id.uuidString.lowercased())"
    }

    private func captureResponse(from data: Data, for capture: Capture) throws -> CaptureResponse {
        let response = try decode(CaptureResponse.self, from: data)
        guard response.captureID == capture.id,
              response.state == .receiving || response.sessionID != nil else { throw Failure.invalidResponse }
        return response
    }

    private func request(_ path: String, method: String, body: Data? = nil,
                         file: URL? = nil, token: String? = nil,
                         contentType: String = "application/json") async throws -> Data {
        var request = URLRequest(url: origin.appending(path: path))
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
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
            if http.statusCode == 429 {
                throw Failure.rateLimited(max(1, Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 30))
            }
            if http.statusCode == 400 && path == "v1/watch-pairing/token",
               let code = error?.error, code == "authorization_pending" || code == "slow_down" {
                throw Failure.pollDelay(max(1, min(60, error?.interval ?? (code == "slow_down" ? 10 : 5))))
            }
            if http.statusCode == 409, method == "POST", path.hasSuffix("/complete"),
               error?.error == "segments_missing", let missing = error?.missingSegments {
                throw Failure.missingSegments(missing)
            }
            throw Failure.http(http.statusCode, error?.error ?? error?.detail)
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
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.eigenvertex.watch.credentials",
         kSecAttrAccount as String: account]
    }

    static func load<T: Decodable>(_ type: T.Type, account: String) throws -> T? {
        var request = query(account)
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = item as? Data else { throw CocoaError(.coderReadCorrupt) }
        return try JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, account: String) throws {
        let query = query(account)
        let data = try JSONEncoder().encode(value)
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

    static func clear(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
