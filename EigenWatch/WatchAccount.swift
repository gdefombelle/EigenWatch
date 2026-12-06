import Combine
import Foundation

@MainActor
final class WatchAccount: ObservableObject {
    struct Pending {
        let challenge: PairingChallenge
        let expiresAt: Date
    }

    @Published private(set) var credentials: WatchCredentials?
    @Published private(set) var pending: Pending?
    @Published private(set) var isPairing = false
    @Published private(set) var isSyncing = false
    @Published private(set) var uploadingCaptureID: UUID?
    @Published private(set) var isDisconnecting = false
    @Published private(set) var pairingNotice: String?
    @Published private(set) var syncNotice: String?

    private let api = WatchAPI()
    private var pairingTask: Task<Void, Never>?

    var isConfigured: Bool { api.isConfigured }

    init(isPreview: Bool = false) {
        guard !isPreview else { return }
        do { credentials = try WatchKeychain.load() }
        catch { pairingNotice = String(localized: "Could not read the watch credentials.") }
    }

    func pair() {
        guard api.isConfigured, credentials == nil, !isPairing else { return }
        isPairing = true
        pairingNotice = nil
        pairingTask = Task { [weak self] in await self?.runPairing() }
    }

    func cancelPairing() { pairingTask?.cancel() }

    private func runPairing() async {
        defer {
            pending = nil
            isPairing = false
            pairingTask = nil
        }

        do {
            let challenge = try await api.beginPairing()
            try Task.checkCancellation()
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(challenge.expiresIn))
            pending = Pending(challenge: challenge, expiresAt: Date().addingTimeInterval(Double(challenge.expiresIn)))
            var interval = challenge.interval
            while clock.now < deadline {
                try await clock.sleep(until: min(deadline, clock.now.advanced(by: .seconds(interval))))
                guard clock.now < deadline else { break }
                do {
                    let credentials = try await api.poll(challenge)
                    try Task.checkCancellation()
                    try WatchKeychain.save(credentials)
                    self.credentials = credentials
                    return
                } catch WatchAPI.Failure.http(_, "authorization_pending") {
                    continue
                } catch WatchAPI.Failure.http(_, "slow_down") {
                    interval += 5
                } catch WatchAPI.Failure.http(429, _) {
                    interval += 5
                } catch WatchAPI.Failure.http(_, "expired_token") {
                    break
                } catch WatchAPI.Failure.http(_, "access_denied") {
                    pairingNotice = String(localized: "Pairing was declined.")
                    return
                } catch let error as URLError where error.code != .cancelled {
                    interval = min(60, interval * 2)
                } catch let error as WatchAPI.Failure where error.retryable {
                    interval = min(60, interval * 2)
                }
            }
            pairingNotice = String(localized: "Code expired. Request a new code.")
        } catch {
            if !Task.isCancelled { pairingNotice = String(localized: "Could not pair with Eigen. Try again.") }
        }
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
            try WatchKeychain.clear()
            self.credentials = nil
            syncNotice = nil
        } catch {
            pairingNotice = String(localized: "Could not disconnect. Check your connection and try again.")
        }
    }

    func sync(using recorder: Recorder) async {
        guard api.isConfigured, credentials != nil, !isSyncing, !isDisconnecting,
              recorder.active == nil else { return }
        guard recorder.captures.contains(where: {
            ($0.accountID == nil || $0.accountID == credentials?.accountID)
                && ($0.result == nil || $0.result?.status == .processing)
        }) else { return }

        isSyncing = true
        syncNotice = nil
        defer { isSyncing = false }
        for var capture in recorder.captures {
            guard !Task.isCancelled, recorder.active == nil,
                  let credentials, !isDisconnecting else { return }
            guard capture.accountID == nil || capture.accountID == credentials.accountID,
                  capture.result == nil || capture.result?.status == .processing else { continue }
            uploadingCaptureID = capture.result == nil ? capture.id : nil
            defer { uploadingCaptureID = nil }
            do {
                if capture.accountID == nil {
                    capture.accountID = credentials.accountID
                    try recorder.update(capture)
                }
                let result = try await syncCapture(capture, store: recorder.store)
                capture.result = result
                try recorder.update(capture)
            } catch {
                if Task.isCancelled { return }
                if self.credentials == nil { return }
                syncNotice = String(localized: "Sync unavailable. Your audio is saved on this watch.")
            }
        }
    }

    private func syncCapture(_ capture: Capture, store: CaptureStore) async throws -> Capture.Result {
        var current = try await validCredentials()
        do {
            return try await transfer(capture, store: store, token: current.accessToken)
        } catch WatchAPI.Failure.http(401, _) {
            current = try await validCredentials(forceRefresh: true)
            return try await transfer(capture, store: store, token: current.accessToken)
        }
    }

    private func validCredentials(forceRefresh: Bool = false) async throws -> WatchCredentials {
        guard let credentials else { throw WatchAPI.Failure.configuration }
        if !forceRefresh, credentials.expiresAt.timeIntervalSinceNow > 30 { return credentials }
        do {
            let updated = try await api.refresh(credentials)
            try WatchKeychain.save(updated)
            self.credentials = updated
            return updated
        } catch WatchAPI.Failure.http(let status, let error) where status == 401 || error == "invalid_grant" {
            try WatchKeychain.clear()
            self.credentials = nil
            pairingNotice = String(localized: "Watch authorization expired. Pair again to resume sync.")
            throw WatchAPI.Failure.http(status, error)
        }
    }

    private func transfer(_ capture: Capture, store: CaptureStore, token: String) async throws -> Capture.Result {
        if capture.result != nil { return try await api.status(capture, token: token) }
        return try await api.upload(capture, store: store, token: token)
    }
}
