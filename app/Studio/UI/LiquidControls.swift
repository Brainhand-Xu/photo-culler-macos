import Cocoa
import Observation
import SwiftUI

// MARK: - Elastic Liquid Glass Button Styles

enum StudioElastic {
    static var press: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .linear(duration: 0)
            : .interpolatingSpring(mass: 1, stiffness: 520, damping: 2 * 520.0.squareRoot() * 0.48)
    }
    static let pressedScale = CGSize(width: 0.975, height: 0.94)
}

/// Standalone convex interactive Liquid Glass button (real refraction + specular rim + elastic bounce).
struct StudioGlassButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var height: CGFloat = 36
    var horizontalPadding: CGFloat = 13
    var verticalPadding: CGFloat = 0
    var circle: Bool = false
    var fullWidth: Bool = false
    var alignment: Alignment = .center
    /// Use crystal optical Liquid Glass (`Glass.clear`) for floating controls directly over photography.
    var overMedia: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            tint: tint,
            height: height,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            circle: circle,
            fullWidth: fullWidth,
            alignment: alignment,
            overMedia: overMedia
        )
    }

    private struct BodyView: View {
        let configuration: ButtonStyle.Configuration
        let tint: Color?
        let height: CGFloat
        let horizontalPadding: CGFloat
        let verticalPadding: CGFloat
        let circle: Bool
        let fullWidth: Bool
        let alignment: Alignment
        let overMedia: Bool
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let baseGlass: Glass = {
                if let tint {
                    return Glass.clear.tint(tint).interactive()
                }
                if overMedia {
                    let veil = colorScheme == .dark
                        ? Color.black.opacity(0.20)
                        : Color.white.opacity(0.16)
                    return Glass.clear.tint(veil).interactive()
                }
                return Glass.regular.interactive()
            }()

            if circle {
                glassButton(configuration.label.frame(width: height, height: height),
                            glass: baseGlass, shape: Circle())
            } else {
                glassButton(
                    configuration.label
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding)
                        .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height, alignment: alignment),
                    glass: baseGlass,
                    shape: Capsule()
                )
            }
        }

        private func glassButton<Label: View, Outline: InsettableShape>(
            _ label: Label, glass: Glass, shape: Outline
        ) -> some View {
            let isDark = colorScheme == .dark
            let isLarge = height >= 54

            return label
                .contentShape(shape)
                .glassEffect(glass, in: shape)
                .shadow(color: overMedia ? .clear : .black.opacity(isDark ? 0.22 : (isLarge ? 0.065 : 0.06)),
                        radius: isLarge ? 8 : 5, y: isLarge ? 3 : 2)
                .overlay {
                    if !overMedia {
                        shape.strokeBorder(
                            LinearGradient(colors: [.white.opacity(isDark ? 0.26 : 0.68), .white.opacity(0.05)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 0.6
                        )
                        .allowsHitTesting(false)
                    }
                }
                .opacity(isEnabled ? 1 : 0.44)
                .scaleEffect(x: configuration.isPressed ? StudioElastic.pressedScale.width : 1,
                             y: configuration.isPressed ? StudioElastic.pressedScale.height : 1)
                .animation(StudioElastic.press, value: configuration.isPressed)
        }
    }
}

/// Lightweight capsule for repeated date buttons on scrollable surfaces.
struct StudioSurfaceCapsuleButtonStyle: ButtonStyle {
    var isSelected = false
    var height: CGFloat
    var horizontalPadding: CGFloat
    var fullWidth = false
    var alignment: Alignment = .center

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            isSelected: isSelected,
            height: height,
            horizontalPadding: horizontalPadding,
            fullWidth: fullWidth,
            alignment: alignment
        )
    }

    private struct BodyView: View {
        let configuration: ButtonStyle.Configuration
        let isSelected: Bool
        let height: CGFloat
        let horizontalPadding: CGFloat
        let fullWidth: Bool
        let alignment: Alignment
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let isDark = colorScheme == .dark
            let fill = isSelected ? StudioColors.filed.opacity(isDark ? 0.24 : 0.16) : StudioColors.surfaceElevated
            let stroke = isSelected ? StudioColors.filed.opacity(isDark ? 0.40 : 0.28) : StudioColors.subtleStroke

            configuration.label
                .padding(.horizontal, horizontalPadding)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height, alignment: alignment)
                .background(Capsule().fill(fill))
                .overlay {
                    Capsule().strokeBorder(stroke, lineWidth: 0.6)
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.44)
                .scaleEffect(x: configuration.isPressed ? StudioElastic.pressedScale.width : 1,
                             y: configuration.isPressed ? StudioElastic.pressedScale.height : 1)
                .animation(StudioElastic.press, value: configuration.isPressed)
        }
    }
}

