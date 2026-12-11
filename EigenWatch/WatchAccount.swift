import Combine
import Foundation
import Network

@MainActor
final class WatchAccount: ObservableObject {
    enum SyncIssue: Equatable {
        case network, temporary, rejected

        var message: String {
            switch self {
            case .network: String(localized: "Network unavailable")
            case .temporary: String(localized: "Automatic retry")
            case .rejected: String(localized: "Sync failed")
            }
        }
    }

    struct Pending: Codable {
        let challenge: PairingChallenge
        let expiresAt: Date
    }

    private struct PairingAttempt: Codable {
        let verifier: String
        var pending: Pending?
    }

    @Published private(set) var credentials: WatchCredentials?
    @Published private(set) var pending: Pending?
    @Published private(set) var isPairing = false
    @Published private(set) var pairingExpired = false
    @Published private(set) var isSyncing = false
    @Published private(set) var syncingCaptureID: UUID?
    @Published private(set) var uploadStage: WatchAPI.UploadStage?
    @Published private(set) var networkPathSatisfied = false
    @Published private(set) var syncIssues: [UUID: SyncIssue] = [:]
    @Published private(set) var isDisconnecting = false
    @Published private(set) var pairingNotice: String?

    private let api = WatchAPI()
    private let networkMonitor = NWPathMonitor()
    private let isPreview: Bool
    private var pairingTask: Task<Void, Never>?
    private var preuploaded: (captureID: UUID, segmentCount: Int)?
    private var rejectedPreuploadID: UUID?

    var isUploadConfigured: Bool { api.isCaptureUploadConfigured }
    var hasSyncConnectionError: Bool { syncIssues.values.contains(.network) }

