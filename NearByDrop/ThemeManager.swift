import Cocoa
import SwiftUI

enum PreviewRuntime {
    static var isSwiftUIPreviews: Bool {
#if DEBUG
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
            || ProcessInfo.processInfo.environment["NEARBYDROP_DESIGN_PREVIEW"] == "1"
#else
        false
#endif
    }
}

/// Select readable ink for the actual accent/surface pair, including bright system accents.
enum NearbyButtonInk {
    static func color(fill: Color, surface: Color, opacity: Double = 1, dark: Bool) -> Color {
        var useBlack = false
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            guard let foreground = NSColor(fill).usingColorSpace(.sRGB),
                  let background = NSColor(surface).usingColorSpace(.sRGB) else { return }
            func linear(_ value: Double) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            let alpha = min(1, max(0, opacity))
            let r = foreground.redComponent * alpha + background.redComponent * (1 - alpha)
            let g = foreground.greenComponent * alpha + background.greenComponent * (1 - alpha)
            let b = foreground.blueComponent * alpha + background.blueComponent * (1 - alpha)
            let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
            useBlack = (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05)
        }
        return useBlack ? .black : .white
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"
    case viceNights = "Vice Nights"
    case coastalSunrise = "Coastal Sunrise"
    case midnightRoute = "Midnight Route"
    case forestTrail = "Forest Trail"
    case lavenderSky = "Lavender Sky"
    case emberGlow = "Ember Glow"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        case .viceNights: return "sun.horizon.fill"
        case .coastalSunrise: return "sun.max.fill"
        case .midnightRoute: return "road.lanes"
        case .forestTrail: return "leaf.fill"
        case .lavenderSky: return "cloud.fill"
        case .emberGlow: return "flame.fill"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light, .coastalSunrise, .lavenderSky: return .light
        case .dark, .viceNights, .midnightRoute, .forestTrail, .emberGlow: return .dark
        }
    }

    func apply() {
        switch self {
        case .system:
            NSApp.appearance = nil
        case .light, .coastalSunrise, .lavenderSky:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark, .viceNights, .midnightRoute, .forestTrail, .emberGlow:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

enum AccentOption: String, CaseIterable, Identifiable {
    case blue = "QuickShare Blue"
    case cyan = "AirDrop Cyan"
    case green = "Android Green"
    case purple = "Royal Purple"
    case orange = "Sunset Orange"
    case pink = "Neon Pink"
    case graphite = "Graphite"

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .blue: return Color(red: 0.16, green: 0.36, blue: 0.78)
        case .cyan: return Color(nsColor: .systemCyan)
        case .green: return Color(nsColor: .systemGreen)
        case .purple: return Color(red: 0.36, green: 0.32, blue: 0.86)
        case .orange: return Color(nsColor: .systemOrange)
        case .pink: return Color(nsColor: .systemPink)
        case .graphite: return Color(nsColor: .systemGray)
        }
    }

    var nsColor: NSColor {
        switch self {
        case .blue: return NSColor(red: 0.16, green: 0.36, blue: 0.78, alpha: 1)
        case .cyan: return .systemCyan
        case .green: return .systemGreen
        case .purple: return NSColor(red: 0.36, green: 0.32, blue: 0.86, alpha: 1)
        case .orange: return .systemOrange
        case .pink: return .systemPink
        case .graphite: return .systemGray
        }
    }
}

enum MenuBarIconStyle: String, CaseIterable, Identifiable {
    case quickShare = "Quick Share"
    case antenna = "AirDrop Waves"
    case paperplane = "Paperplane"
    case send = "Send"
    case download = "Download"
    case share = "Share"

    var id: String { rawValue }

    var sfSymbol: String {
        switch self {
        case .quickShare: return "arrow.up.arrow.down"
        case .antenna: return "dot.radiowaves.left.and.right"
        case .paperplane: return "arrow.down.circle"
        case .send: return "paperplane"
        case .download: return "tray.and.arrow.down"
        case .share: return "square.and.arrow.up"
        }
    }

