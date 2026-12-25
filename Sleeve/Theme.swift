import SwiftUI

/// Visual language: a record deck. Albums are records, the run is a record playing, actions are glass.
/// The colors come from the theme chosen in Settings → General.
enum Theme {
    static var accent: Color { AppTheme.current.accent }
    static var accentText: Color { AppTheme.current.accentText }
    static var jp: Color { AppTheme.current.jp }
    static var tw: Color { AppTheme.current.tw }
    /// English badges: one neutral grey in every theme, apart from the JP and TW colors.
    static let en = Color(white: 0.42)
    static var backdrop: Color { AppTheme.current.backdrop }
    // status badges, dark enough for their white text (4.5:1)
    static let good = Color(red: 0.14, green: 0.52, blue: 0.26)
    static let neutral = Color(red: 0.46, green: 0.46, blue: 0.48)
    static let bad = Color(red: 0.83, green: 0.24, blue: 0.22)
    static let amber = Color(red: 0.61, green: 0.42, blue: 0)
    static let vinyl = Color(white: 0.07)
    /// Red for text: system red reads about 3:1 on the dark background, this lighter red about 4.5:1.
    static let alert = Color(red: 1, green: 0.55, blue: 0.5)
    /// Highlighter yellow for what differs between names: one color in every theme, apart from the accent
    /// (which marks the selected name), with dark text at about 13:1.
    static let mark = Color(red: 1, green: 0.84, blue: 0.35)
}

/// The chosen theme and text size. Views read their colors and fonts through it, so a change redraws them where they
/// are, with their scroll position and selection.
@Observable
final class Appearance {
    static let shared = Appearance()
    var theme = AppTheme(rawValue: UserDefaults.standard.string(forKey: AppTheme.key) ?? "") ?? .classic {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: AppTheme.key) }
    }
    var textSize = TextSize(rawValue: UserDefaults.standard.string(forKey: TextSize.key) ?? "") ?? .standard {
        didSet { UserDefaults.standard.set(textSize.rawValue, forKey: TextSize.key) }
    }
}

/// A color theme, checked with scripts/palette.py: white text on the accent and on both badges has a contrast of
/// at least 4.5:1, and Japanese and Taiwanese stay apart in normal vision and with red-green color blindness.
/// Coral sits close to red, so destructive buttons aren't filled red next to the accent.
enum AppTheme: String, CaseIterable, Identifiable {
    case classic, midnight, lagoon, ember, forest, sakura, cobalt, graphite
    static let key = "theme"
    static var current: AppTheme { Appearance.shared.theme }
    var id: String { rawValue }

    var name: LocalizedStringKey {
        switch self {
        case .midnight: "Midnight"
        case .lagoon: "Lagoon"
        case .classic: "Classic"
        case .ember: "Ember"
        case .forest: "Forest"
        case .sakura: "Sakura"
        case .cobalt: "Cobalt"
        case .graphite: "Graphite"
        }
    }

