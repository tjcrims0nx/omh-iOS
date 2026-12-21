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

/// Native adaptation of the two pre-redesign desktop light currents. Only their
/// centers move; the existing ink, purple stops, opacities and radii stay put.
struct NativeChatCurrents: Equatable {
    let upper: UnitPoint
    let lower: UnitPoint
    static let still = Self(upper: .topTrailing, lower: .bottomLeading)

    static func moving(at elapsed: TimeInterval) -> Self {
        let lower = sweep(elapsed + 4, leg: 11)
        let upper = sweep(elapsed + 9, leg: 15)
        return Self(upper: UnitPoint(x: 1.04 - 0.08 * upper, y: 0.03 - 0.07 * upper),
                    lower: UnitPoint(x: -0.04 + 0.09 * lower, y: 0.96 + 0.08 * lower))
    }

    // CSS ease-in-out is cubic-bezier(.42,0,.58,1). Fold the clock at each
    // turn, then solve the monotonic x curve to get the original y envelope.
    private static func sweep(_ elapsed: Double, leg: Double) -> CGFloat {
        let phase = max(0, elapsed).truncatingRemainder(dividingBy: 2 * leg) / leg
        let x = min(phase, 2 - phase)
        var t = x
        for _ in 0..<4 {
            let at = t * (1.26 + t * (-0.78 + 0.52 * t))
            let slope = 1.26 + t * (-1.56 + 1.56 * t)
            t -= (at - x) / slope
        }
        return CGFloat(t * t * (3 - 2 * t))
    }
}

struct NativeChatBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var origin = Date()

    var body: some View {
        Group {
            if scenePhase == .active && !systemReduceMotion && !NativeChatMotionEvidence.forceReducedMotion {
                // This clock belongs to the decoration, not to the transcript.
                TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { tick in
                    NativeChatBackdropField(currents: .moving(at: tick.date.timeIntervalSince(origin)))
                }
            } else {
                // No timeline to tick while inactive or when motion is reduced.
                NativeChatBackdropField(currents: .still)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct NativeChatBackdropField: View {
    let currents: NativeChatCurrents

    var body: some View {
        ZStack {
            NativeChatPalette.ink
            RadialGradient(colors: [Color(red: 0.28, green: 0.14, blue: 0.40).opacity(0.58), .clear],
                           center: currents.upper, startRadius: 42, endRadius: 570)
            RadialGradient(colors: [Color(red: 0.21, green: 0.12, blue: 0.32).opacity(0.45), .clear],
                           center: currents.lower, startRadius: 16, endRadius: 430)
        }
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