    var displayName: String {
        switch self {
        case .quickShare: return "Arrows"
        case .antenna: return "Signal"
        case .paperplane: return "Circle"
        case .send: return "Send"
        case .download: return "Download"
        case .share: return "Share"
        }
    }
}

final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    @Published var currentTheme: AppTheme {
        didSet {
            guard !PreviewRuntime.isSwiftUIPreviews else { return }
            UserDefaults.standard.set(currentTheme.rawValue, forKey: "appTheme")
            currentTheme.apply()
        }
    }

    @Published var currentAccent: AccentOption {
        didSet {
            guard !PreviewRuntime.isSwiftUIPreviews else { return }
            UserDefaults.standard.set(currentAccent.rawValue, forKey: "appAccent")
        }
    }

    @Published var menuBarIconStyle: MenuBarIconStyle {
        didSet {
            guard !PreviewRuntime.isSwiftUIPreviews else { return }
            UserDefaults.standard.set(menuBarIconStyle.rawValue, forKey: "menuBarIconStyle")
            onMenuBarIconChanged?()
        }
    }

#if DEBUG
    @Published private(set) var figmaPreviewAccent: AccentOption?
    @Published var screenshotTheme: AppTheme?
#endif

    var onMenuBarIconChanged: (() -> Void)?

    var presentationAccentOption: AccentOption {
#if DEBUG
        figmaPreviewAccent ?? currentAccent
#else
        currentAccent
#endif
    }

    var resolvedTheme: AppTheme {
#if DEBUG
        screenshotTheme ?? currentTheme
#else
        currentTheme
#endif
    }
    var isViceNights: Bool { resolvedTheme == .viceNights }
    var palette: NearbyThemePalette? { resolvedTheme.palette }
    var isCustom: Bool { palette != nil }
    var presentationAccent: Color { palette?.accent ?? presentationAccentOption.color }
    var windowSurface: Color { palette?.background ?? Color(nsColor: .windowBackgroundColor) }
    var cardSurface: Color { palette?.surface ?? Color(nsColor: .controlBackgroundColor) }
    var primaryText: Color { palette?.text ?? .primary }
    var secondaryText: Color { palette?.secondaryText ?? .secondary }
    func navigationText(selected: Bool) -> Color {
        selected ? presentationAccent : secondaryText
    }
    var surfaceBorder: Color { palette?.border ?? Color.primary.opacity(0.12) }
    var buttonFill: Color { palette?.button ?? presentationAccent }
    var successColor: Color { palette?.success ?? .green }
    var errorColor: Color { palette?.error ?? .red }
    var signalColor: Color { palette?.signal ?? presentationAccent }

    func applyViceNightsEditionIfNeeded(_ isEdition: Bool) {
        guard isEdition, !PreviewRuntime.isSwiftUIPreviews,
              !UserDefaults.standard.bool(forKey: "hasOpenedViceNightsEdition") else { return }
        currentTheme = .viceNights
        UserDefaults.standard.set(true, forKey: "hasOpenedViceNightsEdition")
    }

#if DEBUG
    func useFigmaPreviewPalette() {
        figmaPreviewAccent = .blue
    }
#endif

    private init() {
        if PreviewRuntime.isSwiftUIPreviews {
            self.currentTheme = .system
            self.currentAccent = .blue
            self.menuBarIconStyle = .quickShare
            return
        }

        let savedTheme = UserDefaults.standard.string(forKey: "appTheme") ?? AppTheme.system.rawValue
        self.currentTheme = AppTheme(rawValue: savedTheme) ?? .system

        let savedAccent = UserDefaults.standard.string(forKey: "appAccent") ?? AccentOption.blue.rawValue
        self.currentAccent = AccentOption(rawValue: savedAccent) ?? .blue

        let savedIcon = UserDefaults.standard.string(forKey: "menuBarIconStyle") ?? MenuBarIconStyle.quickShare.rawValue
        self.menuBarIconStyle = MenuBarIconStyle(rawValue: savedIcon) ?? .quickShare

        currentTheme.apply()
    }

    func menuBarImage() -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        return NSImage(systemSymbolName: menuBarIconStyle.sfSymbol, accessibilityDescription: "Nearby Drop")?
            .withSymbolConfiguration(config)
    }
}

