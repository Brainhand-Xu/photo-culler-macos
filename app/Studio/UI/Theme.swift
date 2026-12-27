import Cocoa
import SwiftUI

// MARK: - Adaptive Semantic Palette (Light Gallery / Dark Darkroom)

enum StudioColors {
    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        })
    }

    static let canvas = dynamic(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark:  NSColor(srgbRed: 0.078, green: 0.078, blue: 0.086, alpha: 1)
    )

    static let stage = dynamic(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark:  NSColor(srgbRed: 0.078, green: 0.078, blue: 0.086, alpha: 1)
    )

    static let surface = dynamic(
        light: NSColor(srgbRed: 0.973, green: 0.973, blue: 0.978, alpha: 0.85),
        dark:  NSColor(srgbRed: 0.145, green: 0.145, blue: 0.158, alpha: 0.82)
    )

    static let surfaceElevated = dynamic(
        light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.96),
        dark:  NSColor(srgbRed: 0.185, green: 0.185, blue: 0.200, alpha: 0.94)
    )

    static let filed = dynamic(
        light: NSColor(srgbRed: 0.290, green: 0.576, blue: 0.420, alpha: 1),
        dark:  NSColor(srgbRed: 0.361, green: 0.663, blue: 0.494, alpha: 1)
    )

    static let partial = dynamic(
        light: NSColor(srgbRed: 0.431, green: 0.710, blue: 0.541, alpha: 1),
        dark:  NSColor(srgbRed: 0.455, green: 0.769, blue: 0.588, alpha: 1)
    )

    static let danger = dynamic(
        light: NSColor(srgbRed: 0.851, green: 0.392, blue: 0.353, alpha: 1),
        dark:  NSColor(srgbRed: 0.886, green: 0.431, blue: 0.392, alpha: 1)
    )

    static let amber = dynamic(
        light: NSColor(srgbRed: 0.831, green: 0.573, blue: 0.227, alpha: 1),
        dark:  NSColor(srgbRed: 0.886, green: 0.635, blue: 0.282, alpha: 1)
    )

    static let rawTint = dynamic(
        light: NSColor(srgbRed: 0.306, green: 0.435, blue: 0.373, alpha: 1),
        dark:  NSColor(srgbRed: 0.592, green: 0.796, blue: 0.706, alpha: 1)
    )

    static let jpgTint = dynamic(
        light: NSColor(srgbRed: 0.388, green: 0.388, blue: 0.400, alpha: 1),
        dark:  NSColor(srgbRed: 0.702, green: 0.718, blue: 0.753, alpha: 1)
    )

    static let bothTint = dynamic(
        light: NSColor(srgbRed: 0.290, green: 0.576, blue: 0.420, alpha: 1),
        dark:  NSColor(srgbRed: 0.553, green: 0.796, blue: 0.643, alpha: 1)
    )

    static let subtleStroke = dynamic(
        light: NSColor(white: 0, alpha: 0.075),
        dark:  NSColor(white: 1, alpha: 0.095)
    )

    static let hairline = dynamic(
        light: NSColor(white: 0, alpha: 0.07),
        dark:  NSColor(white: 1, alpha: 0.085)
    )
}

// MARK: - Shared UI Atoms

struct StudioKeycap: View {
    var text: String
    var prominent: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(prominent ? Color.white.opacity(0.94) : Color.primary.opacity(0.72))
            .padding(.horizontal, 6)
            .frame(minWidth: 19, minHeight: 18)
            .background(
                Capsule()
                    .fill(prominent ? Color.white.opacity(0.24) : Color.primary.opacity(0.08))
            )
            .overlay(
                Capsule()
                    .strokeBorder(prominent ? Color.white.opacity(0.36) : Color.primary.opacity(0.12), lineWidth: 0.5)
            )
    }
}

struct StudioBadge: View {
    var text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(minWidth: 18, minHeight: 17)
            .background(Capsule().fill((tint ?? Color.primary).opacity(tint == nil ? 0.09 : 0.16)))
            .foregroundStyle(tint ?? Color.secondary)
    }
}

