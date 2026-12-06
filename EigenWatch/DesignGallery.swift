import SwiftUI

enum WatchPage: Equatable {
    case home, recent, progress(UUID), detail(UUID), settings, pairing
    case microphone, location, ask, brief, followUp
}

enum DesignPreset: String, CaseIterable, Identifiable {
    case pairQR = "pair-qr", pairCode = "pair-code", pairWait = "pair-wait"
    case pairOK = "pair-ok", pairExpired = "pair-expired", microphone = "perm-mic"
    case home, homePending = "home-pending", recording = "rec", marker = "rec-mark"
    case longRecording = "rec-long", interrupted, location = "perm-loc"
    case saved = "after-saved", sending = "after-sending", transcribing = "after-trans"
    case ready = "after-ready", offline = "after-offline"
    case linked = "result-linked", inbox = "result-inbox", meeting = "result-meeting", recents
    case askListen = "ask-listen", askAnswer = "ask-answer", brief, followUp = "followup"
    case firstUse = "scen-A", meetingFlow = "scen-B", offlineFlow = "scen-C"

    var id: String { rawValue }

    var isScenario: Bool {
        self == .firstUse || self == .meetingFlow || self == .offlineFlow
    }

    var label: String {
        switch self {
        case .pairQR: String(localized: "Pairing · QR")
        case .pairCode: String(localized: "Pairing · backup code")
        case .pairWait: String(localized: "Pairing · waiting")
        case .pairOK: String(localized: "Pairing · confirmed")
        case .pairExpired: String(localized: "Pairing · expired")
        case .microphone: String(localized: "Microphone permission")
        case .home: String(localized: "Home")
        case .homePending: String(localized: "Home · queued")
        case .recording: String(localized: "Recording in progress")
        case .marker: String(localized: "Marker added")
        case .longRecording: String(localized: "Long recording")
        case .interrupted: String(localized: "Recording interrupted")
        case .location: String(localized: "Location permission")
        case .saved: String(localized: "Saved on the watch")
        case .sending: String(localized: "Uploading")
        case .transcribing: String(localized: "Transcribing")
        case .ready: String(localized: "Session ready")
        case .offline: String(localized: "Waiting for a connection")
        case .linked: String(localized: "Linked session")
        case .inbox: String(localized: "Inbox")
        case .meeting: String(localized: "Meeting")
        case .recents: String(localized: "Recents")
        case .askListen: String(localized: "Ask Eigen · listening")
        case .askAnswer: String(localized: "Ask Eigen · answer")
        case .brief: String(localized: "Meeting brief")
        case .followUp: String(localized: "Meeting follow-up")
        case .firstUse: String(localized: "A · First use")
        case .meetingFlow: String(localized: "B · Meeting")
        case .offlineFlow: String(localized: "C · Offline")
        }
    }

    var pairingScreen: PairingScreen.Phase {
        switch self {
        case .pairCode: .fallback
        case .pairWait: .waiting
        case .pairOK: .paired
        case .pairExpired: .expired
        default: .code
        }
    }
}

@MainActor
final class DesignSession: ObservableObject {
    enum Progress: Int {
        case offline = -1, saved, sending, transcribing, ready
    }

    let preset: DesignPreset?
    let initialPage: WatchPage
    @Published private(set) var captures: [Capture]
    @Published var phase: Recorder.Phase?
    @Published var elapsed: TimeInterval = 0
    @Published var markerOffsets: [TimeInterval] = []
    @Published var progress: Progress = .saved
    @Published var notice: String?
    @Published private(set) var progressCaptureID: UUID?
    private var hasMicrophone: Bool
    private(set) var asksForLocation: Bool
    private var allowsSampleLocation: Bool
    @Published private(set) var isOffline: Bool

    var isPreview: Bool { preset != nil }