    var accent: Color {
        switch self {
        case .midnight: Color(red: 0.53, green: 0.34, blue: 0.91)  // violet
        case .lagoon: Color(red: 0.04, green: 0.51, blue: 0.47)    // teal
        case .classic: Color(red: 0.77, green: 0.32, blue: 0.23)   // needle-tip coral
        case .ember: Color(red: 0.69, green: 0.37, blue: 0.04)     // amber
        case .forest: Color(red: 0.16, green: 0.52, blue: 0.30)    // green
        case .sakura: Color(red: 0.78, green: 0.27, blue: 0.48)    // cherry-blossom pink
        case .cobalt: Color(red: 0.18, green: 0.40, blue: 0.86)    // blue
        case .graphite: Color(red: 0.44, green: 0.46, blue: 0.52)  // grey, light enough that on and off toggles differ
        }
    }
    var jp: Color {
        switch self {
        case .midnight: Color(red: 0.81, green: 0.25, blue: 0.41)
        case .lagoon: Color(red: 0.81, green: 0.27, blue: 0.26)
        case .classic: Color(red: 0.82, green: 0.22, blue: 0.50)
        case .ember: Color(red: 0.80, green: 0.20, blue: 0.36)
        case .forest: Color(red: 0.78, green: 0.22, blue: 0.60)
        case .sakura: Color(red: 0.81, green: 0.28, blue: 0.17)
        case .cobalt: Color(red: 0.77, green: 0.32, blue: 0.05)
        case .graphite: Color(red: 0.81, green: 0.28, blue: 0.19)
        }
    }
    var tw: Color {
        switch self {
        case .midnight: Color(red: 0.04, green: 0.49, blue: 0.71)
        case .lagoon: Color(red: 0.27, green: 0.42, blue: 0.91)
        case .classic: Color(red: 0.19, green: 0.44, blue: 0.87)
        case .ember: Color(red: 0.16, green: 0.45, blue: 0.82)
        case .forest: Color(red: 0.12, green: 0.45, blue: 0.85)
        case .sakura: Color(red: 0.12, green: 0.48, blue: 0.75)
        case .cobalt: Color(red: 0.02, green: 0.51, blue: 0.55)
        case .graphite: Color(red: 0.15, green: 0.46, blue: 0.84)
        }
    }
    /// The accent as text or a thin line on the dark background, where the accent itself reads too dark.
    var accentText: Color {
        switch self {
        case .classic: Color(red: 0.89, green: 0.43, blue: 0.34)
        case .midnight: Color(red: 0.63, green: 0.48, blue: 0.96)
        case .lagoon: Color(red: 0.23, green: 0.62, blue: 0.58)
        case .ember: Color(red: 0.81, green: 0.49, blue: 0.16)
        case .forest: Color(red: 0.34, green: 0.62, blue: 0.45)
        case .sakura: Color(red: 0.87, green: 0.41, blue: 0.60)
        case .cobalt: Color(red: 0.39, green: 0.56, blue: 0.90)
        case .graphite: Color(red: 0.55, green: 0.56, blue: 0.62)
        }
    }
    /// The top of the window background, under the artwork glow.
    var backdrop: Color {
        switch self {
        case .midnight: Color(red: 0.09, green: 0.075, blue: 0.16)
        case .lagoon: Color(red: 0.05, green: 0.11, blue: 0.12)
        case .classic: Color(red: 0.16, green: 0.10, blue: 0.14)
        case .ember: Color(red: 0.16, green: 0.11, blue: 0.06)
        case .forest: Color(red: 0.06, green: 0.12, blue: 0.08)
        case .sakura: Color(red: 0.18, green: 0.08, blue: 0.14)
        case .cobalt: Color(red: 0.06, green: 0.09, blue: 0.18)
        case .graphite: Color(red: 0.11, green: 0.11, blue: 0.12)
        }
    }
}

/// Text size, from Settings → General. macOS ignores dynamicTypeSize, so the app's fonts scale themselves:
/// use `.app(.caption)` and `.app(size:)` in place of `.caption` and `.system(size:)` for interface text, and
/// `TextSize.of(_:)` for a length that holds text (a label column, a text column's width).
enum TextSize: String, CaseIterable, Identifiable {
    case small, standard, larger
    static let key = "textSize"
    static var current: TextSize { Appearance.shared.textSize }
    var id: String { rawValue }
    var name: LocalizedStringKey {
        switch self {
        case .small: "Small"
        case .standard: "Default"
        case .larger: "Larger"
        }
    }
    var scale: CGFloat {
        switch self {
        case .small: 1  // the system's own sizes
        case .standard: 1.15
        case .larger: 1.3
        }
    }
    /// A length at the chosen text size.
    static func of(_ length: CGFloat) -> CGFloat { length * current.scale }
}

extension Font {
    /// A text style at the chosen text size. Small is macOS's own point size for the style.
    static func app(_ style: Font.TextStyle) -> Font {
        let (size, weight): (CGFloat, Font.Weight) = switch style {
        case .largeTitle: (26, .regular)
        case .title: (22, .regular)
        case .title2: (17, .regular)
        case .title3: (15, .regular)
        case .headline: (13, .bold)
        case .subheadline: (11, .regular)
        case .callout: (12, .regular)
        case .footnote, .caption, .caption2: (10, .regular)
        default: (13, .regular)  // body
        }
        return .system(size: size * TextSize.current.scale, weight: weight)
    }

    static func app(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * TextSize.current.scale, weight: weight, design: design)
    }
}