struct FormatTag: View {
    @Environment(\.colorScheme) private var colorScheme
    var scope: String
    var word: String
    var ok: Bool = true
    /// Borderless editorial typography mode for clean grouped lists inside Liquid Glass wings.
    var minimal: Bool = false

    var body: some View {
        let color: Color = !ok ? StudioColors.danger
            : (scope == "raw" ? StudioColors.rawTint : (scope == "jpg" ? StudioColors.jpgTint : StudioColors.bothTint))
        if minimal {
            Text(word)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color.opacity(colorScheme == .dark ? 0.92 : 0.85))
                .fixedSize()
        } else {
            Text(word)
                .font(.system(size: 10, weight: .bold))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background {
                    Capsule().fill(color.opacity(colorScheme == .dark ? 0.22 : 0.13))
                }
                .overlay {
                    Capsule().strokeBorder(color.opacity(0.38), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .foregroundStyle(color)
        }
    }
}

/// Luminous capsule row button for popovers, pickers, timelines & native sheets (never glass-on-glass).
struct SubtleRowButtonStyle: ButtonStyle {
    var highlighted: Bool = false
    var tint: Color = StudioColors.filed
    var padding = EdgeInsets(top: 8, leading: 13, bottom: 8, trailing: 14)

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, highlighted: highlighted, tint: tint, padding: padding)
    }

    private struct BodyView: View {
        let configuration: ButtonStyle.Configuration
        let highlighted: Bool
        let tint: Color
        let padding: EdgeInsets
        @State private var hovered = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let isDark = colorScheme == .dark
            let fill: Color = {
                if highlighted {
                    return tint.opacity(isDark ? (hovered ? 0.26 : 0.20) : (hovered ? 0.16 : 0.11))
                }
                if isDark {
                    return Color.white.opacity(configuration.isPressed ? 0.15 : (hovered ? 0.12 : 0.065))
                }
                return Color.white.opacity(configuration.isPressed ? 0.96 : (hovered ? 0.92 : 0.72))
            }()
            let stroke: Color = {
                if highlighted {
                    return tint.opacity(isDark ? 0.45 : 0.34)
                }
                return isDark
                    ? Color.white.opacity(hovered ? 0.18 : 0.10)
                    : Color.black.opacity(hovered ? 0.11 : 0.075)
            }()

            configuration.label
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Capsule().fill(fill))
                .overlay(
                    Capsule().strokeBorder(stroke, lineWidth: highlighted ? 0.8 : 0.6)
                        .allowsHitTesting(false)
                )
                .shadow(
                    color: .black.opacity(isDark ? 0.14 : (hovered || highlighted ? 0.055 : 0.03)),
                    radius: hovered || highlighted ? 4 : 2.5,
                    y: 1
                )
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect(x: configuration.isPressed ? StudioElastic.pressedScale.width : 1,
                             y: configuration.isPressed ? StudioElastic.pressedScale.height : 1)
                .animation(StudioElastic.press, value: configuration.isPressed)
                .animation(.easeOut(duration: 0.13), value: hovered)
                .onHover { hovered = isEnabled && $0 }
        }
    }
}

// MARK: - Native Async Photo Renderer (HDR Stage + Fast Display P3 Thumbs)

struct StudioAsyncPhoto: View {
    @Environment(AppStore.self) private var store
    var itemId: String
    var rev: String
    var size: String = "thumb"
    var which: String = ""
    var contentMode: ContentMode = .fill
    var logEventId: String? = nil
    var logMemberId: String = ""
    var localPath: String? = nil
    var onLoaded: ((StudioDecodedImage) -> Void)? = nil

    @State private var image: StudioDecodedImage? = nil
    @State private var loadKey: String = ""

    private var requestKey: String {
        if let logEventId { return "log:\(logEventId):\(logMemberId):\(size)" }
        return "\(itemId):\(rev):\(size):\(which)"
    }