// MARK: - Unified Rounded Capsule Button System

enum StudioPillRole {
    /// Interactive Liquid Glass capsule directly on canvas (exact Image 2/3 silhouette & sheen).
    case glass
    /// Luminous non-nested capsule inside glass containers, cards, or native sheets (never glass-on-glass).
    case secondary
    /// Soft semantic-tinted capsule for secondary accented actions.
    case tinted(Color)
    /// High-emphasis primary / destructive CTA capsule.
    case prominent(Color)
    /// Low-profile capsule for inline utility triggers ("管理", "忽略", "取消 (Esc)").
    case subtle
}

enum StudioPillSize {
    case mini
    case small
    case regular
    case large

    var height: CGFloat {
        switch self {
        case .mini: return 24
        case .small: return 29
        case .regular: return 34
        case .large: return 38
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .mini: return 10
        case .small: return 13
        case .regular: return 16
        case .large: return 19
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .mini: return 11
        case .small: return 11.5
        case .regular: return 12.5
        case .large: return 13
        }
    }
}

/// Universal rounded-capsule button style replacing system bordered/plain buttons app-wide.
struct StudioPillButtonStyle: ButtonStyle {
    var role: StudioPillRole = .secondary
    var size: StudioPillSize = .regular
    /// Set true when a prominent CTA sits directly on the canvas so it uses interactive Liquid Glass.
    var useGlassProminent: Bool = false
    var fullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            role: role,
            size: size,
            useGlassProminent: useGlassProminent,
            fullWidth: fullWidth
        )
    }

    private struct BodyView: View {
        let configuration: ButtonStyle.Configuration
        let role: StudioPillRole
        let size: StudioPillSize
        let useGlassProminent: Bool
        let fullWidth: Bool
        @State private var hovered = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let isDark = colorScheme == .dark
            let base = configuration.label
                .font(.system(size: size.fontSize, weight: labelWeight))
                .lineLimit(1)
                .padding(.horizontal, size.horizontalPadding)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: size.height)
                .contentShape(Capsule())

            styledBody(base, isDark: isDark)
                .opacity(isEnabled ? 1 : 0.42)
                .scaleEffect(x: configuration.isPressed ? StudioElastic.pressedScale.width : 1,
                             y: configuration.isPressed ? StudioElastic.pressedScale.height : 1)
                .animation(StudioElastic.press, value: configuration.isPressed)
                .animation(.easeOut(duration: 0.13), value: hovered)
                .onHover { hovered = isEnabled && $0 }
        }

        private var labelWeight: Font.Weight {
            switch role {
            case .prominent: return .semibold
            case .tinted: return .semibold
            case .glass, .secondary: return .medium
            case .subtle: return .medium
            }
        }

        @ViewBuilder
        private func styledBody<Content: View>(_ content: Content, isDark: Bool) -> some View {
            switch role {
            case .glass:
                content
                    .foregroundStyle(Color.primary.opacity(isDark ? 0.94 : 0.88))
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .shadow(color: .black.opacity(isDark ? 0.22 : 0.06), radius: 5, y: 2)
                    .overlay {
                        Capsule().strokeBorder(
                            LinearGradient(colors: [.white.opacity(isDark ? 0.26 : 0.66), .white.opacity(0.05)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 0.6
                        )
                        .allowsHitTesting(false)
                    }

            case .secondary:
                let fill = isDark
                    ? Color.white.opacity(configuration.isPressed ? 0.19 : (hovered ? 0.15 : 0.10))
                    : Color.white.opacity(configuration.isPressed ? 0.98 : (hovered ? 0.98 : 0.88))
                let border = isDark
                    ? Color.white.opacity(hovered ? 0.22 : 0.14)
                    : Color.black.opacity(hovered ? 0.12 : 0.085)
                let capsule = content
                    .foregroundStyle(Color.primary.opacity(isDark ? 0.94 : 0.88))
                    .background(Capsule().fill(fill))
                    .overlay {
                        Capsule().strokeBorder(border, lineWidth: 0.6)
                            .allowsHitTesting(false)
                    }
                switch size {
                case .mini, .small:
                    capsule
                case .regular, .large:
                    capsule.shadow(color: .black.opacity(isDark ? 0.20 : 0.055), radius: 4, y: 1.5)
                }

            case .tinted(let tint):
                let fillOpacity: Double = isDark
                    ? (configuration.isPressed ? 0.30 : (hovered ? 0.25 : 0.18))
                    : (configuration.isPressed ? 0.22 : (hovered ? 0.17 : 0.11))
                content
                    .foregroundStyle(tint)
                    .background(Capsule().fill(tint.opacity(fillOpacity)))
                    .overlay {
                        Capsule().strokeBorder(tint.opacity(isDark ? 0.38 : 0.28), lineWidth: 0.6)
                            .allowsHitTesting(false)
                    }

            case .prominent(let tint):
                if useGlassProminent {
                    content
                        .foregroundStyle(.white)
                        .glassEffect(Glass.clear.tint(tint).interactive(), in: Capsule())
                        .shadow(color: tint.opacity(isDark ? 0.34 : 0.22), radius: 6, y: 2)
                        .overlay {
                            Capsule().strokeBorder(
                                LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.08)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: 0.6
                            )
                            .allowsHitTesting(false)
                        }
                } else {
                    content
                        .foregroundStyle(.white)
                        .background(Capsule().fill(tint.opacity(hovered ? 1.0 : 0.94)))
                        .overlay {
                            Capsule().strokeBorder(
                                LinearGradient(colors: [.white.opacity(isDark ? 0.28 : 0.38), .white.opacity(0.06)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: 0.6
                            )
                            .allowsHitTesting(false)
                        }
                        .shadow(color: tint.opacity(isDark ? 0.32 : 0.20), radius: 5, y: 2)
                }

            case .subtle:
                let fillOpacity: Double = isDark
                    ? (configuration.isPressed ? 0.17 : (hovered ? 0.13 : 0.07))
                    : (configuration.isPressed ? 0.11 : (hovered ? 0.08 : 0.045))
                content
                    .foregroundStyle(hovered ? Color.primary : Color.secondary)
                    .background(Capsule().fill(Color.primary.opacity(fillOpacity)))
                    .overlay {
                        Capsule().strokeBorder(Color.primary.opacity(isDark ? 0.12 : 0.07), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
            }
        }
    }
}

/// Circular elastic icon button for compact utility actions (close, collapse, clear, toolbar icons).
struct StudioCircleIconButtonStyle: ButtonStyle {
    var diameter: CGFloat = 24
    var active: Bool = false
    var tint: Color = StudioColors.filed
    var showRestSurface: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, diameter: diameter, active: active, tint: tint, showRestSurface: showRestSurface)
    }

    private struct BodyView: View {
        let configuration: ButtonStyle.Configuration
        let diameter: CGFloat
        let active: Bool
        let tint: Color
        let showRestSurface: Bool
        @State private var hovered = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let isDark = colorScheme == .dark
            let fill: Color = {
                if active { return tint.opacity(isDark ? 0.24 : 0.16) }
                if configuration.isPressed { return Color.primary.opacity(isDark ? 0.16 : 0.11) }
                if hovered { return Color.primary.opacity(isDark ? 0.12 : 0.075) }
                return showRestSurface ? Color.primary.opacity(isDark ? 0.075 : 0.045) : .clear
            }()
            let stroke: Color = {
                if active { return tint.opacity(0.32) }
                if hovered || showRestSurface { return Color.primary.opacity(isDark ? 0.12 : 0.07) }
                return .clear
            }()

            configuration.label
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(fill))
                .overlay(Circle().strokeBorder(stroke, lineWidth: 0.5).allowsHitTesting(false))
                .contentShape(Circle())
                .opacity(isEnabled ? 1 : 0.36)
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .animation(StudioElastic.press, value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: hovered)
                .onHover { hovered = isEnabled && $0 }
        }
    }
}

