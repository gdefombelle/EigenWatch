// Eigen Watch launch screen. Pure SwiftUI, no image asset needed.
// watchOS has no launch storyboard: show this as the app's first view, briefly.
import SwiftUI

/// EigenVertex mark, traced from static/brand/logo-square.png (788 px grid,
/// mark box x 0…784, y 146…640). Draw it with `.frame(width:)` and
/// `.aspectRatio(EigenMark.aspect, contentMode: .fit)`.
struct EigenMark: View {
    static let aspect: CGFloat = 790.0 / 500.0
    var primary = Color(red: 0.973, green: 0.965, blue: 0.945)   // #F8F6F1
    var secondary = Color(red: 0.784, green: 0.776, blue: 0.761) // #C8C6C2

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width / 790, size.height / 500)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (y - 143) * s) }
            func quad(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Path {
                Path { $0.addLines([a, b, c, d]); $0.closeSubpath() }
            }
            ctx.fill(quad(p(246, 146), p(493, 146), p(247, 640), p(0, 640)), with: .color(primary))
            ctx.fill(quad(p(371, 393), p(617, 393), p(740, 640), p(493, 640)), with: .color(secondary))
            ctx.fill(Path(ellipseIn: CGRect(x: 764 * s, y: (399 - 143) * s, width: 24 * s, height: 24 * s)), with: .color(primary))
            var stem = Path(); stem.move(to: p(776, 445)); stem.addLine(to: p(776, 632))
            ctx.stroke(stem, with: .color(primary), style: StrokeStyle(lineWidth: 14 * s, lineCap: .round))
        }
        .aspectRatio(Self.aspect, contentMode: .fit)
        .accessibilityLabel("EigenVertex")
    }
}

struct EigenWatchSplash: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                RadialGradient(colors: [Color(red: 0.055, green: 0.369, blue: 0.353).opacity(0.55), .clear],
                               center: UnitPoint(x: 0.5, y: 0.43), startRadius: 0, endRadius: 120)
                VStack(spacing: 6) {
                    EigenMark().frame(width: proxy.size.width * 0.44)
                        .padding(.bottom, 8)
                    Text("Eigen Watch")
                        .font(.system(.headline, design: .default).weight(.semibold))
                        .foregroundStyle(Color(red: 0.973, green: 0.965, blue: 0.945))
                    Text("EIGENVERTEX")
                        .font(.system(size: 10, weight: .medium)).tracking(1.3)
                        .foregroundStyle(Color(red: 0.557, green: 0.549, blue: 0.533))
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .combine)
    }
}

struct WatchSplashSuppression: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

enum WatchSplashPresentation: Equatable {
    case awaitingOpen, showing, hidden

    mutating func update(for phase: ScenePhase, suppress: Bool) {
        switch phase {
        case .background: self = .awaitingOpen
        case .active where self == .awaitingOpen: self = suppress ? .hidden : .showing
        default: break
        }
    }
}

struct SplashGate<Content: View>: View {
    @ViewBuilder var content: () -> Content

    private final class Presentation: ObservableObject {
        @Published var splash = WatchSplashPresentation.awaitingOpen
        @Published var captureInUse = false
    }

    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var recordingLaunch = WatchRecordingLaunch.shared
    @StateObject private var presentation = Presentation()
    private var suppressSplash: Bool { recordingLaunch.skipSplash || presentation.captureInUse }

    var body: some View {
        let showsSplash = !suppressSplash && (presentation.splash == .showing
            || (presentation.splash == .awaitingOpen && scenePhase == .active))
        content()
            .accessibilityHidden(showsSplash)
            .overlay {
                ZStack {
                    if showsSplash {
                        EigenWatchSplash()
                            .transition(.opacity)
                    }
                }
                .allowsHitTesting(showsSplash)
                .transaction { if suppressSplash { $0.disablesAnimations = true } }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                presentation.splash.update(for: phase, suppress: suppressSplash)
                if phase == .background { recordingLaunch.resetSplashBypass() }
            }
            .onPreferenceChange(WatchSplashSuppression.self) { inUse in
                presentation.captureInUse = inUse
                if inUse && presentation.splash == .showing { presentation.splash = .hidden }
            }
            .onChange(of: recordingLaunch.skipSplash) { _, skip in
                if skip && presentation.splash == .showing { presentation.splash = .hidden }
            }
            .task(id: showsSplash) {
                guard showsSplash else { return }
                do { try await Task.sleep(for: .milliseconds(3500)) } catch { return }
                withAnimation(.easeOut(duration: 0.25)) { presentation.splash = .hidden }
            }
    }
}
