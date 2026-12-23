import AppKit
import SwiftUI

// The look of the main window: one quiet colour, with glass panels and controls on it.
// Blue is a frame the source delivered; ember is a frame MetalDuck built.

// MARK: - Colour

enum Tone {
    static let base = dynamic(dark: (0.075, 0.086, 0.11), light: (0.885, 0.9, 0.925))
    static let glow = dynamic(dark: (0.3, 0.36, 0.47), light: (1, 1, 1))
    static let capture = dynamic(dark: (0.33, 0.58, 1), light: (0.07, 0.38, 0.88))
    static let built = dynamic(dark: (1, 0.56, 0.3), light: (0.8, 0.31, 0.04))
    static let good = dynamic(dark: (0.45, 0.86, 0.56), light: (0.07, 0.46, 0.2))
    static let warning = dynamic(dark: (1, 0.76, 0.35), light: (0.62, 0.38, 0))
    static let problem = dynamic(dark: (1, 0.56, 0.52), light: (0.76, 0.13, 0.1))
    /// Fills under white text, so they stay the same in both appearances.
    static let accentFill = Color(red: 0.24, green: 0.55, blue: 1)
    static let builtFill = Color(red: 0.98, green: 0.48, blue: 0.2)
    static let stopFill = Color(red: 0.9, green: 0.25, blue: 0.25)

    static func text(_ strength: Double = 1) -> Color { Color.primary.opacity(strength) }

    /// Lightens on dark, darkens on light.
    static func veil(_ dark: Double, _ light: Double) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.isDark ? .white.withAlphaComponent(dark) : .black.withAlphaComponent(light)
        })
    }

    /// The groove a segmented control or a well sits in.
    static let well = Color(nsColor: NSColor(name: nil) { appearance in
        .black.withAlphaComponent(appearance.isDark ? 0.24 : 0.07)
    })

    private static func dynamic(dark: (Double, Double, Double), light: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

struct PanelBackdrop: View {
    var body: some View {
        ZStack {
            Tone.base
            RadialGradient(colors: [Tone.glow.opacity(0.42), .clear], center: .topLeading, startRadius: 0, endRadius: 1000)
        }
    }
}

// MARK: - Glass

/// Light on the edge of a pane, from the top left.
struct GlassRim<S: InsettableShape>: ViewModifier {
    let shape: S
    var strength = 1.0
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let k = scheme == .dark ? strength : strength * 2.1
        content.overlay(
            shape.strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(min(0.42 * k, 1)), location: 0),
                        .init(color: .white.opacity(0.09 * k), location: 0.35),
                        .init(color: .white.opacity(0.04 * k), location: 0.7),
                        .init(color: .white.opacity(0.26 * k), location: 1)
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        )
    }
}

/// Liquid Glass on macOS 26 and later; a lit, translucent fill before that.
struct LiquidGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color?
    var interactive = true

    #if DEBUG
    /// Debug builds only: `METALDUCK_OLD_GLASS=1` shows what macOS 15 shows.
    private let usesFallback = ProcessInfo.processInfo.environment["METALDUCK_OLD_GLASS"] != nil
    #else
    private let usesFallback = false
    #endif

    init(shape: S, tint: Color? = nil, interactive: Bool = true) {
        self.shape = shape
        self.tint = tint
        self.interactive = interactive
    }

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !usesFallback {
            content.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            content
                .background(
                    LinearGradient(
                        colors: tint.map { [$0, $0.opacity(0.88)] } ?? [Tone.veil(0.2, 0.02), Tone.veil(0.1, 0.05)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    in: shape
                )
                .modifier(GlassRim(shape: shape, strength: 0.8))
        }
    }
}

extension View {
    func panel(_ radius: CGFloat = 22) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(PanelFill(shape: shape)).modifier(GlassRim(shape: shape, strength: 0.75))
    }

    func liquid<S: InsettableShape>(_ shape: S, tint: Color? = nil, interactive: Bool = true) -> some View {
        modifier(LiquidGlass(shape: shape, tint: tint, interactive: interactive))
    }
}

