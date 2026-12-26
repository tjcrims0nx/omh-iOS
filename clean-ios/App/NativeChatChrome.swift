import Foundation
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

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

/// A single, softly eased pull on the existing gradient field. This is a
/// passive cue on blank chat, not a control, progress state, or imported shader.
struct NativeChatTouchLight {
    var point: UnitPoint
    let began: Date
    let fieldSize: CGSize
    var released: Date?

    static func portraitReach(in size: CGSize) -> CGFloat {
        let aspect = size.height / max(1, size.width)
        let p = max(0, min(1, (aspect - 1) / 1.12))
        return p * p * (3 - 2 * p)
    }

    func strength(at date: Date) -> CGFloat {
        func smooth(_ x: Double) -> Double {
            let p = max(0, min(1, x))
            return p * p * (3 - 2 * p)
        }
        let age = date.timeIntervalSince(began)
        let fadeStart = released.map { max(0.22, $0.timeIntervalSince(began)) } ?? age
        let fade = smooth((age - fadeStart) / 2.4)
        let portrait = Double(Self.portraitReach(in: fieldSize))
        // Preserve the short release motion, but avoid losing the lateral
        // bend abruptly on narrow screens. Both curves finish at 2.4s.
        let release = fade * (1 - portrait + portrait * fade)
        return CGFloat(smooth(age / 0.22) * (1 - release))
    }
}

enum NativeChatContactPhase: Equatable {
    case began, moved, ended
}

/// Direct touch observation without winning a gesture or changing hit testing.
/// The view belongs to the transcript's decoration and only sees contact
/// starting inside that viewport. The caller further narrows it to blank chat.
struct NativeChatContactProbe: UIViewRepresentable {
    var observe: (NativeChatContactPhase, CGPoint) -> Bool

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) { view.observe = observe }

    final class Anchor: UIView {
        var observe: ((NativeChatContactPhase, CGPoint) -> Bool)?
        private weak var installedWindow: UIWindow?
        private lazy var observer: DirectContact = {
            let recognizer = DirectContact(target: nil, action: nil)
            recognizer.anchor = self
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            return recognizer
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard installedWindow !== window else { return }
            installedWindow?.removeGestureRecognizer(observer)
            installedWindow = window
            window?.addGestureRecognizer(observer)
        }
    }

    private final class DirectContact: UIGestureRecognizer {
        weak var anchor: Anchor?
        private var contact: UITouch?
        private var lastUpdate: TimeInterval = 0

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard contact == nil, touches.count == 1, let touch = touches.first, let anchor else {
                stop()
                return
            }
            let point = touch.location(in: anchor)
            guard anchor.bounds.contains(point), anchor.observe?(.began, point) == true else {
                state = .failed
                return
            }
            contact = touch
            lastUpdate = touch.timestamp
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let contact, touches.contains(contact), let anchor,
                  contact.timestamp - lastUpdate >= 1.0 / 30.0 else { return }
            let point = contact.location(in: anchor)
            guard anchor.bounds.contains(point), anchor.observe?(.moved, point) == true else {
                stop()
                return
            }
            lastUpdate = contact.timestamp
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { stop() }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { stop() }

        override func reset() {
            endContact()
            super.reset()
        }

        private func endContact() {
            guard let touch = contact else { return }
            contact = nil
            if let anchor { _ = anchor.observe?(.ended, touch.location(in: anchor)) }
        }

        private func stop() {
            endContact()
            // This observer never enters began/recognized and cannot win.
            state = .failed
        }
    }
}

/// A decoration samples an absolute phase; it never interpolates between ticks.
/// The clock is local to the visible decoration, not the application's input
/// transaction. This preserves real motion without a perpetual animation
/// schedule competing with touch/accessibility event synchronization.
private struct NativeDecorationFrames<Content: View>: View {
    @State private var start = Date()
    let interval: TimeInterval
    private let content: (Date) -> Content

    init(interval: TimeInterval, @ViewBuilder content: @escaping (Date) -> Content) {
        self.interval = interval
        self.content = content
    }