#if DEBUG
struct FigmaCanvasPreview<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        ThemeManager.shared.useFigmaPreviewPalette()
        self.content = content()
    }

    var body: some View {
        content
    }
}
#endif

final class FeedbackManager: ObservableObject {
    static let shared = FeedbackManager()

    @Published var soundEnabled: Bool {
        didSet {
            guard !PreviewRuntime.isSwiftUIPreviews else { return }
            UserDefaults.standard.set(soundEnabled, forKey: "soundEnabled")
        }
    }

    @Published var hapticsEnabled: Bool {
        didSet {
            guard !PreviewRuntime.isSwiftUIPreviews else { return }
            UserDefaults.standard.set(hapticsEnabled, forKey: "hapticsEnabled")
        }
    }

    init() {
        if PreviewRuntime.isSwiftUIPreviews {
            self.soundEnabled = true
            self.hapticsEnabled = true
            return
        }

        if UserDefaults.standard.object(forKey: "soundEnabled") == nil {
            self.soundEnabled = true
        } else {
            self.soundEnabled = UserDefaults.standard.bool(forKey: "soundEnabled")
        }

        if UserDefaults.standard.object(forKey: "hapticsEnabled") == nil {
            self.hapticsEnabled = true
        } else {
            self.hapticsEnabled = UserDefaults.standard.bool(forKey: "hapticsEnabled")
        }
    }

    // MARK: - Audio Artifacts
    func playSuccess() {
        guard soundEnabled else { return }
        NSSound(named: "Glass")?.play()
    }

    func playIncoming() {
        guard soundEnabled else { return }
        (NSSound(named: "Bottle") ?? NSSound(named: "Ping"))?.play()
    }

    func playStart() {
        guard soundEnabled else { return }
        NSSound(named: "Pop")?.play()
    }

    func playError() {
        guard soundEnabled else { return }
        NSSound(named: "Basso")?.play()
    }

    // MARK: - Trackpad Vibration / Haptics
    func vibrateSuccess() {
        guard hapticsEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    func vibrateClick() {
        guard hapticsEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    func vibrateTap() {
        guard hapticsEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
}

// Original sunset palette and vector artwork; no third-party game assets.
enum ViceNightsPalette {
    static let background = Color(red: 0.075, green: 0.045, blue: 0.12)
    static let card = Color(red: 0.14, green: 0.09, blue: 0.20)
    static let pink = Color(red: 1.0, green: 0.60, blue: 0.77)
    static let cyan = Color(red: 0.39, green: 0.89, blue: 0.91)
    static let button = Color(red: 0.68, green: 0.10, blue: 0.34)
}

struct ViceNightsHeader: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            Self.draw(in: &context, size: size)
        }
        .opacity(contrast == .increased ? 0.12 : 0.24)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // Bound type inference for the older compiler used by the Intel runner.
    private static func draw(in context: inout GraphicsContext, size: CGSize) {
        // Keep the left side quiet behind the app name and the right side clear of the status badge.
        let horizon = CGPoint(x: size.width * 0.58, y: size.height * 0.48)
        let sun = CGRect(x: horizon.x - 25, y: horizon.y - 25, width: 50, height: 50)
        context.fill(Path(ellipseIn: sun), with: .linearGradient(
            Gradient(colors: [ViceNightsPalette.pink, Color(red: 1, green: 0.48, blue: 0.30)]),
            startPoint: CGPoint(x: sun.midX, y: sun.minY), endPoint: CGPoint(x: sun.midX, y: sun.maxY)))
        for offset in [0.0, 7.0, 15.0] {
            let stripe = CGRect(x: sun.minX, y: sun.midY + offset, width: sun.width, height: 3)
            context.fill(Path(stripe), with: .color(ViceNightsPalette.background))
        }
        let palms: [(CGFloat, CGFloat)] = [(0.74, 0.92), (0.44, 0.65)]
        let angles: [CGFloat] = [-2.9, -2.3, -1.6, -0.9, -0.25, 0.4]
        for (x, scale) in palms {
            let crown = CGPoint(x: size.width * x, y: size.height * (1 - 0.74 * scale))
            var trunk = Path()
            trunk.move(to: CGPoint(x: crown.x - 9 * scale, y: size.height))
            trunk.addQuadCurve(to: crown, control: CGPoint(x: crown.x + 2, y: size.height * 0.6))
            context.stroke(trunk, with: .color(ViceNightsPalette.cyan.opacity(0.55)), lineWidth: 3 * scale)
            for angle in angles {
                var frond = Path()
                frond.move(to: crown)
                let end = CGPoint(x: crown.x + cos(angle) * 28 * scale, y: crown.y + sin(angle) * 18 * scale + 10 * scale)
                frond.addQuadCurve(to: end, control: CGPoint(x: (crown.x + end.x) / 2, y: min(crown.y, end.y) - 13 * scale))
                context.stroke(frond, with: .color(ViceNightsPalette.cyan.opacity(0.55)), style: StrokeStyle(lineWidth: 2 * scale, lineCap: .round))
            }
        }
    }
}

/// Complete palettes share native controls; only the content treatment changes.
struct NearbyThemePalette {
    let background: Color
    let surface: Color
    let text: Color
    let secondaryText: Color
    let accent: Color
    let signal: Color
    let button: Color
    let border: Color
    let success: Color
    let error: Color

