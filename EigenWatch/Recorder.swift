import AVFoundation
import Combine
import CoreLocation
import UserNotifications
import WatchKit

@MainActor
final class Recorder: NSObject, ObservableObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate,
    CLLocationManagerDelegate {
    enum Phase { case recording, paused, interrupted }

    @Published private(set) var phase: Phase?
    @Published private(set) var active: Capture?
    @Published private(set) var captures: [Capture] = []
    @Published private(set) var isStarting = false
    @Published private(set) var notice: String?
    @Published private(set) var playingID: UUID?
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var recordingReminderAt: TimeInterval?
    @Published private(set) var storageUsed: Int?

    let store = CaptureStore()
    static let backgroundReminderPreference = "backgroundRecordingReminders"
    private static let reminderInterval: TimeInterval = 15 * 60
    private static let reminderID = "eigen-watch-recording-reminder"
    private let audioSession = AVAudioSession.sharedInstance()
    private let locationManager = CLLocationManager()
    private var locationCaptureID: UUID?
    private var recording: AVAudioRecorder?
    private var segmentIndex = 0
    private var rotation: Task<Void, Never>?
    private var interruptionObserver: AnyCancellable?
    private var player: AVAudioPlayer?
    private var playbackSegments: [URL] = []
    private var nextReminder = reminderInterval

    init(isPreview: Bool = false) {
        super.init()
        guard !isPreview else { return }
        cancelBackgroundReminder()
        do {
            var stored = try store.load()
            if let unfinished = stored.first(where: { $0.endedAt == nil }) {
                active = unfinished
                elapsed = unfinished.duration
                nextReminder = (floor(elapsed / Self.reminderInterval) + 1) * Self.reminderInterval
                phase = .interrupted
                stored.removeAll { $0.id == unfinished.id }
                for index in stored.indices where stored[index].endedAt == nil {
                    stored[index].endedAt = stored[index].date.addingTimeInterval(stored[index].duration)
                    try store.save(stored[index])
                }
            }
            captures = stored.filter { !$0.segments.isEmpty }
        } catch {
            notice = String(localized: "Could not read the recording library.")
        }
        refreshStorage()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        interruptionObserver = NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .sink { [weak self] notification in
                guard let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
                let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                Task { @MainActor [weak self] in
                    self?.handleInterruption(type: type, options: options)
                }
            }
    }

    func start(accountID: String?, includeLocation: Bool) async {
        guard active == nil, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        notice = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            notice = String(localized: "Allow microphone access in Settings.")
            return
        }

        stopPlayback()
        let capture = Capture(id: UUID(), date: Date(), accountID: accountID)
        do {
            try store.requireCapacity()
            try store.save(capture)
            active = capture
            elapsed = 0
            nextReminder = Self.reminderInterval
            recordingReminderAt = nil
            openSegment()
            if phase == .recording, includeLocation { requestLocation(for: capture.id) }
        } catch CaptureStore.StorageError.limitReached {
            notice = String(localized: "Storage is low. Delete a local recording to make room.")
        } catch {
            notice = String(localized: "Could not save a new recording.")
        }
    }

    func pause() {
        guard phase == .recording else { return }
        phase = .paused
        closeSegment()
        deactivate()
    }

    func resume() {
        guard active != nil, phase != .recording else { return }
        openSegment()
    }

    func dismissRecordingReminder() {
        recordingReminderAt = nil
    }

    private func checkRecordingReminder() {
        guard elapsed >= nextReminder else { return }
        nextReminder = (floor(elapsed / Self.reminderInterval) + 1) * Self.reminderInterval
        recordingReminderAt = elapsed
        scheduleBackgroundReminder()
    }

    private func scheduleBackgroundReminder() {
        guard UserDefaults.standard.bool(forKey: Self.backgroundReminderPreference) else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Check your recording")
        content.body = String(localized: "Open Eigen Watch to check your recording.")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, nextReminder - elapsed), repeats: false)
        let request = UNNotificationRequest(identifier: Self.reminderID, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func cancelBackgroundReminder() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.reminderID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.reminderID])
    }

    func mark() {
        guard phase == .recording, var capture = active, let recording else { return }
        capture.markers.append(.init(id: UUID(), date: Date(), offset: capture.duration + recording.currentTime))
        do {
            try update(capture)
            WKInterfaceDevice.current().play(.click)
        } catch {
            notice = String(localized: "Could not save the marker.")
        }
    }

    func stop() {
        phase = .paused
        recordingReminderAt = nil
        closeSegment()
        deactivate()
        guard var capture = active else { return }
        capture.endedAt = Date()
        do {
            try store.save(capture)
            if capture.segments.isEmpty {
                try store.remove(capture)
            } else {
                captures.insert(capture, at: 0)
            }
            refreshStorage()
            locationCaptureID = nil
            active = nil
            phase = nil
            notice = capture.segments.isEmpty ? String(localized: "No audio was captured.") : nil
            WKInterfaceDevice.current().play(.stop)
        } catch {
            notice = String(localized: "Could not finish saving. Tap Stop to retry.")
        }
    }

    func update(_ capture: Capture) throws {
        try store.save(capture)
        if active?.id == capture.id {
            active = capture
        } else if let index = captures.firstIndex(where: { $0.id == capture.id }) {
            captures[index] = capture
        }
    }

    func refreshStorage() {
        storageUsed = try? store.usage()
    }

    func deleteLocal(_ capture: Capture) throws {
        if playingID == capture.id { stopPlayback() }
        try store.remove(capture)
        captures.removeAll { $0.id == capture.id }
        refreshStorage()
        notice = nil
    }

    private func openSegment() {
        guard let capture = active else { return }
        let isStartingOrResuming = phase != .recording
        notice = nil
        do {
            try store.requireCapacity()
            if isStartingOrResuming {
                try audioSession.setCategory(.playAndRecord, mode: .default)
                try? audioSession.setAllowHapticsAndSystemSoundsDuringRecording(true)
                try audioSession.setActive(true)
            }
            segmentIndex = (capture.segments.last?.index ?? -1) + 1
            let url = store.audioURL(for: capture, index: segmentIndex)
            let recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 24_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 48_000
            ])
            recorder.delegate = self
            guard recorder.record(forDuration: 60) else { throw CocoaError(.fileWriteUnknown) }
            recording = recorder
            phase = .recording
            if isStartingOrResuming { scheduleBackgroundReminder() }
            rotation = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self, self.recording === recorder else { return }
                    self.elapsed = (self.active?.duration ?? 0) + recorder.currentTime
                    self.checkRecordingReminder()
                }
            }
        } catch CaptureStore.StorageError.limitReached {
            phase = .paused
            refreshStorage()
            deactivate()
            notice = String(localized: "Storage is low. Stop, then delete a local recording to make room.")
        } catch {
            phase = .interrupted
            deactivate()
            notice = String(localized: "Could not start the next audio segment. Tap Resume to retry.")
        }
    }

    private func closeSegment() {
        rotation?.cancel()
        rotation = nil
        guard let recorder = recording, var capture = active else { return }
        recording = nil
        recorder.stop()
        guard let duration = store.duration(at: recorder.url) else {
            let finalizedDuration = capture.duration
            capture.markers.removeAll { $0.offset > finalizedDuration }
            active = capture
            try? FileManager.default.removeItem(at: recorder.url)
            return
        }
        capture.segments.append(.init(index: segmentIndex, duration: duration))
        elapsed = capture.duration
        do {
            try update(capture)
        } catch {
            active = capture
            phase = .interrupted
            deactivate()
            notice = String(localized: "Audio saved. Free some space before resuming.")
        }
    }

    private func handleInterruption(type: UInt, options: UInt) {
        if type == AVAudioSession.InterruptionType.began.rawValue {
            if phase == .recording {
                phase = .interrupted
                closeSegment()
                notice = String(localized: "Recording interrupted.")
            }
            stopPlayback()
        } else if phase == .interrupted,
                  AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
            resume()
        }
    }

    private func requestLocation(for id: UUID) {
        locationCaptureID = id
        switch locationManager.authorizationStatus {
        case .notDetermined: locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: locationManager.requestLocation()
        default: locationCaptureID = nil
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self, let id = self.locationCaptureID,
                  self.locationManager.authorizationStatus != .notDetermined else { return }
            self.requestLocation(for: id)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, location.horizontalAccuracy >= 0,
              abs(location.timestamp.timeIntervalSinceNow) < 300 else { return }
        let value = Capture.Location(latitude: (location.coordinate.latitude * 1_000).rounded() / 1_000,
                                     longitude: (location.coordinate.longitude * 1_000).rounded() / 1_000,
                                     horizontalAccuracy: max(100, location.horizontalAccuracy))
        Task { @MainActor [weak self] in
            guard let self, var capture = self.active, capture.id == self.locationCaptureID else { return }
            self.locationCaptureID = nil
            capture.location = value
            try? self.update(capture)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Task { @MainActor [weak self] in self?.locationCaptureID = nil }
    }

    func togglePlayback(of capture: Capture) {
        let wasPlaying = playingID == capture.id
        stopPlayback()
        guard !wasPlaying, active == nil, !isStarting else { return }
        playbackSegments = capture.segments.map { store.audioURL(for: capture, index: $0.index) }
        do {
            try audioSession.setCategory(.playback, mode: .default)
            try audioSession.setActive(true)
            playingID = capture.id
            playNextSegment()
        } catch {
            playbackFailed()
        }
    }

    private func playNextSegment() {
        guard !playbackSegments.isEmpty else { stopPlayback(); return }
        do {
            let player = try AVAudioPlayer(contentsOf: playbackSegments.removeFirst())
            player.delegate = self
            guard player.play() else { playbackFailed(); return }
            self.player = player
        } catch {
            playbackFailed()
        }
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        playbackSegments.removeAll()
        if playingID != nil { deactivate() }
        playingID = nil
    }

    private func playbackFailed() {
        stopPlayback()
        deactivate()
        notice = String(localized: "Playback unavailable.")
    }

    private func deactivate() {
        cancelBackgroundReminder()
        try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let id = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in
            guard let self, let active = self.recording, ObjectIdentifier(active) == id else { return }
            self.closeSegment()
            guard self.phase == .recording else { return }
            if flag, let segment = self.active?.segments.last,
               segment.index == self.segmentIndex, segment.duration >= 59 {
                self.openSegment()
            } else {
                self.phase = .interrupted
                self.deactivate()
                self.notice = String(localized: "Recording interrupted. Tap Resume to continue.")
            }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        audioRecorderDidFinishRecording(recorder, successfully: false)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let active = self.player, ObjectIdentifier(active) == id else { return }
            if flag { self.playNextSegment() } else { self.playbackFailed() }
        }
    }
}