    private var dynamicRange: Image.DynamicRange {
        switch size {
        case "view", "full":
            return .high
        case "peek":
            return .constrainedHigh
        default:
            return .standard
        }
    }

    private var decodePriority: StudioDecodePriority {
        (size == "view" || size == "full") ? .activeView : .visibleThumb
    }

    /// Synchronous lower-tier fallback so rapid jumps or entering 1:1 zoom never flash blank gray.
    private var fallbackImage: (image: StudioDecodedImage, range: Image.DynamicRange)? {
        guard logEventId == nil, size == "view" || size == "full" else { return nil }
        if size == "full",
           let viewHit = StudioImageCache.shared.cached(forKey: "\(itemId):\(rev):view:\(which)", tier: "view") {
            return (viewHit, .high)
        }
        if let thumbHit = StudioImageCache.shared.cached(forKey: "\(itemId):\(rev):thumb:", tier: "thumb") {
            return (thumbHit, .standard)
        }
        return nil
    }

    var body: some View {
        let key = requestKey
        let displayImage = (loadKey == key ? image : nil) ?? StudioImageCache.shared.cached(forKey: key, tier: size)
        Group {
            if let displayImage {
                Image(decorative: displayImage.cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .allowedDynamicRange(dynamicRange)
            } else if let fallback = fallbackImage {
                Image(decorative: fallback.image.cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .allowedDynamicRange(fallback.range)
            } else {
                Rectangle()
                    .fill(Color.primary.opacity(0.05))
                    .overlay {
                        if size != "thumb" {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
            }
        }
        .task(id: key) {
            if let cached = StudioImageCache.shared.cached(forKey: key, tier: size) {
                onLoaded?(cached)
                return
            }
            loadKey = key
            let effectivePath = localPath ?? (logEventId == nil ? store.itemsById[itemId]?.localPreviewPath(which: which) : nil)
            let api = store.api
            let capturedLogId = logEventId
            let capturedMemberId = logMemberId
            let capturedItemId = itemId
            let capturedSize = size
            let capturedRev = rev
            let capturedWhich = which

            let loaded = await StudioImageCache.shared.load(
                localPath: effectivePath,
                url: nil,
                cacheKey: key,
                tier: size,
                client: api,
                priority: decodePriority,
                urlProvider: {
                    if let capturedLogId {
                        return await api.logPreviewURL(eventId: capturedLogId, size: capturedSize, member: capturedMemberId)
                    }
                    return await api.previewURL(itemId: capturedItemId, size: capturedSize, rev: capturedRev, which: capturedWhich)
                }
            )
            if !Task.isCancelled && loadKey == key {
                image = loaded
                if let loaded { onLoaded?(loaded) }
            }
        }
    }
}

// MARK: - Toast Overlay

struct StudioToastOverlay: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(spacing: 8) {
            ForEach(store.toasts) { toast in
                HStack(spacing: 8) {
                    Image(systemName: icon(for: toast.kind))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(color(for: toast.kind))
                    Text(toast.text)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(2)
                    if toast.showUndo {
                        Button(tr("撤销 (U)", "Undo (U)")) { store.performUndo() }
                            .buttonStyle(StudioPillButtonStyle(role: .secondary, size: .mini))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassEffect(
                    toast.kind == .err
                        ? Glass.regular.tint(StudioColors.danger.opacity(0.22))
                        : .regular,
                    in: Capsule()
                )
                .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(.snappy(duration: 0.28), value: store.toasts)
        .allowsHitTesting(!store.toasts.isEmpty)
    }

    private func icon(for kind: StudioToast.Kind) -> String {
        switch kind {
        case .ok: return "checkmark.circle.fill"
        case .err: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private func color(for kind: StudioToast.Kind) -> Color {
        switch kind {
        case .ok: return StudioColors.filed
        case .err: return StudioColors.danger
        case .info: return .secondary
        }
    }
}
