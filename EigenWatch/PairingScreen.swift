import SwiftUI

struct PairingScreen: View {
    enum Phase { case code, fallback, waiting, paired, expired }

    private static let pairingAddress = "studio.eigenvertex.com/pair"

    let layout: WatchLayout
    let back: () -> Void
    let continuePairing: () -> Void
    let sampleCode: Bool

    private final class Demo: ObservableObject {
        @Published var code: String
        @Published var expiresAt: Date
        @Published var phase: Phase

        init(phase: Phase, sampleCode: Bool) {
            self.phase = phase
            code = sampleCode ? "K7P4QX" : PairingScreen.demoCode()
            expiresAt = .now.addingTimeInterval(sampleCode && phase == .fallback ? 272 : 300)
        }
    }

    @StateObject private var demo: Demo

    init(layout: WatchLayout, initialPhase: Phase = .code, sampleCode: Bool = false,
         back: @escaping () -> Void, continuePairing: @escaping () -> Void) {
        self.layout = layout
        self.sampleCode = sampleCode
        self.back = back
        self.continuePairing = continuePairing
        _demo = StateObject(wrappedValue: Demo(phase: initialPhase, sampleCode: sampleCode))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            WatchFittingContent {
                Group {
                    if demo.phase == .paired {
                        paired
                    } else if demo.phase == .expired || timeline.date >= demo.expiresAt {
                        expired
                    } else {
                        switch demo.phase {
                        case .fallback: fallback(remaining: demo.expiresAt.timeIntervalSince(timeline.date))
                        case .waiting: waiting
                        default: qr
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 3)
                .padding(.bottom, 6)
                .multilineTextAlignment(.center)
            }
        }
    }

    private var formatted: String { "\(demo.code.prefix(3)) \(demo.code.suffix(3))" }

    private var qr: some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                backButton(action: back)
                watchText(String(localized: "Pair My Watch"), 14, weight: .semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .frame(height: 28)
            if let qr = PairingQR("https://\(Self.pairingAddress)?code=\(demo.code)") {
                Button { demo.phase = .waiting } label: {
                    QRCanvas(qr: qr)
                        .frame(width: layout.qrSize, height: layout.qrSize)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel(String(localized: "Simulate scanning the QR code"))
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 6) {
                watchText(formatted, layout.inlineCodeSize, weight: .bold, lineHeight: layout.inlineCodeHeight)
                    .tracking(1.2)
                    .accessibilityLabel(String(localized: "Demo code \(formatted)"))
                watchText(String(localized: "Demo"), 10, color: WatchPalette.secondary)
                    .accessibilityHidden(true)
            }
            WatchPill(String(localized: "Backup code"), height: layout.inlineButtonHeight, size: 13) {
                demo.phase = .fallback
            }
        }
    }

    private func fallback(remaining: TimeInterval) -> some View {
        VStack(spacing: layout.isShort ? 4 : 6) {
            HStack(spacing: 6) {
                backButton { demo.phase = .code }
                watchText(String(localized: "Backup code"), 14, weight: .semibold)
                Spacer(minLength: 0)
            }
            watchText(formatted, layout.backupCodeSize, weight: .bold)
                .monospacedDigit()
                .tracking(1.6)
                .padding(.vertical, layout.isShort ? 0 : 4)
            VStack(spacing: 3) {
                watchText(String(localized: "Enter this code on another device at"), 11,
                          color: WatchPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                watchText(Self.pairingAddress, 12, weight: .semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                WatchIcon(.clock, size: 13)
                watchText(String(localized: "Expires in \(duration(ceil(remaining)))"), 12).monospacedDigit()
            }
            WatchPill(String(localized: "New code"), height: 32, size: 13, action: newCode)
        }
    }

    private var waiting: some View {
        VStack(spacing: 6) {
            WatchIcon(.phone, size: 36)
            watchText(String(localized: "Waiting…"), 15, weight: .semibold)
            watchText(String(localized: "Confirm on iPhone in your Eigen account."), 12, color: WatchPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            WatchPill(String(localized: "Simulate approval"), height: 40) { demo.phase = .paired }
            WatchPill(String(localized: "Cancel"), height: 40, size: 13) { demo.phase = .code }
        }
        .frame(maxHeight: .infinity)
    }

    private var paired: some View {
        VStack(spacing: 6) {
            Circle().fill(WatchPalette.green).frame(width: 52, height: 52)
                .overlay { WatchIcon(.check, size: 28).foregroundStyle(.black) }
            watchText(String(localized: "Watch paired"), 16, weight: .semibold)
            watchText(sampleCode ? String(localized: "Camille Martin · Atelier Nord") :
                        String(localized: "Demo · simulated pairing"), 12, color: WatchPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            WatchPill(String(localized: "Continue"), height: 44, primary: true, action: continuePairing).padding(.top, 4)
        }
        .frame(maxHeight: .infinity)
    }

    private var expired: some View {
        VStack(spacing: 6) {
            WatchIcon(.clock, size: 40).foregroundStyle(WatchPalette.orange)
            watchText(String(localized: "Code expired"), 16, weight: .semibold)
            watchText(String(localized: "Codes are valid for 5 minutes."), 12, color: WatchPalette.secondary)
            WatchPill(String(localized: "New code"), height: 44, primary: true, action: newCode).padding(.top, 4)
        }
        .frame(maxHeight: .infinity)
    }

    private func newCode() {
        demo.code = Self.demoCode()
        demo.expiresAt = Date.now.addingTimeInterval(300)
        demo.phase = .code
    }

    private static func demoCode() -> String {
        let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        return String((0..<6).compactMap { _ in alphabet.randomElement() })
    }
}

private struct QRCanvas: View {
    let qr: PairingQR
    @Environment(\.displayScale) private var scale

    var body: some View {
        Canvas { context, size in
            let count = CGFloat(PairingQR.size + 8)
            let module = floor(min(size.width, size.height) * scale / count) / scale
            let origin = floor((size.width - count * module) * scale / 2) / scale
            var path = Path()
            for (row, cells) in qr.modules.enumerated() {
                for (column, dark) in cells.enumerated() where dark {
                    path.addRect(CGRect(x: origin + CGFloat(column + 4) * module,
                                        y: origin + CGFloat(row + 4) * module,
                                        width: module, height: module))
                }
            }
            context.fill(path, with: .color(.black))
        }
        .background(.white)
    }
}