    var body: some View {
        TimelineView(.periodic(from: start, by: interval)) { tick in
            content(tick.date)
        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}

struct NativeChatBackdrop: View {
    var touchLight: NativeChatTouchLight? = nil
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var origin = Date()

    var body: some View {
        Group {
            if scenePhase == .active && !systemReduceMotion && !NativeChatMotionEvidence.forceReducedMotion {
                // This clock belongs to the decoration, not to the transcript.
                NativeDecorationFrames(interval: 1.0 / 15.0) { date in
                    let currents = NativeChatCurrents.moving(at: date.timeIntervalSince(origin))
                    let strength = touchLight?.strength(at: date) ?? 0
                    NativeChatBackdropField(currents: currents, touchPoint: touchLight?.point,
                                            touchSize: touchLight?.fieldSize, strength: strength)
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
    var touchPoint: UnitPoint? = nil
    var touchSize: CGSize? = nil
    var strength: CGFloat = 0

    private var upperWeight: CGFloat {
        guard let target = touchPoint, let size = touchSize else { return 0 }
        // Wide iPads are not square: compare the actual screen-point
        // distance, keeping the existing smooth crossover width relative.
        let scale = max(1, size.width, size.height)
        func distance(_ point: UnitPoint) -> CGFloat {
            let x = (point.x - target.x) * size.width / scale
            let y = (point.y - target.y) * size.height / scale
            return x * x + y * y
        }
        // Blend only near the crossover so the field never snaps between corners.
        let f = max(0, min(1, (distance(currents.lower) - distance(currents.upper) + 0.14) / 0.28))
        return f * f * (3 - 2 * f)
    }

    private func pulled(_ point: UnitPoint, amount: CGFloat, radius: CGFloat,
                        stretch: CGSize) -> UnitPoint {
        guard let target = touchPoint, let size = touchSize, amount > 0 else { return point }
        // On a narrow iPhone an equal fraction of the width is far fewer
        // points than of the height; the old cap left the glow near its home
        // corner throughout a horizontal drag. Let it follow across the
        // compact canvas instead, without overshooting the contact.
        let portrait = NativeChatTouchLight.portraitReach(in: size)
        let xLimit = 0.28 + 0.52 * portrait
        let yLimit = 0.23 + 0.10 * portrait
        let dx = max(-xLimit, min(xLimit, (target.x - point.x) * (0.45 + 0.55 * portrait)))
        let dy = max(-yLimit, min(yLimit, (target.y - point.y) * (0.45 + 0.31 * portrait)))
        let center = UnitPoint(x: point.x + amount * dx, y: point.y + amount * dy)
        // On a large portrait tablet the lower blank canvas can lie beyond
        // both fixed-radius falloffs. Reach only while touched, along the
        // same ray and only as far as needed to reveal the existing light.
        guard size.width >= 760, size.height > size.width else { return center }
        let tx = (target.x - center.x) * size.width
        let ty = (target.y - center.y) * size.height
        let pointDistance = (tx * tx + ty * ty).squareRoot()
        let radialDistance = ((tx / stretch.width) * (tx / stretch.width) +
                              (ty / stretch.height) * (ty / stretch.height)).squareRoot()
        let visibleEdge = radius + 72 * amount - 115 * amount
        guard radialDistance > visibleEdge, pointDistance > 0 else { return center }
        let step = min(1 - visibleEdge / radialDistance, (248 * amount) / pointDistance)
        return UnitPoint(x: center.x + (target.x - center.x) * step,
                         y: center.y + (target.y - center.y) * step)
    }

    var body: some View {
        let upper = strength * upperWeight
        let lower = strength - upper
        let upperStretch = CGSize(width: 1 + 0.09 * upper, height: 1 + 0.045 * upper)
        let lowerStretch = CGSize(width: 1 + 0.045 * lower, height: 1 + 0.09 * lower)
        let upperCenter = pulled(currents.upper, amount: upper, radius: 570, stretch: upperStretch)
        let lowerCenter = pulled(currents.lower, amount: lower, radius: 430, stretch: lowerStretch)
        ZStack {
            NativeChatPalette.ink
            RadialGradient(colors: [Color(red: 0.28, green: 0.14, blue: 0.40).opacity(0.58), .clear],
                           center: upperCenter, startRadius: 42, endRadius: 570 + 72 * upper)
                .scaleEffect(x: upperStretch.width, y: upperStretch.height, anchor: upperCenter)
            RadialGradient(colors: [Color(red: 0.21, green: 0.12, blue: 0.32).opacity(0.45), .clear],
                           center: lowerCenter, startRadius: 16, endRadius: 430 + 72 * lower)
                .scaleEffect(x: lowerStretch.width, y: lowerStretch.height, anchor: lowerCenter)
        }
        .clipped()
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
                NativeDecorationFrames(interval: 1.0 / 24.0) { date in
                    let period = style.period * tempo
                    let fraction = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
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
                NativeDecorationFrames(interval: 1.0 / 24.0) { date in
                    let time = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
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
