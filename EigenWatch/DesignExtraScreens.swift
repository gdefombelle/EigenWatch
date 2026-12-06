import SwiftUI

struct DemoPermissionScreen: View {
    enum Permission { case microphone, location }

    let permission: Permission
    let allow: () -> Void
    let allowOnce: (() -> Void)?
    let deny: () -> Void

    init(_ permission: Permission, allow: @escaping () -> Void,
         allowOnce: (() -> Void)? = nil, deny: @escaping () -> Void) {
        self.permission = permission
        self.allow = allow
        self.allowOnce = allowOnce
        self.deny = deny
    }

    var body: some View {
        let isLocation = permission == .location
        ScrollView {
            VStack(spacing: 6) {
                if isLocation {
                    HStack(spacing: 5) {
                        WatchIcon(.check, size: 12)
                        watchText(String(localized: "Saved on the watch"), 11, color: WatchPalette.secondary)
                    }
                    .foregroundStyle(WatchPalette.secondary)
                }
                WatchIcon(isLocation ? .location : .mic, size: isLocation ? 24 : 26)
                watchText(isLocation ? String(localized: "Add location to your recordings?") :
                            String(localized: "“Eigen” would like to access the microphone"), 14, weight: .semibold)
                watchText(isLocation ? String(localized: "Recording never waits for a location.") :
                            String(localized: "To record your ideas and meetings."), isLocation ? 11 : 12,
                          color: WatchPalette.secondary)
                WatchPill(isLocation ? String(localized: "While using the app") : String(localized: "Allow"),
                          height: 40, primary: true, action: allow)
                if let allowOnce {
                    WatchPill(String(localized: "Allow once"), height: 40, action: allowOnce)
                }
                WatchPill(isLocation ? String(localized: "Don’t allow") : String(localized: "Decline"),
                          height: 40, action: deny)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.top, isLocation ? 14 : 16)
            .padding(.bottom, 10)
        }
        .scrollIndicators(.hidden)
    }
}

struct EigenQuestionScreen: View {
    private final class Presentation: ObservableObject {
        @Published var listening: Bool
        @Published var playing = false

        init(listening: Bool) { self.listening = listening }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var presentation: Presentation

    init(listening: Bool) {
        _presentation = StateObject(wrappedValue: Presentation(listening: listening))
    }

    var body: some View {
        GeometryReader { proxy in
            if presentation.listening {
                WatchFittingContent {
                    VStack(spacing: 6) {
                        title
                        Spacer(minLength: 0)
                        VStack(spacing: 8) {
                            microphone
                            watchText(String(localized: "I’m listening…"), 12, color: WatchPalette.secondary)
                            watchText(String(localized: "“What did we decide about the Pro pack price?”"), 13)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        WatchPill(String(localized: "Send"), height: 40) { presentation.listening = false }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        title
                        watchText(String(localized: "Pro pack price?"), 11, color: WatchPalette.secondary)
                        watchText(String(localized: "The committee settled on €49 a month, with no annual discount. The education offer is still open."),
                                  14)
                        watchText(String(localized: "Source: Product committee, Nov 28"), 11, color: WatchPalette.secondary)
                        WatchPill(presentation.playing ? String(localized: "Playing in AirPods…") : String(localized: "Listen"),
                                  icon: .headphones, height: 40, size: 13, primary: true) {
                            presentation.playing.toggle()
                        }
                        WatchPill(String(localized: "New question"), height: 40, size: 13) {
                            presentation.playing = false
                            presentation.listening = true
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minHeight: proxy.size.height, alignment: .top)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var microphone: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { timeline in
            let wave = CGFloat((1 - cos(timeline.date.timeIntervalSinceReferenceDate * 2 * .pi / 1.4)) / 2)
            Circle().fill(.white).frame(width: 56, height: 56)
                .overlay { WatchIcon(.mic, size: 26).foregroundStyle(.black) }
                .scaleEffect(reduceMotion ? 1 : 0.94 + wave * 0.06)
        }
        .frame(width: 56, height: 56)
    }

    private var title: some View {
        watchText(String(localized: "Ask Eigen"), 14, weight: .semibold)
            .padding(.leading, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MeetingBriefScreen: View {
    let startRecording: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    WatchIcon(.calendar, size: 12)
                    watchText(String(localized: "In 15 min · 14:30"), 11, weight: .semibold, color: WatchPalette.blue)
                }
                .foregroundStyle(WatchPalette.blue)
                .padding(.leading, 4)
                watchText(String(localized: "Sensor supplier review"), 14, weight: .semibold)
                    .padding(.leading, 4)
                card(String(localized: "Last decision"), String(localized: "Lead time extended to 6 weeks (Nov 12)"))
                card(String(localized: "Open item"), String(localized: "Late penalties have yet to be quantified"))
                card(String(localized: "Question to ask"), String(localized: "Is the January batch confirmed?"))
                WatchPill(String(localized: "Record"), icon: .dot, height: 42, action: startRecording)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .scrollIndicators(.hidden)
    }

    private func card(_ label: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            watchText(label, 11, color: WatchPalette.secondary)
            watchText(detail, 12)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WatchPalette.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct MeetingFollowUpScreen: View {
    private final class Presentation: ObservableObject {
        @Published var accepted: Set<Int> = [0]
        @Published var reminder = false
    }

    @StateObject private var presentation = Presentation()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                watchText(String(localized: "Product committee · 3 actions"), 11, color: WatchPalette.secondary)
                    .padding(.leading, 4)
                action(0, String(localized: "Send the price list"), String(localized: "Léa · Friday"))
                action(1, String(localized: "Cost the education offer"), String(localized: "You · Dec 15"))
                action(2, String(localized: "Schedule the Q1 review"), String(localized: "Marc · week 51"))
                WatchPill(presentation.reminder ? String(localized: "Reminder: tomorrow 9:00") :
                            String(localized: "Remind me tomorrow"), icon: .bell, height: 42, size: 13,
                          primary: true, color: presentation.reminder ? WatchPalette.green : .white) {
                    presentation.reminder.toggle()
                }
                DemoPhoneButton()
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .scrollIndicators(.hidden)
    }

    private func action(_ id: Int, _ title: String, _ owner: String) -> some View {
        let accepted = presentation.accepted.contains(id)
        return Button {
            if accepted { presentation.accepted.remove(id) } else { presentation.accepted.insert(id) }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .strokeBorder(accepted ? WatchPalette.green : WatchPalette.pending, lineWidth: 2)
                    .background(accepted ? WatchPalette.green : .clear, in: Circle())
                    .frame(width: 18, height: 18)
                    .overlay { if accepted { WatchIcon(.check, size: 11).foregroundStyle(.black) } }
                VStack(alignment: .leading, spacing: 1) {
                    watchText(title, 12, weight: .semibold)
                    watchText(owner, 11, color: WatchPalette.secondary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
            .background(WatchPalette.card, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(accepted ? .isSelected : [])
    }
}

struct DemoPhoneButton: View {
    private final class Presentation: ObservableObject {
        @Published var showing = false
    }

    @StateObject private var presentation = Presentation()

    var body: some View {
        WatchPill(String(localized: "Open on iPhone"), icon: .phone, height: 40, size: 13) {
            presentation.showing = true
        }
        .alert(String(localized: "Demo · simulated handoff"), isPresented: $presentation.showing) {
            Button(String(localized: "OK"), role: .cancel) {}
        }
    }
}
