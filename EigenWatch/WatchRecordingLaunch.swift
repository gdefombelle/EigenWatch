import AppIntents
import SwiftUI

@MainActor
final class WatchRecordingLaunch: ObservableObject {
    static let shared = WatchRecordingLaunch()

    @Published private(set) var skipSplash = false
    @Published private(set) var isPending = false

    private init() {}

    // A complication can use this URL as its WidgetKit destination.
    func open(_ url: URL) {
        guard url.scheme == "eigenwatch", url.host() == "record", url.path().isEmpty else { return }
        request()
    }

    func request() {
        skipSplash = true
        isPending = true
    }

    func resetSplashBypass() {
        skipSplash = isPending
    }

    func consume() -> Bool {
        guard isPending else { return false }
        isPending = false
        return true
    }
}

struct StartEigenRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Start recording"

    @available(watchOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @available(*, deprecated, message: "Use supportedModes on watchOS 26 and later.")
    static var openAppWhenRun: Bool { true }

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchRecordingLaunch.shared.request()
        return .result()
    }
}

struct EigenWatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartEigenRecordingIntent(),
            phrases: ["Start recording with \(.applicationName)"],
            shortTitle: "Record",
            systemImageName: "mic.fill"
        )
    }
}