    init(_ preset: DesignPreset?) {
        self.preset = preset
        hasMicrophone = preset != .firstUse && preset != .microphone
        asksForLocation = preset == .firstUse
        allowsSampleLocation = preset != .firstUse && preset != .location
        isOffline = preset == .offlineFlow || preset == .offline || preset == .homePending
        guard let preset else {
            initialPage = .home
            captures = []
            return
        }

        let atlas = String(localized: "Project Atlas")
        let sample = Self.capture(hour: 10, minute: 42, seconds: 15,
                                  title: String(localized: "Follow up with the sensor supplier"),
                                  project: atlas, status: .ready)
        let idea = Self.capture(hour: 9, minute: 12, seconds: 22,
                                title: String(localized: "Product idea: onboarding"), project: atlas, status: .ready)
        let meeting = Self.capture(hour: 10, minute: 0, seconds: 2_772,
                                   title: String(localized: "Product committee: Q1 decisions"),
                                   thread: String(localized: "Thread · Product committee"), markers: [1_392, 1_865],
                                   status: .ready)
        let inbox = Self.capture(hour: 18, minute: 52, seconds: 41,
                                 title: String(localized: "Note on the shipping quote"), status: .ready)
        let queued = Self.capture(hour: 18, minute: 40, seconds: 72)
        captures = [idea]

        switch preset {
        case .pairQR, .pairCode, .pairWait, .pairOK, .pairExpired, .firstUse:
            initialPage = .pairing
            if preset == .firstUse { captures = [] }
        case .microphone: initialPage = .microphone
        case .home, .meetingFlow: initialPage = .home
        case .homePending, .offlineFlow:
            initialPage = .home
            captures = [queued, preset == .homePending ? Self.capture(hour: 18, minute: 52, seconds: 41) : meeting, idea]
        case .recording, .marker, .longRecording, .interrupted:
            initialPage = .home
            phase = preset == .interrupted ? .interrupted : .recording
            switch preset {
            case .marker: elapsed = 1_392; markerOffsets = [1_392]
            case .longRecording: elapsed = 3_753; markerOffsets = [1_392, 1_865]
            case .interrupted: elapsed = 760
            default: elapsed = 15
            }
        case .location, .saved, .sending, .transcribing, .ready, .offline:
            progressCaptureID = sample.id
            switch preset {
            case .sending: progress = .sending
            case .transcribing: progress = .transcribing
            case .ready: progress = .ready
            case .offline: progress = .offline
            default: break
            }
            var capture = sample
            if preset != .ready { capture.result = nil }
            captures = [capture]
            initialPage = preset == .location ? .location : .progress(capture.id)
        case .linked, .inbox, .meeting:
            let capture = preset == .meeting ? meeting : preset == .inbox ? inbox : sample
            captures = [capture, idea]
            initialPage = .detail(capture.id)
        case .recents:
            initialPage = .recent
            var processing = sample
            processing.result = .init(title: nil, status: .processing, projectName: nil, threadName: nil)
            captures = [queued, processing, inbox, meeting, idea]
            progressCaptureID = queued.id
            progress = .sending
        case .askListen, .askAnswer: initialPage = .ask
        case .brief: initialPage = .brief
        case .followUp: initialPage = .followUp
        }
    }

    func begin() -> WatchPage {
        guard hasMicrophone else { return .microphone }
        elapsed = 0
        markerOffsets = []
        notice = nil
        phase = .recording
        return .home
    }

    func allowMicrophone() -> WatchPage {
        hasMicrophone = true
        return begin()
    }

    func denyMicrophone() {
        notice = String(localized: "Microphone disabled in Settings")
    }

    func finish() -> WatchPage {
        phase = nil
        let now = Date()
        let capture = Capture(
            id: UUID(), date: now, segments: [.init(index: 0, duration: elapsed)],
            markers: markerOffsets.map { .init(id: UUID(), date: now, offset: $0) }, endedAt: now
        )
        captures.insert(capture, at: 0)
        progressCaptureID = capture.id
        progress = isOffline ? .offline : .saved
        return asksForLocation ? .location : .progress(capture.id)
    }

