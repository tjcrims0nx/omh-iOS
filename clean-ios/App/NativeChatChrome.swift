import Foundation
import SwiftUI

enum NativeChatPalette {
    static let ink = Color(red: 0.063, green: 0.051, blue: 0.090)
    static let surface = Color(red: 0.092, green: 0.074, blue: 0.125)
    static let composer = Color(red: 0.106, green: 0.094, blue: 0.141)
    static let elevated = Color(red: 0.135, green: 0.110, blue: 0.179)
    static let userBubble = Color(red: 0.146, green: 0.105, blue: 0.208)
    static let selection = Color(red: 0.199, green: 0.145, blue: 0.280)
    static let divider = Color(red: 0.49, green: 0.43, blue: 0.58).opacity(0.36)
    static let primary = Color(red: 0.953, green: 0.937, blue: 0.973)
    static let muted = Color(red: 0.770, green: 0.727, blue: 0.813)
    static let accent = Color(red: 0.835, green: 0.647, blue: 1)
    static let attention = Color(red: 0.988, green: 0.785, blue: 0.675)
}

struct NativeChatBackdrop: View {
    var body: some View {
        ZStack {
            NativeChatPalette.ink
            RadialGradient(colors: [Color(red: 0.28, green: 0.14, blue: 0.40).opacity(0.58), .clear],
                           center: .topTrailing, startRadius: 42, endRadius: 570)
            RadialGradient(colors: [Color(red: 0.21, green: 0.12, blue: 0.32).opacity(0.45), .clear],
                           center: .bottomLeading, startRadius: 16, endRadius: 430)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// An original native chrome treatment. Only visible, current accents animate;
/// older replies, an inactive scene and Reduce Motion all use a static face.
struct NativeChatChromeOrb: View {
    enum Style {
        case silver
        case purple

        var colors: [Gradient.Stop] {
            switch self {
            case .silver:
                return [.init(color: Color(red: 0.09, green: 0.10, blue: 0.14), location: 0),
                        .init(color: Color(red: 0.42, green: 0.45, blue: 0.52), location: 0.18),
                        .init(color: .white, location: 0.39),
                        .init(color: Color(red: 0.31, green: 0.34, blue: 0.41), location: 0.50),
                        .init(color: Color(red: 0.12, green: 0.14, blue: 0.19), location: 0.68),
                        .init(color: Color(red: 0.71, green: 0.74, blue: 0.80), location: 0.85),
                        .init(color: Color(red: 0.09, green: 0.10, blue: 0.14), location: 1)]
            case .purple:
                return [.init(color: Color(red: 0.21, green: 0.09, blue: 0.33), location: 0),
                        .init(color: Color(red: 0.47, green: 0.14, blue: 0.71), location: 0.18),
                        .init(color: Color(red: 0.96, green: 0.82, blue: 1), location: 0.39),
                        .init(color: Color(red: 0.80, green: 0.45, blue: 1), location: 0.55),
                        .init(color: Color(red: 0.25, green: 0.12, blue: 0.44), location: 0.72),
                        .init(color: Color(red: 0.70, green: 0.38, blue: 0.91), location: 0.87),
                        .init(color: Color(red: 0.21, green: 0.09, blue: 0.33), location: 1)]
            }
        }

        var glow: Color {
            switch self {
            case .silver: return Color(red: 0.64, green: 0.69, blue: 0.78)
            case .purple: return NativeChatPalette.accent
            }
        }

        var period: Double {
            switch self {
            case .silver: return 3.8
            case .purple: return 2.5
            }
        }
    }

    let style: Style
    let diameter: CGFloat
    let animates: Bool
    var tempo: Double = 1
    var evidenceID: String?
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if NativeChatMotionEvidence.exposeAnchors, let evidenceID {
            orb
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Chrome motion sample")
                .accessibilityIdentifier(evidenceID)
        } else {
            orb.accessibilityHidden(true)
        }
    }

    private var orb: some View {
        let reduceMotion = systemReduceMotion || NativeChatMotionEvidence.forceReducedMotion
        return Group {
            if animates && !reduceMotion && scenePhase == .active {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { tick in
                    let period = style.period * tempo
                    let fraction = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                    face(phase: fraction * 360)
                }
            } else {
                face(phase: 24)
            }
        }
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
    }

    private func face(phase: Double) -> some View {
        Circle()
            .fill(AngularGradient(gradient: Gradient(stops: style.colors), center: .center, angle: .degrees(phase)))
            .overlay {
                Circle().fill(RadialGradient(colors: [.white.opacity(0.33), .clear, Color.black.opacity(0.30)],
                                             center: .topLeading, startRadius: 0, endRadius: diameter))
            }
            .overlay {
                Circle().strokeBorder(Color.white.opacity(0.40), lineWidth: 0.75)
            }
            .shadow(color: style.glow.opacity(0.31), radius: diameter * 0.22)
    }
}


/// Deterministic evidence can opt in to precise decorative AX frames and
/// request the same static rendering as a real Reduce Motion preference.
/// Neither launch argument has any effect on device or release builds.
enum NativeChatMotionEvidence {
    static var exposeAnchors: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.arguments.contains("-OMHNativeMotionEvidence")
        #else
        false
        #endif
    }

    static var forceReducedMotion: Bool {
        #if DEBUG && targetEnvironment(simulator)
        exposeAnchors && ProcessInfo.processInfo.arguments.contains("-OMHNativeReduceMotionEvidence")
        #else
        false
        #endif
    }
}

struct NativeChatSignalDots: View {
    let period: Double
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if systemReduceMotion || NativeChatMotionEvidence.forceReducedMotion || scenePhase != .active {
                row(phase: nil)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { tick in
                    let time = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
                    row(phase: time * 2 * .pi / period)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func row(phase: Double?) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<3) { index in
                let amount = phase.map { (sin($0 - Double(index) * 0.86) + 1) / 2 } ?? 0.7
                Circle()
                    .fill(NativeChatPalette.accent.opacity(0.46 + amount * 0.54))
                    .frame(width: 4, height: 4)
                    .scaleEffect(0.72 + amount * 0.28)
            }
        }
    }
}