/// Luminous capsule row button inside a Liquid Glass MorphPanel (no nested glass; adaptive for Light & Dark).
struct MorphMenuRowStyle: ButtonStyle {
    var selected: Bool = false
    var padding = EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 14)

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, selected: selected, padding: padding)
    }

    private struct RowBody: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        let padding: EdgeInsets
        @State private var hover = false
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let isDark = colorScheme == .dark
            let baseOpacity: Double = isDark
                ? (selected ? 0.19 : 0.085)
                : (selected ? 0.92 : 0.62)
            let hoverBoost: Double = isDark ? 0.08 : 0.26
            let strokeColor: Color = isDark
                ? Color.white.opacity(selected ? 0.24 : 0.13)
                : Color.black.opacity(selected ? 0.11 : 0.07)

            configuration.label
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Capsule().fill(Color.white.opacity(hover ? min(1, baseOpacity + hoverBoost) : baseOpacity)))
                .overlay(Capsule().strokeBorder(strokeColor, lineWidth: 0.6).allowsHitTesting(false))
                .shadow(color: .black.opacity(isDark ? 0.16 : (selected || hover ? 0.06 : 0.03)),
                        radius: selected || hover ? 5 : 3, y: 1.5)
                .contentShape(Capsule())
                .scaleEffect(x: configuration.isPressed ? StudioElastic.pressedScale.width : 1,
                             y: configuration.isPressed ? StudioElastic.pressedScale.height : 1)
                .animation(StudioElastic.press, value: configuration.isPressed)
                .animation(.easeOut(duration: 0.14), value: hover)
                .onHover { hover = $0 }
        }
    }
}