private struct PanelFill<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var isOpaque

    var body: some View {
        let dark = scheme == .dark
        shape.fill(LinearGradient(
            colors: [.white.opacity(dark ? 0.085 : 0.62), .white.opacity(dark ? 0.03 : 0.38)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        ))
        .background(shape.fill(Tone.base.opacity(isOpaque ? 1 : 0)))
        .shadow(color: .black.opacity(dark ? 0 : 0.07), radius: 10, y: 4)
    }
}

// MARK: - Motion

@MainActor
enum PanelMotion {
    /// System Settings › Accessibility › Reduce motion.
    static var isStill: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

/// A press that gives a little and springs back.
struct SpringyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !PanelMotion.isStill ? 0.92 : 1)
            .animation(.spring(duration: 0.3, bounce: 0.5), value: configuration.isPressed)
    }
}

/// The parts of a page arrive one after another from just below. No blur: over glass it cost
/// several frames per page. Pages are built when they open: keeping them all alive was measured
/// slower, on every frame of the animation instead of once before it.
private struct Reveal: ViewModifier {
    let index: Int
    @State private var shown = PanelMotion.isStill

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : 0.92, anchor: .top)
            .offset(y: shown ? 0 : 34)
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(duration: 0.55, bounce: 0.22).delay(0.06 + Double(index) * 0.06)) { shown = true }
            }
    }
}

private struct Leaving: ViewModifier {
    let gone: Bool
    func body(content: Content) -> some View {
        content.opacity(gone ? 0 : 1).scaleEffect(gone ? 0.97 : 1, anchor: .top)
    }
}

extension View {
    func reveal(_ index: Int) -> some View { modifier(Reveal(index: index)) }
}

extension AnyTransition {
    @MainActor static var page: AnyTransition {
        .asymmetric(
            insertion: .identity,
            removal: PanelMotion.isStill
                ? .opacity
                : .modifier(active: Leaving(gone: true), identity: Leaving(gone: false)).animation(.easeIn(duration: 0.14))
        )
    }
}

/// Runs a value from 0 to 1 once, for charts that fill in as they appear.
struct FillIn<Content: View>: View {
    var delay = 0.0
    var duration = 0.8
    @ViewBuilder let content: (Double) -> Content
    @State private var progress = PanelMotion.isStill ? 1.0 : 0.0

    var body: some View {
        content(progress).onAppear {
            guard progress < 1 else { return }
            withAnimation(.smooth(duration: duration).delay(delay)) { progress = 1 }
        }
    }
}

// MARK: - Icons that move

/// An icon that moves the way the thing it stands for does, on hover and on a click.
struct LiveIcon: View {
    let symbol: String
    var size: CGFloat = 15
    var weight: Font.Weight = .medium
    let hover: Bool
    let clicks: Int
    var isOn = false

    @State private var angle = 0.0
    @State private var push = CGSize.zero
    @State private var drawn = 1.0

    static let pulse = "waveform.path.ecg"

    var body: some View {
        icon
            .font(.system(size: size, weight: weight))
            .rotationEffect(.degrees(angle))
            .offset(push)
            .onChange(of: hover) { _, inside in if !PanelMotion.isStill { hoverMoved(inside) } }
            .onChange(of: clicks) { if !PanelMotion.isStill { clicked() } }
    }

    @ViewBuilder private var icon: some View {
        switch symbol {
        case Self.pulse:
            PulseLine().trim(from: 0, to: drawn)
                .stroke(style: .init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .frame(width: size + 5, height: size + 1)
        case "book":
            Image(systemName: hover || isOn ? "book" : "book.closed")
                .contentTransition(.symbolEffect(.replace.downUp))
                .animation(.spring(duration: 0.4, bounce: 0.3), value: hover || isOn)
        case "folder":
            Image(systemName: hover ? "folder.fill" : "folder")
                .contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, value: clicks)
        case "trash":
            Image(systemName: symbol).symbolEffect(.wiggle, value: clicks + (hover ? 1 : 0))
        default:
            Image(systemName: symbol).contentTransition(.symbolEffect(.replace.downUp))
        }
    }