// Native OMH interpretation of the shared Violet Field design. No images,
// browser, third-party shader or network resources are used by this view.
enum NativeVioletFieldTokens {
    static let ink = swatch(0x10, 0x0D, 0x17)
    static let bloom = swatch(0x71, 0x3A, 0xA0)
    static let shade = swatch(0x45, 0x22, 0x61)
    static let silver = swatch(0xD7, 0xDA, 0xEB)
    static let glint = swatch(0x85, 0xDD, 0xE5)
    static let reply = swatch(0xD5, 0xA4, 0xFF)
    static let entranceSeconds: TimeInterval = 4
    static let touchSeconds: TimeInterval = 0.80

    private static func swatch(_ r: Int, _ g: Int, _ b: Int) -> Color {
        Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
    }
}

enum NativeVioletFieldMode: Equatable {
    case solid, still, entrance

    static func resolve(active: Bool, reduceMotion: Bool, reduceTransparency: Bool,
                        increasedContrast: Bool) -> Self {
        if reduceTransparency || increasedContrast { return .solid }
        return !active || reduceMotion ? .still : .entrance
    }
}

struct NativeVioletFieldTouch: Equatable {
    let location: CGPoint
    let time = Date()
    let id = UUID()
}

struct NativeVioletField: View {
    var touch: NativeVioletFieldTouch? = nil
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var enteredAt: Date?
    @State private var settled = false

    var body: some View {
        let mode = NativeVioletFieldMode.resolve(active: scene == .active,
            reduceMotion: reduceMotion || NativeChatMotionEvidence.forceReducedMotion,
            reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased)
        ZStack {
            NativeVioletFieldTokens.ink
            if mode != .solid {
                if mode == .entrance && !settled {
                    if let enteredAt {
                        TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { clock in
                            NativeVioletFieldWash(progress: Self.progress(elapsed: clock.date.timeIntervalSince(enteredAt)))
                        }
                    } else {
                        NativeVioletFieldWash(progress: 0)
                    }
                } else {
                    NativeVioletFieldWash(progress: 1)
                }
                if mode == .entrance, let touch {
                    TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { clock in
                        NativeVioletFieldTouchGlow(location: touch.location,
                            elapsed: clock.date.timeIntervalSince(touch.time))
                    }
                }
                // Keep the texture out of the timeline so its 20pt grid stays still.
                NativeVioletFieldDots().fill(NativeVioletFieldTokens.reply.opacity(0.13))
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: mode) {
            guard mode == .entrance, !settled else { return }
            let start = enteredAt ?? Date()
            enteredAt = start
            let remaining = max(0, min(NativeVioletFieldTokens.entranceSeconds,
                NativeVioletFieldTokens.entranceSeconds - Date().timeIntervalSince(start)))
            if remaining > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
                catch { return }
            }
            if !Task.isCancelled { settled = true }
        }
    }

    static func progress(elapsed: TimeInterval) -> CGFloat {
        let linear = max(0, min(1, elapsed / NativeVioletFieldTokens.entranceSeconds))
        return CGFloat(linear * linear * (3 - 2 * linear))
    }

}