/// A small picture of a theme for Settings: the window background, a record with the accent label,
/// the JP and TW badges and a Write button.
struct ThemePreview: View {
    var theme: AppTheme
    var selected: Bool

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                LinearGradient(colors: [theme.backdrop, Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(Theme.vinyl)
                        Circle().stroke(Color.white.opacity(0.08), lineWidth: 0.6).padding(5)
                        Circle().stroke(Color.white.opacity(0.08), lineWidth: 0.6).padding(9)
                        Circle().fill(theme.accent).frame(width: 15)
                    }
                    .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 4) {
                            chip("JP", theme.jp)
                            chip("TW", theme.tw)
                        }
                        Text("Write").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .background(theme.accent, in: Capsule())
                    }
                }
            }
            .frame(height: 76)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? theme.accent : Color.white.opacity(0.12), lineWidth: selected ? 2 : 1))
            HStack(spacing: 4) {
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent) }
                Text(theme.name).font(.app(.callout))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(theme.name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func chip(_ text: String, _ color: Color) -> some View {
        Text(verbatim: text).font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(color, in: Capsule())
    }
}

// MARK: - Liquid Glass with a pre-macOS 26 fallback

extension View {
    @ViewBuilder func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            // plain glass would pick up the window tint and look like a second primary button
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass).tint(.clear) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }

    /// A glass panel; tinted glass when a color is given.
    @ViewBuilder func glassPanel(cornerRadius: CGFloat = 16, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(tint?.opacity(0.14)), in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            background((tint ?? .clear).opacity(0.12), in: RoundedRectangle(cornerRadius: cornerRadius))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }

    @ViewBuilder func glassCapsule(tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(tint?.opacity(0.55)), in: Capsule())
        } else {
            background((tint ?? .gray).opacity(0.75), in: Capsule())
        }
    }
}

// MARK: - Content cards (glass is for controls; scrolling content gets a light card)

extension View {
    func card(cornerRadius: CGFloat = 16, tint: Color? = nil) -> some View {
        background((tint ?? .white).opacity(tint == nil ? 0.05 : 0.14), in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(.white.opacity(0.08), lineWidth: 1))
    }

    /// Lets the artwork background run under the title bar; content fades softly beneath it.
    @ViewBuilder func transparentToolbar() -> some View {
        if #available(macOS 26.0, *) {
            toolbarBackgroundVisibility(.hidden, for: .windowToolbar).scrollEdgeEffectStyle(.soft, for: .top)
        } else if #available(macOS 15.0, *) {
            toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            self
        }
    }
}

// MARK: - Images

/// Artwork loader with an in-memory cache. Keeps showing the previous image until the next one
/// arrives, so the spinning record and scrolling rows never flash a placeholder.
@MainActor
final class ImageCache {
    static let shared = NSCache<NSURL, NSImage>()

    /// The image at this URL, from the cache or downloaded into it.
    @MainActor static func load(_ url: URL) async -> NSImage? {
        if let hit = shared.object(forKey: url as NSURL) { return hit }
        guard let (data, _) = try? await URLSession.shared.data(from: url), let img = NSImage(data: data) else { return nil }
        shared.setObject(img, forKey: url as NSURL)
        return img
    }
}

struct CachedImage<Placeholder: View>: View {
    var url: URL?
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() } else { placeholder() }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let img = await ImageCache.load(url) { image = img }
        }
    }
}

// MARK: - Record

/// A vinyl record with the album artwork as its center label.
struct RecordDisc: View {
    var artwork: URL?
    var size: CGFloat
    /// When set, a printed paper label with these lines replaces the artwork label.
    var label: PaperLabel.Lines? = nil

