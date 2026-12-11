import SwiftUI

struct PairingScreen: View {
    enum Phase { case code, fallback, waiting, paired, expired }

    private static let pairingAddress = "studio.eigenvertex.com/pair"

    let layout: WatchLayout
    let back: () -> Void
    let continuePairing: () -> Void
    let sampleCode: Bool
    @ObservedObject var account: WatchAccount

    private final class Demo: ObservableObject {
        @Published var code: String
        @Published var expiresAt: Date
        @Published var phase: Phase

        init(phase: Phase, sampleCode: Bool) {
            self.phase = phase
            code = "K7P4QX"
            expiresAt = .now.addingTimeInterval(sampleCode && phase == .fallback ? 272 : 300)
        }
    }

    @StateObject private var demo: Demo

    init(layout: WatchLayout, account: WatchAccount, initialPhase: Phase = .code, sampleCode: Bool = false,
         back: @escaping () -> Void, continuePairing: @escaping () -> Void) {
        self.layout = layout
        self.account = account
        self.sampleCode = sampleCode
        self.back = back
        self.continuePairing = continuePairing
        _demo = StateObject(wrappedValue: Demo(phase: initialPhase, sampleCode: sampleCode))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            WatchFittingContent {
                Group {
                    if !sampleCode {
                        livePairing(at: timeline.date)
                    } else if demo.phase == .paired {
                        paired
                    } else if demo.phase == .expired || timeline.date >= demo.expiresAt {
                        expired
                    } else {
                        switch demo.phase {
                        case .fallback:
                            fallback(code: demo.code, address: Self.pairingAddress,
                                     remaining: demo.expiresAt.timeIntervalSince(timeline.date))
                        case .waiting: waiting
                        default: qr(code: demo.code, url: "https://\(Self.pairingAddress)?code=\(demo.code)")
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 6)
                .multilineTextAlignment(.center)
            }
        }
        .onAppear { if !sampleCode { account.pair() } }
        .onDisappear { if !sampleCode { account.cancelPairing() } }
    }

    @ViewBuilder
    private func livePairing(at date: Date) -> some View {
        if account.credentials != nil {
            paired
        } else if account.pairingExpired || account.pending.map({ $0.expiresAt <= date }) == true {
            expired
        } else if let pending = account.pending {
            VStack(spacing: 4) {
                if demo.phase == .fallback {
                    fallback(code: pending.challenge.userCode, address: Self.pairingAddress,
                             remaining: pending.expiresAt.timeIntervalSince(date))
                } else {
                    qr(code: pending.challenge.userCode, url: pending.challenge.verificationURIComplete.absoluteString)
                }
                if let notice = account.pairingNotice {
                    watchText(notice, 11, color: WatchPalette.secondary)
                }
            }
        } else {
            VStack(spacing: 8) {
                HStack {
                    backButton(action: back)
                    watchText(String(localized: "Pair My Watch"), 14, weight: .semibold)
                    Spacer(minLength: 0)
                }
                if account.isPairing { ProgressView() }
                watchText(account.pairingNotice ?? String(localized: "Waiting…"), 12,
                          color: WatchPalette.secondary)
                if !account.isPairing {
                    WatchPill(String(localized: "New code"), height: 36, action: newCode)
                }
            }
        }
    }

    private func formatted(_ code: String) -> String { "\(code.prefix(3)) \(code.suffix(3))" }

    private func qr(code: String, url: String) -> some View {
        VStack(spacing: 3) {
            let headerHeight: CGFloat = 26
            let codeHeight: CGFloat = 24
            let buttonHeight: CGFloat = layout.isShort ? 30 : 36
            // Reserve room for the corners, title, code and manual entry on small displays.
            let qrHeight = max(74, min(144, layout.availableHeight - 15 - headerHeight - codeHeight - buttonHeight - 9))
            HStack(spacing: 6) {
                iconButton(.back, diameter: 26, label: String(localized: "Back"), action: back)
                Text("Pair My Watch")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.78)
                    .multilineTextAlignment(.leading)
                    .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 4)
            .frame(height: headerHeight)
            if let qr = PairingQR(url) {
                let image = QRCanvas(qr: qr)
                    .frame(width: qrHeight, height: qrHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                if sampleCode {
                    Button { demo.phase = .waiting } label: { image }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Simulate scanning the QR code"))
                } else {
                    image.accessibilityLabel(String(localized: "Scan with iPhone"))
                }
            }
            HStack(spacing: 6) {
                watchText(formatted(code), layout.inlineCodeSize, weight: .bold)
                    .tracking(1.2)
                if sampleCode {
                    watchText(String(localized: "Demo"), 10, color: WatchPalette.secondary)
                }
            }
            .frame(height: codeHeight)
            WatchPill(String(localized: "Backup code"), height: buttonHeight, size: 13) {
                demo.phase = .fallback
            }
        }
    }

    private func fallback(code: String, address: String, remaining: TimeInterval) -> some View {
        VStack(spacing: layout.isShort ? 4 : 6) {
            HStack(spacing: 6) {
                backButton { demo.phase = .code }
                watchText(String(localized: "Backup code"), 14, weight: .semibold)
                Spacer(minLength: 0)
            }
            watchText(formatted(code), layout.backupCodeSize, weight: .bold)
                .monospacedDigit()
                .tracking(1.6)
                .padding(.vertical, layout.isShort ? 0 : 4)
            VStack(spacing: 3) {
                watchText(String(localized: "Enter this code on another device at"), 11,
                          color: WatchPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                watchText(address, 12, weight: .semibold)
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
            if sampleCode {
                watchText(String(localized: "Camille Martin · Atelier Nord"), 12, color: WatchPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            WatchPill(String(localized: "Continue"), height: 44, primary: true, action: continuePairing).padding(.top, 4)
        }
        .frame(maxHeight: .infinity)
    }

    private var expired: some View {
        VStack(spacing: 6) {
            HStack {
                backButton(action: back)
                Spacer(minLength: 0)
            }
            WatchIcon(.clock, size: 40).foregroundStyle(WatchPalette.orange)
            watchText(String(localized: "Code expired"), 16, weight: .semibold)
            watchText(String(localized: "Codes are valid for 5 minutes."), 12, color: WatchPalette.secondary)
            WatchPill(String(localized: "New code"), height: 44, primary: true, action: newCode).padding(.top, 4)
        }
        .frame(maxHeight: .infinity)
    }

    private func newCode() {
        demo.phase = .code
        if sampleCode {
            demo.code = Self.demoCode()
            demo.expiresAt = Date.now.addingTimeInterval(300)
        } else {
            account.pair(newCode: true)
        }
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
            let count = CGFloat(qr.modules.count + 8)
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