    private static func color(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }

    init(background: UInt32, surface: UInt32, text: UInt32, secondary: UInt32,
         accent: UInt32, signal: UInt32, button: UInt32, border: UInt32, success: UInt32, error: UInt32) {
        self.background = Self.color(background); self.surface = Self.color(surface)
        self.text = Self.color(text); self.secondaryText = Self.color(secondary)
        self.accent = Self.color(accent); self.signal = Self.color(signal)
        self.button = Self.color(button); self.border = Self.color(border)
        self.success = Self.color(success); self.error = Self.color(error)
    }
}

extension AppTheme {
    var palette: NearbyThemePalette? {
        switch self {
        case .system, .light, .dark: return nil
        case .viceNights:
            return NearbyThemePalette(background: 0x120D21, surface: 0x20162D, text: 0xF9F6FE, secondary: 0xCDBEDB,
                                      accent: 0xFF93BF, signal: 0x6AE4EC, button: 0xAC1957, border: 0x78506B, success: 0x8CE4BD, error: 0xFFABA9)
        case .coastalSunrise:
            return NearbyThemePalette(background: 0xFFF0DF, surface: 0xFFFAF3, text: 0x352835, secondary: 0x68505D,
                                      accent: 0x9A3455, signal: 0x226778, button: 0x226778, border: 0xBE9197, success: 0x226544, error: 0xA22432)
        case .midnightRoute:
            return NearbyThemePalette(background: 0x0B1724, surface: 0x162838, text: 0xF3F7FC, secondary: 0xB6CBDA,
                                      accent: 0x70DADD, signal: 0xF5A66F, button: 0x17626C, border: 0x456B80, success: 0x85D8AF, error: 0xFFAAA5)
        case .forestTrail:
            return NearbyThemePalette(background: 0x101D18, surface: 0x1D3027, text: 0xF1F8ED, secondary: 0xBCD1BE,
                                      accent: 0xA4DEAA, signal: 0xEBD18B, button: 0x326343, border: 0x52735D, success: 0xA4DEAA, error: 0xFFB4A5)
        case .lavenderSky:
            return NearbyThemePalette(background: 0xF3EEFA, surface: 0xFCFAFF, text: 0x30243F, secondary: 0x63516F,
                                      accent: 0x6B3CA0, signal: 0x355C85, button: 0x6B3CA0, border: 0xB4A0CC, success: 0x326443, error: 0xA02842)
        case .emberGlow:
            return NearbyThemePalette(background: 0x24150F, surface: 0x38231B, text: 0xFFF4E8, secondary: 0xE3C0A8,
                                      accent: 0xFFBC87, signal: 0xF6D98E, button: 0x95421D, border: 0x946248, success: 0xADDB9D, error: 0xFFB4A5)
        }
    }

