import CoreText
import SwiftUI

enum WatchPalette {
    static let red = Color(red: 1, green: 59.0 / 255, blue: 48.0 / 255)
    static let recording = Color(red: 1, green: 105.0 / 255, blue: 97.0 / 255)
    static let green = Color(red: 48.0 / 255, green: 209.0 / 255, blue: 88.0 / 255)
    static let orange = Color(red: 1, green: 159.0 / 255, blue: 10.0 / 255)
    static let blue = Color(red: 100.0 / 255, green: 210.0 / 255, blue: 1)
    static let card = Color(red: 28.0 / 255, green: 28.0 / 255, blue: 30.0 / 255)
    static let control = Color(red: 44.0 / 255, green: 44.0 / 255, blue: 46.0 / 255)
    static let secondary = Color(red: 174.0 / 255, green: 174.0 / 255, blue: 178.0 / 255)
    static let pending = Color(red: 142.0 / 255, green: 142.0 / 255, blue: 147.0 / 255)
    static let empty = Color(red: 99.0 / 255, green: 99.0 / 255, blue: 102.0 / 255)
}

struct WatchLayout {
    private let fraction: CGFloat
    let showsExtraDetail: Bool

    init(screenWidth: CGFloat) {
        fraction = min(1, max(0, (screenWidth - 176) / (208 - 176)))
        showsExtraDetail = screenWidth >= 198
    }

    var width: CGFloat { interpolate(176, 208) }
    var height: CGFloat { interpolate(215, 248) }
    var cornerRadius: CGFloat { interpolate(40, 46) }
    var recordRing: CGFloat { interpolate(96, 112) }
    var recordDisc: CGFloat { interpolate(66, 78) }
    var stopHeight: CGFloat { interpolate(48, 52) }
    var progressRow: CGFloat { interpolate(22, 26) }
    var qrSize: CGFloat { interpolate(96, 118) }
    var backupCodeSize: CGFloat { interpolate(26, 30) }
    var inlineCodeSize: CGFloat { interpolate(19, 22) }
    var inlineCodeHeight: CGFloat { interpolate(22, 25) }
    var inlineButtonHeight: CGFloat { interpolate(32, 40) }

    func timerSize(elapsed: TimeInterval) -> CGFloat {
        elapsed >= 3600 ? interpolate(34, 40) : interpolate(44, 52)
    }

    private func interpolate(_ compact: CGFloat, _ large: CGFloat) -> CGFloat {
        compact + (large - compact) * fraction
    }
}

struct WatchCanvas<Content: View>: View {
    var fillsAvailableSpace = false
    @ViewBuilder let content: (WatchLayout) -> Content

    var body: some View {
        GeometryReader { proxy in
            let screenWidth = proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing
            let layout = WatchLayout(screenWidth: screenWidth)
            // Some watchOS configurations draw the clock without a matching top inset.
            let topClearance = max(0, 40 - proxy.safeAreaInsets.top)
            let availableHeight = max(0, proxy.size.height - topClearance)
            Group {
                if fillsAvailableSpace {
                    content(layout)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    let scale = min(proxy.size.width / layout.width, availableHeight / layout.height)
                    content(layout)
                        .frame(width: layout.width, height: layout.height)
                        .background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: layout.cornerRadius))
                        .scaleEffect(scale)
                }
            }
            .foregroundStyle(.white)
            .frame(width: proxy.size.width, height: availableHeight)
            .padding(.top, topClearance)
        }
        .background { Color.black.ignoresSafeArea() }
        .preferredColorScheme(.dark)
    }
}

func watchText(_ value: String, _ size: CGFloat, weight: Font.Weight = .regular,
               color: Color = .white, lineHeight: CGFloat? = nil) -> some View {
    Text(value)
        .font(WatchTypography.font(size: size, weight: weight))
        .foregroundStyle(color)
        .frame(minHeight: lineHeight)
}

func duration(_ interval: TimeInterval) -> String {
    let seconds = Int(max(0, interval))
    let hours = seconds / 3600
    let minutes = seconds / 60 % 60
    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
        : String(format: "%d:%02d", minutes, seconds % 60)
}

struct WatchPill: View {
    let title: String
    let icon: WatchIcon.Kind?
    let height: CGFloat
    let size: CGFloat
    let color: Color
    let foreground: Color
    let radius: CGFloat
    let action: () -> Void

    init(_ title: String, icon: WatchIcon.Kind? = nil, height: CGFloat,
         size: CGFloat = 14, primary: Bool = false, color: Color? = nil,
         radius: CGFloat? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.height = height
        self.size = size
        self.color = color ?? (primary ? .white : WatchPalette.control)
        self.foreground = primary ? .black : .white
        self.radius = radius ?? height / 2
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: icon == .stop ? 8 : 6) {
                if let icon {
                    WatchIcon(icon, size: icon == .dot ? 10 : 13)
                        .foregroundStyle(foreground)
                }
                watchText(title, size, weight: .semibold, color: foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .background(color, in: RoundedRectangle(cornerRadius: radius))
            .contentShape(RoundedRectangle(cornerRadius: radius))
        }
        .buttonStyle(.plain)
    }
}