    private func hoverMoved(_ inside: Bool) {
        switch symbol {
        case "gearshape": withAnimation(.spring(duration: 0.7, bounce: 0.35)) { angle += inside ? 60 : -60 }
        case "plus": withAnimation(.spring(duration: 0.45, bounce: 0.45)) { angle = inside ? 90 : 0 }
        case "arrow.clockwise": withAnimation(.spring(duration: 0.4, bounce: 0.4)) { angle += inside ? 35 : -35 }
        case "chevron.left": withAnimation(.spring(duration: 0.35, bounce: 0.5)) { push = CGSize(width: inside ? -3 : 0, height: 0) }
        case "arrow.up.forward": withAnimation(.spring(duration: 0.35, bounce: 0.5)) { push = inside ? CGSize(width: 2, height: -2) : .zero }
        case Self.pulse where inside: redraw()
        default: break
        }
    }

    private func clicked() {
        switch symbol {
        case "gearshape": withAnimation(.spring(duration: 0.9, bounce: 0.25)) { angle += 120 }
        case "arrow.clockwise": withAnimation(.spring(duration: 0.8, bounce: 0.2)) { angle += 360 }
        case Self.pulse: redraw()
        default: break
        }
    }

    private func redraw() {
        drawn = 0
        withAnimation(.easeInOut(duration: 0.65)) { drawn = 1 }
    }
}

private struct PulseLine: Shape {
    func path(in rect: CGRect) -> Path {
        let points: [(Double, Double)] = [(0, 0.55), (0.24, 0.55), (0.34, 0.3), (0.48, 0.98), (0.62, 0.02), (0.74, 0.7), (0.8, 0.55), (1, 0.55)]
        var path = Path()
        path.addLines(points.map { CGPoint(x: rect.minX + rect.width * $0.0, y: rect.minY + rect.height * $0.1) })
        return path
    }
}

// MARK: - Controls

struct RoundButton: View {
    let symbol: String
    let label: String
    var isOn = false
    var diameter: CGFloat = 38
    let action: () -> Void
    @State private var hover = false
    @State private var clicks = 0