    var subtitle: String {
        switch self {
        case .viceNights: return "Sunset pink. Ocean cyan. After-dark palms."
        case .coastalSunrise: return "Warm cream. Tropical teal. A softer morning."
        case .midnightRoute: return "Midnight navy. Cyan signals. Clear passage."
        case .forestTrail: return "Deep green. Soft moss. A quieter workspace."
        case .lavenderSky: return "Pale lilac. Violet accents. A lighter outlook."
        case .emberGlow: return "Warm charcoal. Amber signals. Fireside focus."
        default: return "Familiar macOS appearance."
        }
    }
}

struct NearbyThemeArtwork: View {
    let appearance: AppTheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if appearance == .viceNights { ViceNightsHeader() }
            else if let palette = appearance.palette {
                Canvas { context, size in
                    if appearance == .coastalSunrise {
                        let sun = CGRect(x: size.width * 0.77, y: -10, width: 70, height: 70)
                        context.fill(Path(ellipseIn: sun), with: .color(Color(red: 0.97, green: 0.65, blue: 0.42)))
                        for row in 0..<3 {
                            var wave = Path(); let y = size.height * 0.55 + Double(row) * 12
                            wave.move(to: CGPoint(x: size.width * 0.5, y: y))
                            wave.addCurve(to: CGPoint(x: size.width, y: y), control1: CGPoint(x: size.width * 0.65, y: y - 22), control2: CGPoint(x: size.width * 0.82, y: y + 22))
                            context.stroke(wave, with: .color(palette.signal), lineWidth: 2)
                        }
                    } else {
                        for row in 0..<4 {
                            var route = Path()
                            route.move(to: CGPoint(x: size.width * (0.55 + Double(row) * 0.12), y: size.height))
                            route.addLine(to: CGPoint(x: size.width * 0.86, y: 0))
                            context.stroke(route, with: .color(row == 2 ? palette.signal : palette.accent), style: StrokeStyle(lineWidth: 1.5, dash: row == 2 ? [4, 5] : []))
                        }
                    }
                }
                .opacity(contrast == .increased ? 0.08 : 0.19)
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct NonVibrantOpaqueBackground: NSViewRepresentable {
    let color: Color

    func makeNSView(context: Context) -> OpaqueColorNSView {
        let view = OpaqueColorNSView()
        view.fillColor = NSColor(color)
        return view
    }

    func updateNSView(_ nsView: OpaqueColorNSView, context: Context) {
        let updated = NSColor(color)
        if nsView.fillColor != updated {
            nsView.fillColor = updated
            nsView.needsDisplay = true
        }
    }

    final class OpaqueColorNSView: NSView {
        var fillColor: NSColor = .windowBackgroundColor {
            didSet {
                wantsLayer = true
                layer?.backgroundColor = fillColor.cgColor
                layer?.isOpaque = true
            }
        }
        override var isOpaque: Bool { true }
        override var allowsVibrancy: Bool { false }
        override func draw(_ dirtyRect: NSRect) {
            fillColor.setFill()
            dirtyRect.fill()
        }
    }
}

struct NearbyWindowSurface: ViewModifier {
    var usesContainerBackground: Bool = true
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.colorScheme) private var inheritedScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        let base = content
            .environment(\.colorScheme, theme.resolvedTheme.colorScheme ?? inheritedScheme)
            .preferredColorScheme(theme.resolvedTheme.colorScheme)
        if let palette = theme.palette {
            let styled = base
                .foregroundStyle(palette.text)
                .scrollContentBackground(.hidden)
            if usesContainerBackground {
                if #available(macOS 15.0, *) {
                    styled.containerBackground(palette.background, for: .window)
                } else {
                    styled.background(palette.background)
                }
            } else {
                styled.background {
                    NonVibrantOpaqueBackground(color: palette.background)
                        .ignoresSafeArea()
                }
            }
        } else if usesContainerBackground {
            base
        } else {
            base.background(.thickMaterial, ignoresSafeAreaEdges: .all)
        }
    }
}

extension View {
    func nearbyThemedWindow(usesContainerBackground: Bool = true) -> some View {
        modifier(NearbyWindowSurface(usesContainerBackground: usesContainerBackground))
    }
}