/// Rounded capsule option row inside a floating Liquid Glass sidebar or inspector (no nested glass).
struct EditorialRowButtonStyle: ButtonStyle {
    var active: Bool = false
    var tint: Color = StudioColors.filed
    /// Keep true for primary clickable options (destination slots, archive cleanup) so their pill silhouette is always clear.
    var showRestSurface: Bool = true
    var padding = EdgeInsets(top: 8, leading: 11, bottom: 8, trailing: 13)

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            active: active,
            tint: tint,
            showRestSurface: showRestSurface,
            padding: padding
        )
    }

    private struct BodyView: View {
        let configuration: ButtonStyle.Configuration
        let active: Bool
        let tint: Color
        let showRestSurface: Bool
        let padding: EdgeInsets
        @State private var hover = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let isDark = colorScheme == .dark
            let bg: Color = {
                if active {
                    return tint.opacity(isDark ? (hover ? 0.28 : 0.21) : (hover ? 0.18 : 0.12))
                }
                if configuration.isPressed {
                    return isDark ? Color.white.opacity(0.15) : Color.white.opacity(0.95)
                }
                if hover {
                    return isDark ? Color.white.opacity(0.11) : Color.white.opacity(0.86)
                }
                if showRestSurface {
                    return isDark ? Color.white.opacity(0.06) : Color.white.opacity(0.58)
                }
                return .clear
            }()
            let stroke: Color = {
                if active {
                    return tint.opacity(isDark ? 0.42 : 0.30)
                }
                if hover {
                    return isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.10)
                }
                if showRestSurface {
                    return isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.065)
                }
                return .clear
            }()

            configuration.label
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Capsule().fill(bg))
                .overlay(Capsule().strokeBorder(stroke, lineWidth: 0.6).allowsHitTesting(false))
                .shadow(
                    color: (showRestSurface || active || hover)
                        ? .black.opacity(isDark ? 0.14 : (hover || active ? 0.05 : 0.025))
                        : .clear,
                    radius: hover || active ? 4 : 2.5,
                    y: 1
                )
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect(x: configuration.isPressed ? StudioElastic.pressedScale.width : 1,
                             y: configuration.isPressed ? StudioElastic.pressedScale.height : 1)
                .animation(StudioElastic.press, value: configuration.isPressed)
                .animation(.easeOut(duration: 0.13), value: hover)
                .onHover { hover = isEnabled && $0 }
        }
    }
}