    var body: some View {
        Button {
            clicks += 1
            action()
        } label: {
            LiveIcon(symbol: symbol, size: diameter * 0.4, hover: hover, clicks: clicks, isOn: isOn)
                .foregroundStyle(isOn ? .white : Tone.text(hover ? 1 : 0.85))
                .frame(width: diameter, height: diameter)
                .background {
                    if isOn { Circle().fill(Tone.accentFill.opacity(0.85)).transition(.scale(scale: 0.4).combined(with: .opacity)) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(SpringyButtonStyle())
        .liquid(Circle())
        .scaleEffect(hover && !PanelMotion.isStill ? 1.07 : 1)
        .animation(.spring(duration: 0.35, bounce: 0.45), value: hover)
        .onHover { hover = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A text button, with a live icon before or after the words.
struct PillButton: View {
    let title: String
    var symbol: String?
    var symbolTrails = false
    let action: () -> Void
    @State private var hover = false
    @State private var clicks = 0

    var body: some View {
        Button {
            clicks += 1
            action()
        } label: {
            HStack(spacing: 7) {
                if let symbol, !symbolTrails { LiveIcon(symbol: symbol, size: 12, weight: .bold, hover: hover, clicks: clicks) }
                Text(title).font(.system(size: 13, weight: .medium)).contentTransition(.opacity)
                if let symbol, symbolTrails { LiveIcon(symbol: symbol, size: 11, weight: .bold, hover: hover, clicks: clicks) }
            }
            .padding(.horizontal, 14).frame(height: 32).contentShape(Capsule())
        }
        .buttonStyle(SpringyButtonStyle())
        .liquid(Capsule())
        .fixedSize()
        .onHover { hover = $0 }
    }
}

struct Segmented<Value: Hashable>: View {
    struct Tint {
        var fill: Color
        var text: Color = .white
        static var accent: Tint { Tint(fill: Tone.accentFill.opacity(0.88)) }
        static var built: Tint { Tint(fill: Tone.builtFill.opacity(0.88)) }
        static var plain: Tint { Tint(fill: Tone.veil(0.2, 0.1), text: .primary) }
    }

    let items: [(value: Value, title: String)]
    let selection: Value
    var isLarge = false
    var tint = Tint.accent
    var menu: ((Value) -> AnyView)?
    let select: (Value) -> Void
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.value) { item in
                let isOn = item.value == selection
                Button { choose(item.value) } label: {
                    Text(item.title)
                        .font(.system(size: isLarge ? 17 : 12.5, weight: isOn ? .semibold : .medium)).monospacedDigit()
                        .foregroundStyle(isOn ? tint.text : Tone.text(0.75))
                        .lineLimit(1).fixedSize()
                        .frame(maxWidth: .infinity).frame(height: isLarge ? 42 : 28)
                        .padding(.horizontal, isLarge ? 4 : 9)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .background {
                    if isOn {
                        Capsule().fill(.clear).liquid(Capsule(), tint: tint.fill, interactive: false)
                            .matchedGeometryEffect(id: "pill", in: pill)
                    }
                }
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .contextMenu { if let menu { menu(item.value) } }
            }
        }
        .padding(3)
        .background(Tone.well, in: Capsule())
        .modifier(GlassRim(shape: Capsule(), strength: 0.35))
    }

    private func choose(_ value: Value) {
        guard value != selection else { return }
        withAnimation(PanelMotion.isStill ? nil : .spring(duration: 0.35, bounce: 0.25)) { select(value) }
    }
}

struct SettingLine<Control: View>: View {
    let title: String
    var help = ""
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 13)).foregroundStyle(Tone.text(0.9)).fixedSize()
            Spacer(minLength: 0)
            control
        }
        .frame(minHeight: 34)
        .contentShape(Rectangle())
        .help(help)
    }
}

struct SettingSlider: View {
    let title: String
    var help = ""
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step = 0.01
    let text: String
    var isEnabled = true

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title).font(.system(size: 13)).foregroundStyle(Tone.text(0.9))
                Spacer()
                Text(text).font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(Tone.text(0.75))
            }
            // Rounded here: a `step` on the slider itself draws tick marks.
            Slider(value: Binding(get: { value }, set: { new in
                let rounded = (new / step).rounded() * step
                if abs(rounded - value) > step / 100 { value = rounded }
            }), in: range)
            .tint(Tone.accentFill).controlSize(.small)
            .accessibilityLabel(title).accessibilityValue(text)
        }
        .frame(minHeight: 44)
        .opacity(isEnabled ? 1 : 0.4)
        .disabled(!isEnabled)
        .help(help)
    }
}

struct SettingToggle: View {
    let label: String
    @Binding var isOn: Bool
    var body: some View {
        Toggle(label, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Tone.accentFill)
    }
}

/// A pop-up menu on glass.
struct GlassMenu: View {
    let label: String
    let titles: [String]
    let selection: Int?
    var placeholder = "None"
    var fillsWidth = false
    let select: (Int) -> Void

    var body: some View {
        Menu {
            Picker(label, selection: Binding(get: { selection ?? -1 }, set: { select($0) })) {
                ForEach(Array(titles.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 7) {
                Text(current).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if fillsWidth { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).opacity(0.6)
            }
            .padding(.horizontal, 13).frame(height: fillsWidth ? 34 : 28).contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .liquid(Capsule())
        .fixedSize(horizontal: !fillsWidth, vertical: true)
        .accessibilityLabel(label).accessibilityValue(current)
        .help(current)
    }

    private var current: String {
        guard let selection, titles.indices.contains(selection) else { return placeholder }
        return titles[selection]
    }
}