    func finishLocationChoice(allow: Bool) -> WatchPage {
        asksForLocation = false
        allowsSampleLocation = allow
        return progressCaptureID.map(WatchPage.progress) ?? .home
    }

    func toggleConnection() {
        isOffline.toggle()
        if progress != .ready { progress = isOffline ? .offline : .saved }
    }

    func advanceProgress(of id: UUID) async {
        guard preset?.isScenario == true, id == progressCaptureID, !isOffline, progress != .ready else { return }
        while let next = Progress(rawValue: progress.rawValue + 1) {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !isOffline, id == progressCaptureID, let index = captures.firstIndex(where: { $0.id == id }) else { return }
            if next == .ready {
                let meeting = preset == .meetingFlow
                captures[index].result = .init(
                    title: meeting ? String(localized: "Product committee: Q1 decisions") : String(localized: "Follow up with the sensor supplier"),
                    status: .ready,
                    projectName: meeting ? nil : String(localized: "Project Atlas"),
                    threadName: meeting ? String(localized: "Thread · Product committee") : nil
                )
            }
            progress = next
        }
    }

    func status(for capture: Capture) -> Progress? {
        guard isPreview else { return nil }
        if capture.result?.status == .ready { return .ready }
        if capture.result?.status == .processing { return .transcribing }
        if capture.id == progressCaptureID { return progress }
        return isOffline ? .offline : .saved
    }

    func place(for capture: Capture) -> String? {
        guard isPreview, allowsSampleLocation, capture.result?.status == .ready else { return nil }
        if capture.result?.threadName != nil { return String(localized: "Paris 2nd district") }
        if capture.result?.projectName != nil { return String(localized: "Lyon 7th district") }
        return nil
    }

    private static func capture(hour: Int, minute: Int, seconds: TimeInterval, title: String? = nil,
                                project: String? = nil, thread: String? = nil, markers: [TimeInterval] = [],
                                status: Capture.Result.ProcessingStatus? = nil) -> Capture {
        let start = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now
        return Capture(id: UUID(), date: start, segments: [.init(index: 0, duration: seconds)],
                       markers: markers.map { .init(id: UUID(), date: start.addingTimeInterval($0), offset: $0) },
                       endedAt: start.addingTimeInterval(seconds),
                       result: status.map { .init(title: title, status: $0, projectName: project, threadName: thread) })
    }
}

#if DEBUG || EIGEN_DESIGN_GALLERY
struct DesignGallery: View {
    let exit: () -> Void
    @StateObject private var selection: Selection

    private final class Selection: ObservableObject {
        @Published var preset: DesignPreset?
        init(_ preset: DesignPreset?) { self.preset = preset }
    }

    init(preset: DesignPreset? = nil, exit: @escaping () -> Void) {
        self.exit = exit
        _selection = StateObject(wrappedValue: Selection(preset))
    }

    var body: some View {
        if let preset = selection.preset {
            CaptureView(preset: preset, exitPreview: { selection.preset = nil })
                .id(preset)
        } else {
            WatchCanvas { _ in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            backButton(action: exit)
                            watchText(String(localized: "Design gallery"), 14, weight: .semibold)
                        }
                        watchText(String(localized: "Demo · sample data"), 11, color: WatchPalette.secondary)
                        group(String(localized: "Scenarios"), presets: DesignPreset.allCases.filter(\.isScenario))
                        group(String(localized: "Screens"), presets: DesignPreset.allCases.filter { !$0.isScenario })
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func group(_ title: String, presets: [DesignPreset]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            watchText(title, 11, weight: .semibold, color: WatchPalette.secondary)
                .padding(.leading, 3)
            ForEach(presets) { preset in
                WatchPill(preset.label, height: 38, size: 12) { selection.preset = preset }
                    .accessibilityIdentifier("design.\(preset.rawValue)")
            }
        }
    }
}
#endif