    init(isPreview: Bool = false) {
        self.isPreview = isPreview
        guard !isPreview else { return }
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.networkPathSatisfied = available
            }
        }
        networkMonitor.start(queue: DispatchQueue(label: "com.eigenvertex.watch.network"))
        do { credentials = try WatchKeychain.load(WatchCredentials.self, account: "device") }
        catch { pairingNotice = String(localized: "Could not read the watch credentials.") }
    }

    deinit { networkMonitor.cancel() }

    func pair(newCode: Bool = false) {
        guard !isPreview, credentials == nil, newCode || !isPairing else { return }
        let previous = pairingTask
        previous?.cancel()
        pending = nil
        pairingExpired = false
        pairingNotice = nil
        isPairing = true
        pairingTask = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled, let self else { return }
            if self.credentials == nil { await self.runPairing(newCode: newCode) }
            else { self.isPairing = false }
        }
    }

    func cancelPairing() {
        pairingTask?.cancel()
        isPairing = false
        pending = nil
    }

    private func runPairing(newCode: Bool) async {
        defer { if !Task.isCancelled { isPairing = false } }

        do {
            if newCode { try WatchKeychain.clear(account: "pairing") }
            var attempt = try WatchKeychain.load(PairingAttempt.self, account: "pairing")
            if (attempt?.pending?.expiresAt ?? .distantPast) <= .now {
                let fresh = try PairingAttempt(verifier: WatchAPI.makeVerifier())
                try WatchKeychain.save(fresh, account: "pairing")
                attempt = fresh
            }
            guard var attempt else { throw WatchAPI.Failure.configuration }
            if attempt.pending == nil {
                while attempt.pending == nil {
                    try Task.checkCancellation()
                    do {
                        let startedAt = Date.now
                        let challenge = try await api.beginPairing(verifier: attempt.verifier)
                        try Task.checkCancellation()
                        attempt.pending = Pending(challenge: challenge,
                                                  expiresAt: startedAt.addingTimeInterval(Double(challenge.expiresIn)))
                        try WatchKeychain.save(attempt, account: "pairing")
                    } catch WatchAPI.Failure.rateLimited(let seconds) {
                        try await waitForNetwork(seconds: seconds)
                    } catch let error as URLError where error.code != .cancelled {
                        try await waitForNetwork(seconds: 5)
                    } catch let error as WatchAPI.Failure where error.retryable {
                        try await waitForNetwork(seconds: 5)
                    }
                }
            }
            guard let request = attempt.pending else { throw WatchAPI.Failure.configuration }
            pending = request
            pairingNotice = nil
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(max(0, request.expiresAt.timeIntervalSinceNow)))
            var interval = request.challenge.interval
            while clock.now < deadline {
                try await clock.sleep(until: min(deadline, clock.now.advanced(by: .seconds(interval))))
                guard clock.now < deadline else { break }
                do {
                    let credentials = try await api.poll(request.challenge, verifier: attempt.verifier)
                    // The exchange can be consumed even if this screen has just closed.
                    try WatchKeychain.save(credentials, account: "device")
                    self.credentials = credentials
                    syncIssues.removeAll()
                    pending = nil
                    pairingNotice = nil
                    try WatchKeychain.clear(account: "pairing")
                    return
                } catch WatchAPI.Failure.pollDelay(let seconds) {
                    interval = seconds
                    pairingNotice = nil
                } catch WatchAPI.Failure.rateLimited(let seconds) {
                    interval = seconds
                    pairingNotice = String(localized: "Waiting for a connection")
                } catch WatchAPI.Failure.http(400, "expired_token"), WatchAPI.Failure.http(400, "invalid_grant") {
                    break
                } catch WatchAPI.Failure.http(400, "access_denied") {
                    try WatchKeychain.clear(account: "pairing")
                    pending = nil
                    pairingNotice = String(localized: "Pairing was declined.")
                    return
                } catch let error as URLError where error.code != .cancelled {
                    interval = min(60, interval * 2)
                    pairingNotice = String(localized: "Waiting for a connection")
                } catch let error as WatchAPI.Failure where error.retryable {
                    interval = min(60, interval * 2)
                    pairingNotice = String(localized: "Waiting for a connection")
                }
            }
            try Task.checkCancellation()
            try WatchKeychain.clear(account: "pairing")
            pending = nil
            pairingNotice = nil
            pairingExpired = true
        } catch {
            if !Task.isCancelled {
                pending = nil
                pairingNotice = String(localized: "Could not pair with Eigen. Try again.")
            }
        }
    }

    private func waitForNetwork(seconds: Int) async throws {
        pairingNotice = String(localized: "Waiting for a connection")
        try await Task.sleep(for: .seconds(seconds))
    }

    func disconnect() async {
        guard let credentials, !isDisconnecting, !isSyncing else { return }
        isDisconnecting = true
        pairingNotice = nil
        defer { isDisconnecting = false }
        do {
            do {
                try await api.revoke(credentials)
            } catch WatchAPI.Failure.http(401, _) {
                // Already invalidated by the server.
            }
            try WatchKeychain.clear(account: "device")
            self.credentials = nil
            syncIssues.removeAll()
        } catch {
            pairingNotice = String(localized: "Could not disconnect. Check your connection and try again.")
        }
    }

    func canRetry(_ capture: Capture) -> Bool {
        guard let credentials, isUploadConfigured,
              !isSyncing, !isDisconnecting,
              capture.accountID == nil || capture.accountID == credentials.accountID else { return false }
        return capture.result == nil || capture.result?.status == .processing
    }

    func sync(using recorder: Recorder, only captureID: UUID? = nil, excluding excludedID: UUID? = nil) async {
        // A request can bring up a path that the network monitor does not report as ready yet.
        guard !Task.isCancelled, api.isCaptureUploadConfigured, let accountID = credentials?.accountID,
              !isSyncing, !isDisconnecting else { return }
        if let active = recorder.active {
            guard captureID == nil else { return }
            await syncOpenCapture(active, using: recorder, accountID: accountID)
            guard !Task.isCancelled, recorder.active == nil, credentials?.accountID == accountID else { return }
        }
        let ids = recorder.captures.reversed().compactMap { capture -> UUID? in
            guard capture.id != excludedID,
                  captureID == nil || capture.id == captureID,
                  capture.accountID == nil || capture.accountID == accountID,
                  capture.result == nil || capture.result?.status == .processing,
                  captureID != nil || syncIssues[capture.id] != .rejected else { return nil }
            return capture.id
        }
        guard !ids.isEmpty else { return }

        isSyncing = true
        defer { isSyncing = false }
        for id in ids {
            guard !Task.isCancelled, recorder.active == nil,
                  credentials?.accountID == accountID else { return }
            guard var capture = recorder.captures.first(where: { $0.id == id }) else { continue }
            syncingCaptureID = id
            uploadStage = capture.result == nil ? .preparing : nil
            defer {
                syncingCaptureID = nil
                uploadStage = nil
            }
            do {
                if capture.accountID == nil {
                    capture.accountID = accountID
                    try recorder.update(capture)
                }
                // Finish this capture even if SwiftUI cancels its polling task as the scene changes.
                let queuedCapture = capture
                let transfer = Task { try await syncCapture(queuedCapture, store: recorder.store) }
                let result = try await transfer.value
                clearConnectionErrors()
                capture.result = result
                try recorder.update(capture)
                syncIssues[id] = nil
            } catch {
                guard credentials != nil else { return }
                switch error {
                case let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
                                                   .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost].contains(error.code):
                    syncIssues[id] = .network
                    return
                case WatchAPI.Failure.rateLimited(_):
                    syncIssues[id] = .temporary
                    return
                case is URLError:
                    syncIssues[id] = .temporary
                case let error as WatchAPI.Failure where error.retryable:
                    syncIssues[id] = .temporary
                default:
                    syncIssues[id] = .rejected
                }
            }
        }
    }

    private func syncOpenCapture(_ active: Capture, using recorder: Recorder, accountID: String) async {
        guard !active.segments.isEmpty, active.accountID == nil || active.accountID == accountID,
              preuploaded?.captureID != active.id || preuploaded?.segmentCount != active.segments.count,
              rejectedPreuploadID != active.id else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            var capture = active
            if capture.accountID == nil {
                capture.accountID = accountID
                try recorder.update(capture)
            }
            let snapshot = capture
            let transfer = Task {
                try await withAccessToken { token in
                    try await api.uploadClosedSegments(snapshot, store: recorder.store, token: token)
                }
            }
            try await transfer.value
            preuploaded = (snapshot.id, snapshot.segments.count)
            clearConnectionErrors()
            syncIssues[snapshot.id] = nil
        } catch {
            // The final manifest will retry the full list of missing segments after Stop.
            if let failure = error as? WatchAPI.Failure, !failure.retryable,
               case .http(let status, _) = failure, (400..<500).contains(status) {
                rejectedPreuploadID = active.id
            }
        }
    }

    private func clearConnectionErrors() {
        if hasSyncConnectionError { syncIssues = syncIssues.filter { $0.value != .network } }
    }

    func forgetSyncIssue(for captureID: UUID) {
        syncIssues[captureID] = nil
    }

    private func syncCapture(_ capture: Capture, store: CaptureStore) async throws -> Capture.Result {
        try await withAccessToken { token in
            try await transfer(capture, store: store, token: token)
        }
    }

    private func withAccessToken<Result>(_ request: (String) async throws -> Result) async throws -> Result {
        var current = try await validCredentials()
        do {
            return try await request(current.accessToken)
        } catch WatchAPI.Failure.http(401, _) {
            current = try await validCredentials(forceRefresh: true)
            return try await request(current.accessToken)
        }
    }

    private func validCredentials(forceRefresh: Bool = false) async throws -> WatchCredentials {
        guard let credentials else { throw WatchAPI.Failure.configuration }
        if !forceRefresh, credentials.expiresAt.timeIntervalSinceNow > 30 { return credentials }
        do {
            let updated = try await api.refresh(credentials)
            try WatchKeychain.save(updated, account: "device")
            self.credentials = updated
            return updated
        } catch WatchAPI.Failure.http(let status, let error) where status == 400 || status == 401 {
            try WatchKeychain.clear(account: "device")
            self.credentials = nil
            pairingNotice = String(localized: "Watch authorization expired. Pair again to resume sync.")
            throw WatchAPI.Failure.http(status, error)
        }
    }

    private func transfer(_ capture: Capture, store: CaptureStore, token: String) async throws -> Capture.Result {
        if capture.result != nil { return try await api.status(capture, store: store, token: token) }
        uploadStage = .preparing
        return try await api.upload(capture, store: store, token: token) { [weak self] stage in
            self?.uploadStage = stage
        }
    }
}