    var body: some View {
        ZStack {
            Circle().fill(Theme.vinyl)
            // grooves
            if label != nil {
                // a few distinct bands over faint fine grooves, like a pressed LP
                ForEach([0.93, 0.85, 0.77, 0.69, 0.61, 0.54] as [CGFloat], id: \.self) { f in
                    Circle().stroke(Color.white.opacity(0.10), lineWidth: max(0.8, size * 0.003))
                        .frame(width: size * f, height: size * f)
                }
            }
            ForEach(0..<Int(size / 9), id: \.self) { i in
                Circle()
                    .stroke(Color.white.opacity(label != nil ? 0.025 : (i.isMultiple(of: 3) ? 0.07 : 0.035)), lineWidth: 0.6)
                    .padding(size * 0.03 + CGFloat(i) * 4.2)
            }
            .mask(Circle().padding(size * 0.03))
            .drawingGroup()  // one layer to rotate, however many grooves
            // light catching the grooves
            Circle().fill(AngularGradient(colors: [.clear, .white.opacity(label != nil ? 0.08 : 0.16), .clear, .clear, .white.opacity(label != nil ? 0.05 : 0.10), .clear],
                                          center: .center))
                .blendMode(.screen)
            // center label
            if let label {
                PaperLabel(lines: label, size: size * 0.46)
            } else {
                CachedImage(url: artwork) {
                    LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                }
                .frame(width: size * 0.36, height: size * 0.36)
                .clipShape(Circle())
                .overlay(Circle().stroke(.black.opacity(0.4), lineWidth: 1))
                Circle().fill(Color(white: 0.85)).frame(width: size * 0.025)  // spindle hole
            }
            Circle().stroke(Color(white: label != nil ? 0.22 : 0.32), lineWidth: max(1, size * 0.004))  // rim
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A printed record label: album title above the spindle, artist below, small print around the edge.
struct PaperLabel: View {
    struct Lines: Equatable { var title: String; var subtitle: String; var top: String; var bottom: String }
    var lines: Lines
    var size: CGFloat

    var body: some View {
        let ink = Color(white: 0.16)
        ZStack {
            Circle().fill(Color(red: 0.86, green: 0.89, blue: 0.91))
            Circle().stroke(ink.opacity(0.18), lineWidth: 0.5).padding(size * 0.05)
            Text(lines.top).font(.system(size: size * 0.042, weight: .semibold)).tracking(size * 0.008)
                .foregroundStyle(ink.opacity(0.55)).offset(y: -size * 0.36)
            Text(lines.title).font(.system(size: size * 0.1, weight: .bold)).foregroundStyle(ink)
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.55)
                .frame(width: size * 0.74, height: size * 0.24, alignment: .bottom)
                .offset(y: -size * 0.19)
            Circle().fill(Color(white: 0.45)).frame(width: size * 0.05)  // spindle hole
                .overlay(Circle().stroke(ink.opacity(0.4), lineWidth: 0.5))
            Text(lines.subtitle).font(.system(size: size * 0.07, weight: .medium)).foregroundStyle(ink.opacity(0.8))
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: size * 0.7).offset(y: size * 0.13)
            HStack(spacing: size * 0.012) {
                HStack(spacing: size * 0.004) {  // barcode
                    ForEach(Array([1, 2, 1, 1, 3, 1, 2, 1, 1, 2].enumerated()), id: \.offset) { _, w in
                        Rectangle().fill(ink.opacity(0.6)).frame(width: size * 0.004 * CGFloat(w), height: size * 0.03)
                    }
                }
                Text(lines.bottom).font(.system(size: size * 0.03, weight: .semibold, design: .monospaced)).foregroundStyle(ink.opacity(0.5))
            }
            .offset(y: size * 0.35)
        }
        .frame(width: size, height: size)
    }
}

/// The deck's centerpiece: the album cover on the left, the record overlapping its right edge, and a slim
/// tonearm at rest on the right that swings onto the record while a run is going.
/// Positions are in units of the cover side.
struct DeckRecord: View {
    var artwork: URL?
    var label: PaperLabel.Lines
    var playing: Bool
    var size: CGFloat  // cover side
    @State private var armDown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let lead: CGFloat = 0.03         // room for the tilted cover's corners, which reach past its frame
    static let widthRatio: CGFloat = 2.05 + lead  // total width ÷ cover side, for layout
    static let tuck: CGFloat = 0.08         // how much further the record overlaps the cover, in cover sides
    static let heightRatio: CGFloat = 1

    var body: some View {
        let u = size
        let disc = u * 0.975
        ZStack(alignment: .topLeading) {
            CachedImage(url: artwork) {
                ZStack {
                    Rectangle().fill(Color(white: 0.18))
                    Image(systemName: "music.note").font(.system(size: u * 0.14)).foregroundStyle(.secondary)
                }
            }
            .frame(width: u, height: u)
            .clipShape(RoundedRectangle(cornerRadius: u * 0.012))
            .overlay(RoundedRectangle(cornerRadius: u * 0.012).stroke(.white.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.4), radius: u * 0.035, y: u * 0.015)
            .rotationEffect(.degrees(-3))  // a sleeve set down by hand, not squared up
            TimelineView(.animation(paused: !playing || reduceMotion)) { ctx in
                RecordDisc(artwork: nil, size: disc, label: label)
                    // 33⅓ rpm = one turn every 1.8 s
                    .rotationEffect(.degrees(playing && !reduceMotion ? ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) * 200 : 0))
            }
            .frame(width: disc, height: disc)
            .shadow(color: .black.opacity(0.5), radius: u * 0.03, x: -u * 0.01, y: u * 0.015)
            .offset(x: u * (1.421 - Self.tuck) - disc / 2, y: u * 0.5 - disc / 2)
            RoundedRectangle(cornerRadius: u * 0.1)  // recessed plate the tonearm is mounted in
                .fill(.black.opacity(0.18))
                .overlay(RoundedRectangle(cornerRadius: u * 0.1).stroke(.white.opacity(0.08), lineWidth: 1))
                .frame(width: u * 0.2, height: u * 0.38)
                .offset(x: u * (1.92 - Self.tuck), y: 0)
            Tonearm(unit: u)
                .rotationEffect(.degrees(armDown ? 18 : 0), anchor: Tonearm.pivot)
                .offset(x: u * (1.92 - Self.tuck), y: 0)
        }
        .padding(.leading, u * Self.lead)
        .frame(width: u * Self.widthRatio, height: u * Self.heightRatio, alignment: .topLeading)
        .onChange(of: playing, initial: true) { _, on in withAnimation(reduceMotion ? nil : .spring(duration: 1.1, bounce: 0.15)) { armDown = on } }
        .accessibilityHidden(true)
    }
}