/// Capsule-shaped icon+text segmented control for settings & sheets (matches StudioSegmentedPicker pill rhythm).
struct StudioCapsuleOptionPicker<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        let symbol: String?
        var id: Value { value }
    }

    var options: [Option]
    @Binding var selection: Value
    @Namespace private var pillNS
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        HStack(spacing: 3) {
            ForEach(options) { opt in
                let selected = opt.value == selection
                Button {
                    withAnimation(.snappy(duration: 0.24, extraBounce: 0.08)) {
                        selection = opt.value
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let sym = opt.symbol {
                            Image(systemName: sym)
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text(opt.title)
                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    }
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background {
                        if selected {
                            Capsule()
                                .fill(StudioColors.surfaceElevated)
                                .overlay(Capsule().strokeBorder(StudioColors.subtleStroke, lineWidth: 0.5))
                                .shadow(color: .black.opacity(isDark ? 0.24 : 0.08), radius: 3, y: 1)
                                .matchedGeometryEffect(id: "capsuleOptThumb", in: pillNS)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(isDark ? 0.08 : 0.055)))
        .overlay(Capsule().strokeBorder(StudioColors.subtleStroke, lineWidth: 0.6).allowsHitTesting(false))
    }
}

/// Clean rounded-capsule text input matching the app-wide pill button aesthetic.
struct StudioCapsuleTextField: View {
    var placeholder: String
    @Binding var text: String
    var icon: String? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        HStack(spacing: 7) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Capsule().fill(isDark ? Color.white.opacity(0.07) : Color.white.opacity(0.88)))
        .overlay(
            Capsule().strokeBorder(
                isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                lineWidth: 0.7
            )
            .allowsHitTesting(false)
        )
    }
}

// MARK: - Classic segmented controls

struct StudioSegmentItem: Identifiable, Equatable {
    var id: String
    var title: String
    var badge: String = ""
    var alert: Bool = false
    var tip: String = ""
}

struct StudioSegmentedPicker: View {
    var title: String
    var items: [StudioSegmentItem]
    var selection: String
    var size: ControlSize = .regular
    var insideGlassPanel = false
    var onChange: (String) -> Void

    @Namespace private var track
    @State private var frames: [String: CGRect] = [:]
    // Hold engine via @State rather than @StateObject so 120Hz trajectory bumps and
    // drag updates drive Core Animation directly without invalidating SwiftUI labels.
    @State private var engine = SegmentEngine()
    @State private var hotIndex: Int? = nil
    @GestureState private var pressing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var height: CGFloat { size == .small ? 25 : 28 }
    private var selectedIndex: Int { items.firstIndex { $0.id == selection } ?? 0 }
    private var cells: [CGRect] { items.compactMap { frames[$0.id] } }

