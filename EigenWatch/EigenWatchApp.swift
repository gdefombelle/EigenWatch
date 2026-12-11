import Combine
import SwiftUI
import UserNotifications
import WatchKit

@main
struct EigenWatchApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                SplashGate {
                    #if DEBUG || EIGEN_DESIGN_GALLERY
                    WatchDebugRoot()
                    #else
                    CaptureView()
                    #endif
                }
            }
            ._statusBarHidden(true)
            .onOpenURL { WatchRecordingLaunch.shared.open($0) }
        }
    }
}

#if DEBUG || EIGEN_DESIGN_GALLERY
private struct WatchDebugRoot: View {
    private final class Presentation: ObservableObject {
        @Published var showsGallery: Bool
        let firstPreset: DesignPreset?

        init(arguments: [String] = ProcessInfo.processInfo.arguments) {
            if let flag = arguments.firstIndex(of: "-eigen-screen"), arguments.indices.contains(flag + 1) {
                firstPreset = DesignPreset(rawValue: arguments[flag + 1])
            } else {
                firstPreset = nil
            }
            showsGallery = firstPreset != nil || arguments.contains("-eigen-design")
        }
    }

    @StateObject private var presentation = Presentation()
    @ObservedObject private var recordingLaunch = WatchRecordingLaunch.shared

    var body: some View {
        Group {
            if presentation.showsGallery && !recordingLaunch.isPending {
                DesignGallery(preset: presentation.firstPreset) { presentation.showsGallery = false }
            } else {
                CaptureView(openGallery: { presentation.showsGallery = true })
            }
        }
        .onChange(of: recordingLaunch.isPending, initial: true) { _, isPending in
            if isPending { presentation.showsGallery = false }
        }
    }
}
#endif

struct CaptureView: View {
    private struct SyncTrigger: Equatable {
        let isVisible: Bool
        let accountID: String?
        let latestCaptureID: UUID?
        let isRecording: Bool
    }

    private struct DemoSyncTrigger: Equatable {
        let captureID: UUID?
        let isOffline: Bool
    }

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("attachCaptureLocation") private var includeLocation = false
    @AppStorage(Recorder.backgroundReminderPreference) private var backgroundReminders = false
    @ObservedObject private var recordingLaunch = WatchRecordingLaunch.shared
    @StateObject private var recorder: Recorder
    @StateObject private var account: WatchAccount
    @StateObject private var demo: DesignSession
    @StateObject private var presentation: Presentation
    private let openGallery: (() -> Void)?
    private let exitPreview: (() -> Void)?

    private final class Presentation: ObservableObject {
        @Published var page: WatchPage
        @Published var deleting: Capture?
        @Published var deleteFailed = false
        @Published var showsDemoControls = false
        @Published var markerToast: TimeInterval?
        var captureReturnPage: WatchPage = .home
        @Published var reminderPermissionUnavailable = false
        var toastTask: Task<Void, Never>?

        init(page: WatchPage, markerToast: TimeInterval?) {
            self.page = page
            self.markerToast = markerToast
        }
    }

    init(preset: DesignPreset? = nil, openGallery: (() -> Void)? = nil, exitPreview: (() -> Void)? = nil) {
        let demo = DesignSession(preset)
        _demo = StateObject(wrappedValue: demo)
        _recorder = StateObject(wrappedValue: Recorder(isPreview: preset != nil))
        _account = StateObject(wrappedValue: WatchAccount(isPreview: preset != nil))
        _presentation = StateObject(wrappedValue: Presentation(
            page: demo.initialPage, markerToast: preset == .marker ? demo.elapsed : nil
        ))
        self.openGallery = openGallery
        self.exitPreview = exitPreview
    }

    private var phase: Recorder.Phase? { demo.isPreview ? demo.phase : recorder.phase }
    private var captures: [Capture] { demo.isPreview ? demo.captures : recorder.captures }
    private var elapsed: TimeInterval { demo.isPreview ? demo.elapsed : recorder.elapsed }
    private var notice: String? { demo.isPreview ? demo.notice : recorder.notice }

