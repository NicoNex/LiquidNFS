import NFSKit
import SwiftUI

/// The colours of one share's liquid.
struct Hue: Equatable {
    let deep: Color, body: Color, bright: Color

    static let all = [
        Hue(deep: Color(red: 0.02, green: 0.10, blue: 0.24), body: Color(red: 0.03, green: 0.36, blue: 0.70), bright: Color(red: 0.22, green: 0.76, blue: 1.00)),
        Hue(deep: Color(red: 0.14, green: 0.04, blue: 0.24), body: Color(red: 0.48, green: 0.16, blue: 0.68), bright: Color(red: 0.96, green: 0.50, blue: 0.92)),
        Hue(deep: Color(red: 0.02, green: 0.14, blue: 0.14), body: Color(red: 0.02, green: 0.44, blue: 0.40), bright: Color(red: 0.30, green: 0.94, blue: 0.72)),
        Hue(deep: Color(red: 0.22, green: 0.05, blue: 0.06), body: Color(red: 0.74, green: 0.22, blue: 0.14), bright: Color(red: 1.00, green: 0.66, blue: 0.34)),
    ]
}

extension Share {
    var hue: Hue { Hue.all[Int(id.uuid.15) % Hue.all.count] }
}

/// A vessel whose level is how full the share is. Waves calm down when the share is off.
struct LiquidTank: View, Animatable {
    var level: Double
    /// 0 still, 1 alive.
    var energy: Double
    let hue: Hue
    /// Space kept above a full vessel, so text at the top stays off the waves.
    let headroom: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(Tilt.self) private var tilt: Tilt?

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { .init(level, energy) }
        set { (level, energy) = (newValue.first, newValue.second) }
    }

    init(_ share: Share, on: Bool, headroom: Double = 0) {
        self.headroom = headroom
        level = max(0.06, share.capacity?.fraction ?? 0.3)
        energy = on ? 1 : 0.15
        hue = share.hue
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || scenePhase == .background)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let lean = reduceMotion ? 0 : (tilt?.lean ?? 0)
            Canvas(opaque: true, rendersAsynchronously: true) { context, size in
                draw(&context, size, time, lean)
            }
        }
        .saturation(0.35 + 0.65 * min(1, energy))
        .accessibilityHidden(true)
    }

    private nonisolated func draw(_ context: inout GraphicsContext, _ size: CGSize, _ time: Double, _ lean: Double) {
        let whole = Path(CGRect(origin: .zero, size: size))
        context.fill(whole, with: .linearGradient(Gradient(colors: [hue.deep.mix(with: hue.body, by: 0.3), hue.deep]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))

        let top = size.height - level * (size.height - headroom)
        // A long swell plus a quicker ripple; the amplitude is what "energy" scales.
        let swell = min(16, size.height * 0.04) * energy
        func surface(_ x: Double, _ phase: Double) -> Double {
            top
                + sin(x / 130 + time * 0.9 + phase) * swell
                + sin(x / 57 - time * 1.5 + phase * 2) * swell * 0.4
                + (x - size.width / 2) * lean
        }
        func wave(_ phase: Double) -> (line: Path, fill: Path) {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: surface(0, phase)))
            for x in stride(from: 4, through: size.width + 4, by: 4) { line.addLine(to: CGPoint(x: x, y: surface(x, phase))) }
            var fill = line
            fill.addLine(to: CGPoint(x: size.width + 4, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            return (line, fill)
        }

        context.fill(wave(2.2).fill, with: .color(hue.bright.opacity(0.35)))
        let front = wave(0)
        context.fill(front.fill, with: .linearGradient(
            Gradient(stops: [.init(color: hue.bright.mix(with: hue.body, by: 0.35), location: 0), .init(color: hue.body, location: 0.35), .init(color: hue.body.mix(with: hue.deep, by: 0.75), location: 1)]),
            startPoint: CGPoint(x: 0, y: top - swell), endPoint: CGPoint(x: 0, y: size.height)))

        var water = context
        water.clip(to: front.fill)
        // Light falling through the surface.
        for i in 0..<3 {
            let x = size.width * (0.2 + 0.32 * Double(i)) + sin(time * 0.35 + Double(i) * 2) * 40
            water.fill(whole, with: .radialGradient(Gradient(colors: [hue.bright.opacity(0.28), hue.bright.opacity(0)]), center: CGPoint(x: x, y: top), startRadius: 0, endRadius: 220))
        }
        for i in 0..<18 where energy > 0.2 {
            let seed = Double(i) * 12.9898
            func random(_ k: Double) -> Double { let v = sin(seed * k) * 43758.5453; return v - v.rounded(.down) }
            let life = (time * (0.04 + random(1.7) * 0.07) + random(3.1)).truncatingRemainder(dividingBy: 1)
            let radius = 1.2 + random(5.3) * 4
            let x = random(7.9) * size.width + sin(time + seed) * 7
            let y = size.height - life * (size.height - top)
            let fade = min(1, (1 - life) * 5) * 0.4 * energy
            water.stroke(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)), with: .color(.white.opacity(fade)), lineWidth: 1)
        }
        context.stroke(front.line, with: .color(.white.opacity(0.35 + 0.35 * energy)), lineWidth: 1.5)
    }
}

/// How far the device leans, so the liquid stays level. Only iPhone and iPad can tell.
@MainActor @Observable
final class Tilt {
    private(set) var lean = 0.0
    #if os(iOS)
    @ObservationIgnored private let motion = CMMotionManager()

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1 / 30
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let gravity = data?.gravity else { return }
            // Motion reports the device's own axes; a lying or upside-down device would give wild angles, so keep it gentle.
            MainActor.assumeIsolated { self?.lean = (self?.lean ?? 0) * 0.85 - max(-0.35, min(0.35, gravity.x)) * 0.15 }
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        lean = 0
    }
    #endif
}

#if os(iOS)
import CoreMotion
#endif