/// The glow paints over the decoration only and never participates in hit testing.
struct NativeVioletFieldTouchGlow: View {
    let location: CGPoint
    let elapsed: TimeInterval

    var body: some View {
        GeometryReader { area in
            let span = max(1, min(area.size.width, area.size.height))
            let phase = Self.phase(elapsed: elapsed)
            RadialGradient(colors: [NativeVioletFieldTokens.reply.opacity(0.44),
                                    NativeVioletFieldTokens.bloom.opacity(0.19), .clear],
                           center: Self.center(location, in: area.size),
                           startRadius: 0, endRadius: min(150, span * (0.17 + 0.15 * phase)))
                .opacity(Double((1 - phase) * (1 - phase)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func center(_ point: CGPoint, in size: CGSize) -> UnitPoint {
        UnitPoint(x: min(1, max(0, point.x / max(1, size.width))),
                  y: min(1, max(0, point.y / max(1, size.height))))
    }

    static func phase(elapsed: TimeInterval) -> CGFloat {
        CGFloat(min(1, max(0, elapsed / NativeVioletFieldTokens.touchSeconds)))
    }
}

struct NativeVioletFieldWash: View {
    let progress: CGFloat
    var body: some View {
        GeometryReader { area in
            let span = max(1, min(720, max(area.size.width, area.size.height)))
            ZStack {
                RadialGradient(colors: [NativeVioletFieldTokens.bloom.opacity(0.33), .clear],
                               center: UnitPoint(x: 0.78 + 0.06 * (1 - progress), y: 0.21),
                               startRadius: 0, endRadius: span * 0.90)
                RadialGradient(colors: [NativeVioletFieldTokens.shade.opacity(0.42), .clear],
                               center: UnitPoint(x: 0.16, y: 0.78 - 0.05 * (1 - progress)),
                               startRadius: 0, endRadius: span * 0.72)
                NativeSignalRibbon(lift: 0.045 * (1 - progress))
                    .stroke(LinearGradient(colors: [.clear, NativeVioletFieldTokens.bloom.opacity(0.20),
                                                     NativeVioletFieldTokens.reply.opacity(0.14), NativeVioletFieldTokens.glint.opacity(0.06), .clear],
                                           startPoint: .bottomLeading, endPoint: .topTrailing),
                            lineWidth: max(9, span * 0.04))
            }
            .opacity(0.50 + 0.50 * Double(progress))
        }
    }
}

private struct NativeSignalRibbon: Shape {
    let lift: CGFloat
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * (y + lift))
        }
        var path = Path()
        path.move(to: point(-0.12, 0.81))
        path.addCurve(to: point(0.58, 0.40), control1: point(0.15, 0.86), control2: point(0.35, 0.32))
        path.addCurve(to: point(1.12, 0.09), control1: point(0.79, 0.46), control2: point(0.88, 0.14))
        return path
    }
}

private struct NativeVioletFieldDots: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let pitch: CGFloat = 20
        for y in stride(from: rect.minY + pitch / 2, to: rect.maxY, by: pitch) {
            for x in stride(from: rect.minX + pitch / 2, to: rect.maxX, by: pitch) {
                path.addEllipse(in: CGRect(x: x - 0.5, y: y - 0.5, width: 1, height: 1))
            }
        }
        return path
    }
}

struct NativeChatChromeEdge: View {
    enum Role: Equatable { case composer, reply }
    let cornerRadius: CGFloat
    let role: Role
    let engaged: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let edge = role == .composer ? NativeVioletFieldTokens.silver : NativeVioletFieldTokens.reply
        let stronger = contrast == .increased
        Group {
            if stronger {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(Color.primary.opacity(engaged ? 1 : 0.76), lineWidth: engaged ? 2 : 1.5)
            } else {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(LinearGradient(colors: [edge.opacity(engaged ? 0.85 : 0.45), NativeChatPalette.divider,
                                                          edge.opacity(engaged ? 0.44 : 0.20)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: engaged ? 1.5 : 1)
            }
        }
        .animation(reduceMotion || NativeChatMotionEvidence.forceReducedMotion ? nil : .easeOut(duration: 0.16),
                   value: engaged)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Touch down briefly lights the rim; hit area, layout, focus and action do not change.
struct NativeSignalChipStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.overlay {
            Capsule()
                .strokeBorder(contrast == .increased ? Color.primary : NativeVioletFieldTokens.reply,
                              lineWidth: 1.5)
                .opacity(configuration.isPressed ? 0.85 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .animation(reduceMotion || NativeChatMotionEvidence.forceReducedMotion ? nil : .easeOut(duration: 0.13),
                   value: configuration.isPressed)
    }
}