/// Tonearm: a dark block pivot with a lighter cap, a white tube arm, a dark collar and an angled headshell.
struct Tonearm: View {
    var unit: CGFloat
    static let width: CGFloat = 0.2, height: CGFloat = 0.86, axis: CGFloat = 0.1, pivotY: CGFloat = 0.09
    static let pivot = UnitPoint(x: axis / width, y: pivotY / height)

    var body: some View {
        let u = unit, x = Self.axis * u, py = Self.pivotY * u
        ZStack(alignment: .topLeading) {
            Capsule()  // arm tube
                .fill(LinearGradient(colors: [Color(white: 0.97), Color(white: 0.78)], startPoint: .leading, endPoint: .trailing))
                .frame(width: u * 0.02, height: u * 0.6)
                .offset(x: x - u * 0.01, y: py)
            RoundedRectangle(cornerRadius: u * 0.005).fill(Color(white: 0.22))  // collar
                .frame(width: u * 0.028, height: u * 0.06)
                .offset(x: x - u * 0.014, y: py + u * 0.58)
            RoundedRectangle(cornerRadius: u * 0.008)  // headshell, toe angled in toward the record
                .fill(LinearGradient(colors: [Color(white: 0.34), Color(white: 0.2)], startPoint: .leading, endPoint: .trailing))
                .frame(width: u * 0.05, height: u * 0.13)
                .rotationEffect(.degrees(20), anchor: .top)
                .offset(x: x - u * 0.032, y: py + u * 0.63)
            ZStack(alignment: .topLeading) {  // pivot block with a lighter cap
                RoundedRectangle(cornerRadius: u * 0.012)
                    .fill(LinearGradient(colors: [Color(white: 0.26), Color(white: 0.14)], startPoint: .top, endPoint: .bottom))
                    .frame(width: u * 0.11, height: u * 0.09)
                RoundedRectangle(cornerRadius: u * 0.008)
                    .fill(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.3)], startPoint: .top, endPoint: .bottom))
                    .frame(width: u * 0.07, height: u * 0.045)
                    .offset(x: u * 0.012, y: u * 0.01)
            }
            .offset(x: x - u * 0.055, y: py - u * 0.045)
        }
        .frame(width: Self.width * u, height: Self.height * u, alignment: .topLeading)
        .shadow(color: .black.opacity(0.45), radius: u * 0.012, x: u * 0.008, y: u * 0.012)
        .accessibilityHidden(true)
    }
}

/// The current artwork, blurred into the window background, like light off a record sleeve. Without artwork
/// (every page but the Deck) it's the theme's own color, so text keeps one steady contrast whatever the cover.
struct AmbientBackground: View {
    var artwork: URL?
    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.backdrop, Color(white: 0.06)], startPoint: .top, endPoint: .bottom)
            CachedImage(url: artwork) { Color.clear }
                .blur(radius: 90)
                .opacity(0.55)
                .animation(.easeInOut(duration: 1.2), value: artwork)
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Album artwork as a sleeve with its record peeking out, for list rows.
struct Sleeve: View {
    var artwork: URL?
    var size: CGFloat
    var body: some View {
        ZStack(alignment: .leading) {
            RecordDisc(artwork: artwork, size: size * 0.92).offset(x: size * 0.38)
            CachedImage(url: artwork) {
                Image(systemName: "music.note").foregroundStyle(.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .shadow(color: .black.opacity(0.35), radius: 4, x: 2, y: 2)
        }
        .frame(width: size * 1.4, height: size, alignment: .leading)
        .accessibilityHidden(true)
    }
}
