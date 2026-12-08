import MetalKit
import NFSKit
import SwiftUI
#if os(iOS)
import CoreMotion
#endif

/// The colours of one share's liquid.
struct Hue: Equatable {
    let deep: SIMD3<Float>, body: SIMD3<Float>, bright: SIMD3<Float>

    static let all = [
        Hue(deep: [0.02, 0.08, 0.22], body: [0.02, 0.32, 0.74], bright: [0.22, 0.76, 1.00]),
        Hue(deep: [0.13, 0.03, 0.24], body: [0.46, 0.14, 0.70], bright: [0.98, 0.48, 0.92]),
        Hue(deep: [0.01, 0.12, 0.13], body: [0.00, 0.42, 0.40], bright: [0.28, 0.94, 0.72]),
        Hue(deep: [0.20, 0.04, 0.06], body: [0.72, 0.20, 0.14], bright: [1.00, 0.64, 0.34]),
    ]

    var deepColor: Color { Self.color(deep) }
    var bodyColor: Color { Self.color(body) }
    var brightColor: Color { Self.color(bright) }
    private static func color(_ v: SIMD3<Float>) -> Color { Color(red: Double(v.x), green: Double(v.y), blue: Double(v.z)) }
}

extension Share {
    var hue: Hue { Hue.all[Int(id.uuid.15) % Hue.all.count] }
}

/// A vessel of liquid glass whose level is how full the share is. It calms down when the share is off.
struct LiquidTank: View {
    let share: Share
    let on: Bool
    /// Space kept above a full vessel, so text at the top stays off the waves.
    var headroom: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(Tilt.self) private var tilt: Tilt?
    @State private var pointer: CGPoint?

    var body: some View {
        MetalLiquid(
            level: Float(max(0.08, share.capacity?.fraction ?? 0.3)), on: on, hue: share.hue, headroom: Float(headroom),
            lean: Float(tilt?.lean ?? 0), pointer: pointer, still: reduceMotion || scenePhase == .background)
            .onContinuousHover { phase in
                if case .active(let point) = phase { pointer = point } else { pointer = nil }
            }
            .background(share.hue.deepColor)
            .accessibilityHidden(true)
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
            guard let x = data?.gravity.x else { return }
            // Gentle: a device lying flat or on its side would otherwise give wild angles.
            MainActor.assumeIsolated { self?.lean = (self?.lean ?? 0) * 0.85 - max(-0.3, min(0.3, x)) * 0.15 }
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        lean = 0
    }
    #endif
}

// MARK: Metal

#if os(macOS)
private typealias ViewRepresentable = NSViewRepresentable
#else
private typealias ViewRepresentable = UIViewRepresentable
#endif

private struct MetalLiquid: ViewRepresentable {
    let level: Float, on: Bool, hue: Hue, headroom: Float, lean: Float
    let pointer: CGPoint?
    let still: Bool

    func makeCoordinator() -> LiquidRenderer { LiquidRenderer() }

    private func make(_ context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: LiquidRenderer.gpu?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.delegate = context.coordinator
        view.preferredFramesPerSecond = 60
        return view
    }

    private func update(_ view: MTKView, _ context: Context) {
        let liquid = context.coordinator
        (liquid.level.target, liquid.energy.target) = (level, on ? 1 : 0.12)
        (liquid.hue, liquid.headroom, liquid.lean) = (hue, headroom, lean)
        if let pointer { liquid.pointer = pointer }
        liquid.pull.target = pointer == nil ? 0 : 26
        if liquid.isOn != on { liquid.isOn = on; liquid.slosh.velocity += on ? 0.9 : -0.5 }
        if still { liquid.settle() }
        view.isPaused = still
        view.enableSetNeedsDisplay = still
        #if os(macOS)
        if still { view.needsDisplay = true }
        #else
        if still { view.setNeedsDisplay() }
        #endif
    }

    #if os(macOS)
    func makeNSView(context: Context) -> MTKView { make(context) }
    func updateNSView(_ view: MTKView, context: Context) { update(view, context) }
    #else
    func makeUIView(context: Context) -> MTKView { make(context) }
    func updateUIView(_ view: MTKView, context: Context) { update(view, context) }
    #endif
}

/// A value on a spring.
private struct Spring {
    var value: Float = 0, target: Float = 0, velocity: Float = 0
    let stiffness: Float, damping: Float

    mutating func step(_ dt: Float) {
        velocity += ((target - value) * stiffness - velocity * damping) * dt
        value += velocity * dt
    }
}

@MainActor
private final class LiquidRenderer: NSObject, @preconcurrency MTKViewDelegate {
    struct GPU { let device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLRenderPipelineState }

    /// One pipeline for every vessel on screen.
    static let gpu: GPU? = {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: liquidShader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "liquidVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "liquidFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            return GPU(device: device, queue: queue, pipeline: try device.makeRenderPipelineState(descriptor: descriptor))
        } catch {
            assertionFailure("\(error)")
            return nil // the vessel's flat colour stays
        }
    }()

    /// Laid out like `Uniforms` in the shader.
    struct Uniforms {
        var size: SIMD2<Float>, pointer: SIMD2<Float>
        var time: Float, level: Float, energy: Float, lean: Float
        var headroom: Float, pull: Float, slosh: Float, saturation: Float
        var deep: SIMD4<Float>, body: SIMD4<Float>, bright: SIMD4<Float>
    }

    var level = Spring(stiffness: 22, damping: 5)
    var energy = Spring(stiffness: 12, damping: 6)
    var pull = Spring(stiffness: 60, damping: 9)
    var slosh = Spring(stiffness: 34, damping: 2.2)
    var hue = Hue.all[0]
    var headroom: Float = 0, lean: Float = 0
    var pointer = CGPoint.zero
    var isOn: Bool?

    private static let start = CACurrentMediaTime()
    private var last = CACurrentMediaTime()

    func settle() {
        (level.value, energy.value, pull.value, slosh.value) = (level.target, energy.target, pull.target, slosh.target)
        (level.velocity, energy.velocity, pull.velocity, slosh.velocity) = (0, 0, 0, 0)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let gpu = Self.gpu, view.bounds.width > 0, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = gpu.queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let now = CACurrentMediaTime()
        let dt = Float(min(now - last, 1 / 30))
        last = now
        level.step(dt); energy.step(dt); pull.step(dt); slosh.step(dt)

        var uniforms = Uniforms(
            size: [Float(view.bounds.width), Float(view.bounds.height)], pointer: [Float(pointer.x), Float(pointer.y)],
            time: Float(now - Self.start) + 20, level: level.value, energy: max(0, energy.value), lean: lean,
            headroom: headroom, pull: pull.value, slosh: slosh.value, saturation: 0.35 + 0.65 * min(1, max(0, energy.value)),
            deep: SIMD4(hue.deep, 1), body: SIMD4(hue.body, 1), bright: SIMD4(hue.bright, 1))
        encoder.setRenderPipelineState(gpu.pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