    var body: some View {
        WatchCanvas(fillsDisplay: phase == nil && presentation.page == .pairing) { layout in
            if let phase {
                if phase == .recording {
                    WatchFittingContent { recording(layout: layout) }
                } else {
                    WatchFittingContent { interrupted(phase) }
                }
            } else {
                switch presentation.page {
                case .home: WatchFittingContent { home(layout: layout) }
                case .recent: recent
                case .progress(let id):
                    if let capture = capture(id) {
                        WatchFittingContent { progress(capture, layout: layout) }
                    }
                case .detail(let id):
                    if let capture = capture(id) { detail(capture) }
                case .settings: settings
                case .pairing:
                    PairingScreen(layout: layout, account: account, initialPhase: demo.preset?.pairingScreen ?? .code, sampleCode: demo.isPreview,
                                  back: { presentation.page = demo.isPreview ? .home : .settings },
                                  continuePairing: { presentation.page = .home })
                case .microphone:
                    DemoPermissionScreen(.microphone, allow: { presentation.page = demo.allowMicrophone() },
                                         deny: { demo.denyMicrophone(); presentation.page = .home })
                case .location:
                    DemoPermissionScreen(.location,
                                         allow: { finishLocationChoice(allow: true) },
                                         allowOnce: { finishLocationChoice(allow: true) },
                                         deny: { finishLocationChoice(allow: false) })
                case .ask:
                    EigenQuestionScreen(listening: demo.preset == .askListen)
                case .brief:
                    MeetingBriefScreen(startRecording: startRecording)
                case .followUp:
                    MeetingFollowUpScreen()
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if let exitPreview {
                HStack(spacing: 4) {
                    iconButton(.grid, diameter: 25, label: String(localized: "Return to design gallery"), action: exitPreview)
                    if demo.preset?.isScenario == true {
                        iconButton(.options, diameter: 25, label: String(localized: "Demo controls")) {
                            presentation.showsDemoControls = true
                        }
                    }
                }
                .padding(.leading, 16)
                .offset(y: -30)
            }
        }
        .preference(key: WatchSplashSuppression.self,
                    value: !demo.isPreview && (recorder.active != nil || recorder.playingID != nil))
        .onChange(of: recordingLaunch.isPending, initial: true) { _, isPending in
            guard isPending, !demo.isPreview, recordingLaunch.consume() else { return }
            startRecording()
        }
        .onChange(of: recorder.recordingReminderAt) { _, reminderAt in
            guard reminderAt != nil, scenePhase == .active else { return }
            WKInterfaceDevice.current().play(.notification)
        }
        .task(id: phase) {
            guard demo.preset?.isScenario == true, phase == .recording else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                demo.elapsed += 1
            }
        }
        .task(id: DemoSyncTrigger(captureID: demo.progressCaptureID, isOffline: demo.isOffline)) {
            if let id = demo.progressCaptureID { await demo.advanceProgress(of: id) }
        }
        .task(id: SyncTrigger(isVisible: scenePhase != .background, accountID: account.credentials?.accountID,
                              latestCaptureID: recorder.captures.first?.id, isRecording: recorder.active != nil)) {
            guard !demo.isPreview, scenePhase != .background, account.credentials != nil else { return }
            while !Task.isCancelled {
                await account.sync(using: recorder, excluding: presentation.deleting?.id)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .onReceive(recorder.$active.map { $0?.segments.count }.removeDuplicates()) { count in
            guard !demo.isPreview, let count, count > 0 else { return }
            Task { await account.sync(using: recorder) }
        }
        .onChange(of: account.networkPathSatisfied) { _, satisfied in
            guard satisfied, scenePhase != .background || recorder.phase == .recording else { return }
            Task { await account.sync(using: recorder, excluding: presentation.deleting?.id) }
        }
        .confirmationDialog(String(localized: "Demo controls"), isPresented: $presentation.showsDemoControls) {
            if demo.phase == .recording {
                Button(String(localized: "Skip ahead 10 minutes")) { demo.elapsed += 600 }
                Button(String(localized: "Simulate interruption")) { demo.phase = .interrupted }
            }
            Button(demo.isOffline ? String(localized: "Restore connection") : String(localized: "Go offline")) {
                demo.toggleConnection()
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .confirmationDialog(String(localized: "Delete audio from this watch?"), isPresented: Binding(
            get: { presentation.deleting != nil },
            set: { if !$0 { presentation.deleting = nil } }
        ), titleVisibility: .visible, presenting: presentation.deleting) { capture in
            Button(String(localized: "Delete"), role: .destructive) {
                guard account.syncingCaptureID != capture.id else {
                    presentation.deleteFailed = true
                    return
                }
                do {
                    try recorder.deleteLocal(capture)
                    account.forgetSyncIssue(for: capture.id)
                    presentation.page = .recent
                } catch { presentation.deleteFailed = true }
            }
        }
        .alert(String(localized: "Could not delete the recording"), isPresented: $presentation.deleteFailed) {
            Button(String(localized: "OK"), role: .cancel) {}
        }
    }

    private func home(layout: WatchLayout) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                iconButton(.list, diameter: 32, label: String(localized: "Recent recordings")) { presentation.page = .recent }
                Spacer()
                watchText("Eigen", 14, weight: .semibold)
                Spacer()
                Color.clear.frame(width: 32, height: 32)
            }
            Spacer(minLength: 0)
            Button(action: startRecording) {
                VStack(spacing: 6) {
                    Circle().strokeBorder(.white, lineWidth: 4)
                        .frame(width: layout.recordRing, height: layout.recordRing)
                        .overlay {
                            Circle().fill(WatchPalette.red)
                                .frame(width: layout.recordDisc, height: layout.recordDisc)
                        }
                    watchText(String(localized: "Record"), 17, weight: .semibold, lineHeight: 21)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(recorder.isStarting)
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                if let notice {
                    watchText(notice, 12, color: WatchPalette.secondary).lineLimit(2)
                } else if demo.isOffline {
                    let pending = captures.filter { $0.result == nil }.count
                    let message = pending == 0 ? String(localized: "Offline") :
                        pending == 1 ? String(localized: "1 recording queued") : String(localized: "\(pending) recordings queued")
                    HStack(spacing: 5) {
                        WatchIcon(.offline, size: 13)
                        watchText(message, 12, color: WatchPalette.secondary)
                    }
                    .foregroundStyle(WatchPalette.secondary)
                } else if !demo.isPreview, account.credentials == nil {
                    Button { presentation.page = .pairing } label: {
                        detailLabel(String(localized: "Watch not paired"), icon: .watch, color: WatchPalette.orange)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(String(localized: "Pair My Watch"))
                } else if !demo.isPreview && !account.isUploadConfigured {
                    detailLabel(String(localized: "Sync unavailable in this version"), icon: .watch, color: WatchPalette.orange)
                } else if account.syncingCaptureID != nil {
                    watchText(String(localized: "Uploading recordings…"), 12, color: WatchPalette.secondary)
                } else if account.hasSyncConnectionError {
                    detailLabel(String(localized: "Network unavailable"), icon: .offline, color: WatchPalette.orange)
                } else if layout.showsExtraDetail, let title = captures.first?.result?.title {
                    watchText(String(localized: "Latest: \(title)"), 12, color: WatchPalette.secondary).lineLimit(1)
                }
            }
            .multilineTextAlignment(.center)
            .frame(minHeight: 18)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, layout.isShort ? 4 : 10)
    }

    private func recording(layout: WatchLayout) -> some View {
        let markers = demo.isPreview ? demo.markerOffsets : (recorder.active?.markers.map(\.offset) ?? [])
        let timerSize: CGFloat = layout.timerSize(elapsed: elapsed)

        return VStack(spacing: layout.isShort ? 2 : 4) {
            HStack(spacing: 6) {
                Circle().fill(WatchPalette.red).frame(width: 8, height: 8)
                watchText(String(localized: "Recording in progress"), 12, weight: .semibold, color: WatchPalette.recording)
            }
            .frame(height: layout.isShort ? 15 : 18)
            watchText(duration(elapsed), timerSize, weight: .semibold, lineHeight: timerSize * 1.05)
                .monospacedDigit()
                .tracking(-0.02 * timerSize)
                .accessibilityLabel(String(localized: "Recorded duration"))
                .accessibilityValue(duration(elapsed))
                .onLongPressGesture(perform: pause)
            if recorder.recordingReminderAt != nil {
                WatchPill(String(localized: "Continue recording"), height: 34, size: 13,
                          action: recorder.dismissRecordingReminder)
                    .accessibilityHint(String(localized: "Dismiss the reminder and keep recording"))
            } else {
                HStack(spacing: 8) {
                    AudioBars()
                    if !markers.isEmpty {
                        HStack(spacing: 3) {
                            WatchIcon(.flag, size: 11)
                            watchText("\(markers.count)", 12)
                        }
                    }
                }
                .frame(height: 16)
                if layout.showsExtraDetail {
                    watchText(markers.last.map { String(localized: "Last marker at \(duration($0))") } ?? String(localized: "No markers"),
                              11, color: WatchPalette.secondary, lineHeight: 14)
                }
            }
            Spacer(minLength: layout.isShort ? 0 : 4)
            WatchPill(String(localized: "Stop"), icon: .stop, height: layout.stopHeight, size: 17,
                      color: WatchPalette.red, radius: 26, action: stop)
            WatchPill(String(localized: "Mark this moment"), icon: .flag,
                      height: layout.isShort ? 34 : 40, size: 13, action: mark)
        }
        .padding(.horizontal, 12)
        .padding(.top, layout.isShort ? 2 : 8)
        .padding(.bottom, layout.isShort ? 4 : 8)
        .overlay(alignment: .top) {
            GeometryReader { bounds in
                if let markerToast = presentation.markerToast {
                    VStack(spacing: 2) {
                        HStack(spacing: 6) {
                            WatchIcon(.flag, size: 14)
                            watchText(String(localized: "Marker added"), 14, weight: .semibold)
                        }
                        watchText(String(localized: "at \(duration(markerToast))"), 13, color: WatchPalette.secondary)
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(WatchPalette.control, in: RoundedRectangle(cornerRadius: 18))
                    .shadow(color: .black.opacity(0.6), radius: 10, y: 6)
                    .padding(.horizontal, 14)
                    .padding(.top, bounds.size.height * 0.34)
                }
            }
            .allowsHitTesting(false)
        }
        .accessibilityAction(named: Text(String(localized: "Pause recording")), pause)
    }

    private func interrupted(_ phase: Recorder.Phase) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                WatchIcon(.pause, size: 14)
                watchText(phase == .paused ? String(localized: "Recording paused") : String(localized: "Recording interrupted"), 14, weight: .semibold)
            }
            watchText(duration(elapsed), 26, weight: .semibold, lineHeight: 32).monospacedDigit()
            watchText(notice ?? String(localized: "Audio saved on the watch."), 12, color: WatchPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            WatchPill(String(localized: "Resume"), icon: .dot, height: 42, size: 15, color: WatchPalette.red, action: resume)
            WatchPill(String(localized: "Finish and upload"), height: 40, action: stop)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var recent: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                backButton { presentation.page = .home }
                watchText(String(localized: "Recent captures"), 13, weight: .semibold)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer(minLength: 2)
                if !demo.isPreview {
                    iconButton(.settings, diameter: 28, label: String(localized: "Settings")) { presentation.page = .settings }
                }
            }
            .padding(.horizontal, 12)
            List {
                if captures.isEmpty {
                    watchText(String(localized: "No recordings yet."), 12, color: WatchPalette.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 16)
                        .listRowBackground(Color.clear)
                }
                ForEach(captures) { capture in
                    recentRow(capture)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !demo.isPreview {
                                Button {
                                    presentation.deleting = capture
                                } label: {
                                    Label("Delete audio", systemImage: "trash")
                                }
                                .tint(.red)
                                .disabled(account.syncingCaptureID == capture.id)
                                if account.canRetry(capture) {
                                    Button {
                                        retrySync(capture)
                                    } label: {
                                        Label("Retry sync", systemImage: "arrow.clockwise")
                                    }
                                    .tint(.blue)
                                }
                            }
                        }
                }
            }
            .listStyle(.plain)
            .scrollIndicators(.hidden)
        }
        .padding(.top, 4)
    }

    private func recentRow(_ capture: Capture) -> some View {
        let status = captureStatus(capture)
        let hasLocation = capture.location != nil || demo.place(for: capture) != nil
        let date = capture.date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        return Button {
            presentation.captureReturnPage = .recent
            presentation.page = capture.result == nil ? .progress(capture.id) : .detail(capture.id)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                if let title = capture.result?.title, !title.isEmpty {
                    watchText(title, 13, weight: .semibold).lineLimit(1)
                }
                HStack(spacing: 4) {
                    watchText(date, 12, weight: .semibold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    watchText(duration(capture.duration), 11, color: WatchPalette.secondary)
                        .monospacedDigit()
                        .fixedSize()
                    Image(systemName: hasLocation ? "location.fill" : "location.slash")
                        .font(.system(size: 10))
                        .foregroundStyle(hasLocation ? WatchPalette.blue : WatchPalette.secondary)
                        .accessibilityLabel(hasLocation ? Text("Location attached") : Text("No location"))
                }
                HStack(spacing: 4) {
                    WatchIcon(status.icon, size: 11)
                    watchText(status.text, 11, color: status.color).lineLimit(2)
                }
                .foregroundStyle(status.color)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(WatchPalette.card, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func retrySync(_ capture: Capture) {
        Task { await account.sync(using: recorder, only: capture.id) }
    }

    private func progress(_ capture: Capture, layout: WatchLayout) -> some View {
        let ready = capture.result?.status == .ready
        let demoStatus = demo.status(for: capture)
        let transcribing = demoStatus == .transcribing || capture.result?.status == .processing
        let sending = demoStatus == .sending || account.syncingCaptureID == capture.id
        let waiting = demoStatus == .offline || (!demo.isPreview && capture.result == nil && !sending)
        let waitingLabel = demo.isPreview ? String(localized: "Waiting for a connection") : captureStatus(capture).text
        let current = ready ? 4 : transcribing ? 2 : sending ? 1 : 0
        let labels = [String(localized: "Saved on the watch"),
                      waiting ? waitingLabel : sending && !demo.isPreview ? uploadStatusText : String(localized: "Uploading"),
                      String(localized: "Transcribing"), String(localized: "Session ready")]

        return VStack(alignment: .leading, spacing: layout.isShort ? 3 : 5) {
            Button { presentation.page = .detail(capture.id) } label: {
                watchText(title(capture), 14, weight: .semibold, lineHeight: 17)
                    .lineLimit(1)
                    .padding(.leading, 4)
            }
            .buttonStyle(.plain)
            .accessibilityHint(String(localized: "Open details and play the recording"))
            watchText(ready ? kind(capture) : duration(capture.duration), 11, color: WatchPalette.secondary, lineHeight: 13)
                .padding(.leading, 4)
                .padding(.top, -3)
            VStack(spacing: 3) {
                ForEach(labels.indices, id: \.self) { index in
                    let done = index == 0 || current > index
                    let active = index > 0 && current == index
                    let queued = index == 1 && waiting
                    HStack(spacing: 8) {
                        progressIcon(done: done, active: active, queued: queued, waitingIcon: captureStatus(capture).icon)
                            .frame(width: 18, height: 18)
                        watchText(labels[index], 13, weight: active || queued ? .semibold : .regular,
                                  color: done || active || queued ? .white : WatchPalette.pending)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .layoutPriority(1)
                        Spacer(minLength: 0)
                    }
                    .frame(height: layout.progressRow)
                }
            }
            .padding(.top, 2)
            Spacer(minLength: 0)
            WatchPill(ready ? String(localized: "View session") : String(localized: "OK"), height: 40, primary: ready) {
                presentation.page = ready ? .detail(capture.id) : presentation.captureReturnPage
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, layout.isShort ? 4 : 10)
    }

    @ViewBuilder private func progressIcon(done: Bool, active: Bool, queued: Bool, waitingIcon: WatchIcon.Kind) -> some View {
        if done {
            WatchIcon(.check, size: 16).foregroundStyle(WatchPalette.green)
        } else if active {
            WatchProgressSpinner()
        } else if queued {
            WatchIcon(waitingIcon, size: 15).foregroundStyle(WatchPalette.orange)
        } else {
            Circle().strokeBorder(WatchPalette.empty, lineWidth: 2).frame(width: 14, height: 14)
        }
    }

    private func detail(_ capture: Capture) -> some View {
        let target = capture.result?.threadName ?? capture.result?.projectName
        let ready = capture.result?.status == .ready
        let status = captureStatus(capture)
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    backButton { presentation.page = presentation.captureReturnPage }
                    WatchIcon(ready && target != nil ? .check : status.icon, size: 13)
                        .foregroundStyle(status.color)
                    watchText(ready ? (target != nil ? String(localized: "Session ready") : String(localized: "Needs filing")) : status.text, 12,
                              weight: .semibold, color: status.color)
                        .lineLimit(1)
                }
                watchText(title(capture), 15, weight: .semibold).fixedSize(horizontal: false, vertical: true)
                watchText(kind(capture), 12, color: WatchPalette.secondary)
                if let target {
                    detailCard(target, icon: .link, tint: WatchPalette.blue)
                } else if ready {
                    detailCard(String(localized: "Inbox"), icon: .inbox, tint: WatchPalette.orange,
                               subtitle: String(localized: "Confirm the destination on iPhone"))
                }
                if !capture.markers.isEmpty {
                    let count = capture.markers.count
                    let times = capture.markers.map { duration($0.offset) }.formatted(.list(type: .and))
                    let markers = count == 1
                        ? String(localized: "1 marker · \(times)")
                        : String(localized: "\(count) markers · \(times)")
                    detailLabel(markers, icon: .flag)
                }
                if let place = demo.place(for: capture) {
                    detailLabel(place, icon: .location, color: WatchPalette.secondary)
                } else if let location = capture.location {
                    let coordinates = String(format: "%.3f, %.3f", location.latitude, location.longitude)
                    detailLabel(coordinates, icon: .location, color: WatchPalette.secondary)
                }
                if demo.isPreview {
                    DemoPhoneButton()
                    if demo.preset == .meetingFlow {
                        WatchPill(String(localized: "Meeting follow-up"), height: 40) { presentation.page = .followUp }
                    }
                } else {
                    if let notice { watchText(notice, 12, color: WatchPalette.secondary) }
                    WatchPill(recorder.playingID == capture.id ? String(localized: "Stop playback") : String(localized: "Play"),
                              icon: recorder.playingID == capture.id ? .stop : .play, height: 40, size: 13) {
                        recorder.togglePlayback(of: capture)
                    }
                }
                WatchPill(String(localized: "Done"), height: 40, primary: true) {
                    presentation.page = presentation.captureReturnPage
                }
                if !demo.isPreview && account.canRetry(capture) {
                    WatchPill(String(localized: "Retry sync"), height: 40) { retrySync(capture) }
                }
                if !demo.isPreview && account.syncingCaptureID != capture.id {
                    WatchPill(String(localized: "Delete audio"), height: 40) { presentation.deleting = capture }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
        .scrollIndicators(.hidden)
        .onDisappear(perform: recorder.stopPlayback)
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    backButton { presentation.page = .recent }
                    watchText(String(localized: "Settings"), 14, weight: .semibold)
                }
                if account.credentials == nil {
                    WatchPill(String(localized: "Pair My Watch"), height: 44) { presentation.page = .pairing }
                } else {
                    detailLabel(String(localized: "Watch paired"), icon: .check, color: WatchPalette.green)
                    WatchPill(String(localized: "Unpair"), height: 44) { Task { await account.disconnect() } }
                        .disabled(account.isSyncing || account.isDisconnecting)
                }
                Toggle(isOn: $includeLocation) {
                    watchText(String(localized: "Add location"), 12)
                }
                Toggle(isOn: $backgroundReminders) {
                    watchText(String(localized: "Background reminders"), 12)
                }
                .onChange(of: backgroundReminders) { _, enabled in
                    guard enabled else { return }
                    Task {
                        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
                        guard backgroundReminders else { return }
                        backgroundReminders = granted
                        presentation.reminderPermissionUnavailable = !granted
                    }
                }
                if presentation.reminderPermissionUnavailable {
                    watchText(String(localized: "Allow Eigen Watch notifications in Settings."), 11, color: WatchPalette.orange)
                }
                if let used = recorder.storageUsed {
                    let megabytes = (Double(used) / 1_000_000).formatted(.number.precision(.fractionLength(1)))
                    watchText(String(localized: "\(megabytes) / 128 MB"),
                              11, color: WatchPalette.secondary)
                }
                if let openGallery {
                    WatchPill(String(localized: "Design gallery"), icon: .grid, height: 44, size: 13, action: openGallery)
                }
                if account.credentials != nil && account.hasSyncConnectionError {
                    detailLabel(String(localized: "Network unavailable"), icon: .offline, color: WatchPalette.orange)
                }
                if let notice = account.pairingNotice {
                    watchText(notice, 11, color: WatchPalette.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
        .scrollIndicators(.hidden)
    }

    private func detailCard(_ value: String, icon: WatchIcon.Kind, tint: Color, subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            detailLabel(value, icon: icon, iconColor: tint)
            if let subtitle { watchText(subtitle, 12, color: WatchPalette.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(WatchPalette.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func detailLabel(_ value: String, icon: WatchIcon.Kind, color: Color = .white,
                             iconColor: Color? = nil) -> some View {
        HStack(spacing: 6) {
            WatchIcon(icon, size: 13).foregroundStyle(iconColor ?? color)
            watchText(value, 12, color: color)
        }
    }

    private func startRecording() {
        if demo.isPreview {
            presentation.page = demo.begin()
        } else {
            Task { await recorder.start(accountID: account.credentials?.accountID, includeLocation: includeLocation) }
        }
    }

    private func finishLocationChoice(allow: Bool) {
        presentation.page = demo.finishLocationChoice(allow: allow)
    }

    private func pause() {
        if demo.isPreview { demo.phase = .paused } else { recorder.pause() }
    }

    private func resume() {
        if demo.isPreview { demo.phase = .recording } else { recorder.resume() }
    }

    private func stop() {
        if demo.isPreview {
            presentation.toastTask?.cancel()
            presentation.markerToast = nil
            presentation.captureReturnPage = .home
            presentation.page = demo.finish()
            return
        }
        let id = recorder.active?.id
        recorder.stop()
        guard let id, capture(id) != nil else { return }
        presentation.toastTask?.cancel()
        presentation.markerToast = nil
        presentation.captureReturnPage = .home
        presentation.page = .progress(id)
    }

    private func mark() {
        let offset: TimeInterval
        if demo.isPreview {
            offset = elapsed
            demo.markerOffsets.append(offset)
        } else {
            let previous = recorder.active?.markers.last?.id
            recorder.mark()
            guard let marker = recorder.active?.markers.last, marker.id != previous else { return }
            offset = marker.offset
        }
        presentation.toastTask?.cancel()
        presentation.markerToast = offset
        presentation.toastTask = Task {
            do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
            presentation.markerToast = nil
        }
    }

    private func capture(_ id: UUID) -> Capture? {
        captures.first { $0.id == id }
    }

    private func title(_ capture: Capture) -> String {
        capture.result?.title ?? String(localized: "Recording · \(capture.date.formatted(.dateTime.hour().minute()))")
    }

    private func kind(_ capture: Capture) -> String {
        "\(capture.duration >= 300 ? String(localized: "Meeting") : String(localized: "Note")) · \(duration(capture.duration))"
    }

    private var uploadStatusText: String {
        switch account.uploadStage {
        case .preparing: String(localized: "Preparing upload")
        case .segments(let sent, let total): String(localized: "Segments sent: \(sent)/\(total)")
        case .finalizing: String(localized: "Finalizing upload")
        case nil: String(localized: "Uploading")
        }
    }

    private func captureStatus(_ capture: Capture) -> (text: String, icon: WatchIcon.Kind, color: Color) {
        if let owner = capture.accountID, let accountID = account.credentials?.accountID, owner != accountID {
            return (String(localized: "Another Eigen account"), .watch, WatchPalette.secondary)
        }
        switch demo.status(for: capture) {
        case .sending: return (String(localized: "Uploading"), .upload, WatchPalette.blue)
        case .transcribing: return (String(localized: "Transcribing"), .lines, WatchPalette.blue)
        case .offline: return (String(localized: "Waiting to upload"), .offline, WatchPalette.orange)
        default: break
        }
        if capture.result == nil || capture.result?.status == .processing {
            if account.credentials == nil {
                return (String(localized: "Watch not paired"), .watch, WatchPalette.orange)
            }
            if !account.isUploadConfigured {
                return (String(localized: "Sync unavailable in this version"), .watch, WatchPalette.orange)
            }
            if capture.result == nil, account.syncingCaptureID == capture.id {
                return (uploadStatusText, .upload, WatchPalette.blue)
            }
            if let issue = account.syncIssues[capture.id] {
                return (issue.message, issue == .network ? .offline : .clock, WatchPalette.orange)
            }
        }
        switch capture.result?.status {
        case .ready:
            if let destination = capture.result?.threadName ?? capture.result?.projectName {
                return (String(localized: "Ready · \(destination)"), .check, WatchPalette.green)
            }
            return (String(localized: "Inbox"), .inbox, WatchPalette.orange)
        case .processing: return (String(localized: "Transcribing"), .lines, WatchPalette.blue)
        case .failed: return (String(localized: "Failed · audio saved"), .watch, WatchPalette.orange)
        case nil: return (String(localized: "Waiting to upload"), .clock, WatchPalette.secondary)
        }
    }
}