func iconButton(_ icon: WatchIcon.Kind, diameter: CGFloat, label: String,
                action: @escaping () -> Void) -> some View {
    Button(action: action) {
        WatchIcon(icon, size: diameter == 32 ? 15 : 14)
            .frame(width: diameter, height: diameter)
            .background(WatchPalette.control, in: Circle())
            .frame(minWidth: 40, minHeight: diameter)
            .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .frame(width: diameter, height: diameter)
    .accessibilityLabel(label)
}

func backButton(action: @escaping () -> Void) -> some View {
    iconButton(.back, diameter: 28, label: String(localized: "Back"), action: action)
}

struct WatchProgressSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { timeline in
            let cycle = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            Circle()
                .trim(from: 0, to: 0.79)
                .stroke(WatchPalette.blue, style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
                .frame(width: 11.25, height: 11.25)
                .rotationEffect(.degrees(reduceMotion ? 0 : cycle * 360))
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }
}

struct AudioBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let heights: [CGFloat] = [6, 12, 9, 14, 7, 11]
    private let periods = [0.9, 1.1, 0.8, 1.2, 1.0, 0.85]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(heights.indices, id: \.self) { index in
                    let wave = CGFloat((1 - cos(time * 2 * .pi / periods[index])) / 2)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(WatchPalette.red)
                        .frame(width: 3, height: heights[index])
                        .scaleEffect(x: 1, y: reduceMotion ? 1 : 0.45 + 0.55 * wave)
                }
            }
            .frame(height: 14)
        }
        .accessibilityHidden(true)
    }
}

struct WatchIcon: View {
    enum Kind { case list, back, flag, pause, stop, dot, check, upload, lines, offline, clock, play, phone, watch, settings, inbox, link, location, grid, options, mic, headphones, calendar, bell }
    let kind: Kind
    let size: CGFloat

    init(_ kind: Kind, size: CGFloat) {
        self.kind = kind
        self.size = size
    }

    var body: some View {
        Group {
            switch kind {
            case .stop: RoundedRectangle(cornerRadius: 3)
            case .dot: Circle()
            case .phone, .watch, .settings, .inbox, .link, .location, .play, .offline, .clock, .grid, .options, .mic, .headphones, .calendar, .bell:
                Image(systemName: symbol).font(.system(size: size, weight: .medium))
            default:
                Canvas { context, canvas in
                    let unit = canvas.width / 24
                    var path = Path()
                    func stroke(_ points: [(CGFloat, CGFloat)]) {
                        guard let start = points.first else { return }
                        path.move(to: CGPoint(x: start.0 * unit, y: start.1 * unit))
                        for (x, y) in points.dropFirst() { path.addLine(to: CGPoint(x: x * unit, y: y * unit)) }
                    }

                    switch kind {
                    case .list:
                        for y: CGFloat in [6, 12, 18] {
                            stroke([(9, y), (21, y)])
                            stroke([(4, y), (4.01, y)])
                        }
                    case .back: stroke([(15, 18), (9, 12), (15, 6)])
                    case .flag: stroke([(5, 22), (5, 3), (17, 3), (14.5, 7.5), (17, 12), (5, 12)])
                    case .pause:
                        stroke([(9, 5), (9, 19)])
                        stroke([(15, 5), (15, 19)])
                    case .check: stroke([(20, 6), (9, 17), (4, 12)])
                    case .upload:
                        stroke([(12, 19), (12, 5)])
                        stroke([(5, 12), (12, 5), (19, 12)])
                    case .lines:
                        stroke([(4, 6), (20, 6)])
                        stroke([(4, 12), (14, 12)])
                        stroke([(4, 18), (11, 18)])
                    default: break
                    }
                    let thickness: CGFloat = kind == .check || kind == .pause ? 3 : 2.5
                    context.stroke(path, with: .foreground,
                                   style: .init(lineWidth: thickness * unit, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch kind {
        case .phone: "iphone"
        case .watch: "applewatch"
        case .settings: "gearshape"
        case .inbox: "tray"
        case .link: "link"
        case .location: "mappin.circle"
        case .play: "play.fill"
        case .offline: "icloud.slash"
        case .clock: "clock"
        case .grid: "square.grid.2x2"
        case .options: "ellipsis"
        case .mic: "mic"
        case .headphones: "headphones"
        case .calendar: "calendar"
        case .bell: "bell"
        default: ""
        }
    }
}

private enum WatchTypography {
    private static let inter: CGFont? = {
        guard let url = Bundle.main.url(forResource: "Inter", withExtension: "ttf"),
              let provider = CGDataProvider(url: url as CFURL) else { return nil }
        return CGFont(provider)
    }()

    static func font(size: CGFloat, weight: Font.Weight) -> Font {
        guard let inter else { return .system(size: size, weight: weight) }
        let value = weight == .bold ? 700 : weight == .semibold ? 600 : 400
        let variations = [NSNumber(value: 0x77676874): NSNumber(value: value)] // OpenType wght axis
        let descriptor = CTFontDescriptorCreateWithAttributes(
            [kCTFontVariationAttribute: variations] as CFDictionary
        )
        return Font(CTFontCreateWithGraphicsFont(inter, size, nil, descriptor))
    }
}