    var body: some View {
        let active = hotIndex.flatMap { items.indices.contains($0) ? items[$0].id : nil } ?? selection
        HStack(spacing: 0) {
            ForEach(items) { item in
                Button {
                    if item.id != selection { onChange(item.id) }
                } label: {
                    HStack(spacing: 5) {
                        Text(item.title)
                        if !item.badge.isEmpty {
                            StudioBadge(text: item.badge, tint: item.alert ? StudioColors.danger : nil)
                        }
                    }
                    .font(.system(size: size == .large ? 12.5 : (size == .small ? 11 : 11.5), weight: .semibold))
                    .foregroundStyle(item.id == active ? Color.primary : Color.secondary)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: active)
                    .padding(.horizontal, size == .large ? 12 : (size == .small ? 8 : 10))
                    .frame(height: height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.tip)
                .accessibilityAddTraits(item.id == selection ? .isSelected : [])
                .onGeometryChange(for: CGRect.self) {
                    let r = $0.frame(in: .named(track))
                    return CGRect(x: r.minX, y: 0, width: r.width, height: 0)
                } action: { frames[item.id] = $0 }
                .onDisappear { frames.removeValue(forKey: item.id) }
            }
        }
        .padding(3)
        .background {
            SegmentBackdrop(engine: engine, embedded: insideGlassPanel)
                .allowsHitTesting(false)
                .transaction { $0.animation = nil }
        }
        .fixedSize()
        .coordinateSpace(name: track)
        .contentShape(Capsule())
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(track))
                .updating($pressing) { _, state, _ in state = true }
                .onChanged { value in
                    engine.pointer(value.location.x, time: value.time.timeIntervalSinceReferenceDate, disabled: { _ in false })
                }
                .onEnded { value in
                    engine.release(value.location.x, time: value.time.timeIntervalSinceReferenceDate,
                                   disabled: { !items.indices.contains($0) }) { onChange(items[$0].id) }
                }
        )
        .onReceive(engine.$hot.removeDuplicates()) { hotIndex = $0 }
        .onChange(of: cells, initial: true) { _, rects in
            guard rects.count == items.count, let last = rects.last else { return }
            if !engine.visible { engine.selected = selectedIndex }
            engine.layout(rects, width: last.maxX + 3)
        }
        .onChange(of: selectedIndex) { engine.select(selectedIndex) }
        .onChange(of: reduceMotion, initial: true) {
            engine.setReduceMotion(reduceMotion)
        }
        .onChange(of: pressing) { if !pressing { engine.cancel() } }
        .onDisappear { engine.cancel() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

// MARK: - Original In-Place Morphing Top Menu System (MorphPanel)

@MainActor
@Observable
final class TopMorphPopoverState {
    enum Kind { case none, source, disk }

    private(set) var open: Kind = .none
    private(set) var expanded = false
    var sourceFrame = CGRect(x: 90, y: 9, width: 210, height: 36)
    var diskFrame = CGRect(x: 980, y: 9, width: 100, height: 36)
    private var token = 0

    static let openSpring = Animation.interpolatingSpring(mass: 1, stiffness: 29 * 29, damping: 2 * 0.88 * 29)
    static let closeSpring = Animation.interpolatingSpring(mass: 1, stiffness: 34 * 34, damping: 2 * 0.97 * 34)

    func toggle(_ kind: Kind) {
        if open == kind && expanded {
            hide()
        } else {
            show(kind)
        }
    }

    func show(_ kind: Kind) {
        guard kind != .none else { hide(); return }
        token &+= 1
        if open != .none && open != kind { expanded = false }
        open = kind
        let mine = token
        DispatchQueue.main.async { [weak self] in
            guard let self, self.token == mine else { return }
            withAnimation(Self.openSpring) { self.expanded = true }
        }
    }

    func hide() {
        guard open != .none else { return }
        token &+= 1
        let mine = token
        withAnimation(Self.closeSpring) { expanded = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.27) { [weak self] in
            guard let self, self.token == mine else { return }
            self.open = .none
        }
    }
}

/// Morphs directly from the trigger button's CGRect into a Liquid Glass sheet with the same corner radius (no speech-bubble arrow!).
struct StudioMorphPanel<Header: View, Content: View>: View {
    var from: CGRect
    var to: CGRect
    var windowSize: CGSize
    var expanded: Bool
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let gap: CGFloat = 6
        let full = CGRect(
            x: to.minX,
            y: from.minY,
            width: to.width,
            height: min(to.height, from.height + gap + contentHeight)
        )
        let r = expanded ? full : from
        // Keep the curve tangent to the trigger at either end of the morph.
        let shape = RoundedRectangle(cornerRadius: from.height / 2, style: .continuous)

        ZStack(alignment: .topLeading) {
            header
                .frame(width: from.width, height: from.height)
                .offset(x: from.minX - r.minX)

            content
                .frame(width: full.width)
                .frame(maxHeight: max(80, to.height - from.height - gap))
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                .offset(x: full.minX - r.minX, y: from.height + gap)
                .opacity(expanded ? 1 : 0)
                .allowsHitTesting(expanded)
        }
        .frame(width: r.width, height: r.height, alignment: .topLeading)
        .clipShape(shape)
        .glassEffect(.regular, in: shape)
        .contentShape(shape)
        .offset(x: r.minX, y: r.minY)
        .frame(width: windowSize.width, height: windowSize.height, alignment: .topLeading)
    }
}
