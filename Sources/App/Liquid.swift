import MetalKit
import NFSKit
import SwiftUI
#if os(iOS)
import CoreMotion
#endif

/// A vessel of liquid glass whose level is how full the share is. It calms down when the share is off.
struct LiquidTank: View {
    let share: Share
    let on: Bool
    /// Space kept above a full vessel, so text at the top stays off the waves.
    var headroom: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.liquidBehindSheet) private var behindSheet
    @Environment(Tilt.self) private var tilt: Tilt?
    @ViewState private var pointer: CGPoint?

    var body: some View {
        MetalLiquid(
            level: Float(max(0.08, share.capacity?.fraction ?? 0.3)), on: on, hue: share.hue, headroom: Float(headroom),
            lean: Float(tilt?.lean ?? 0), pointer: pointer, still: reduceMotion || scenePhase == .background,
            // Nobody looks closely at a window behind others or liquid behind a sheet, whose glass would blur every frame.
            framesPerSecond: appearsActive && !behindSheet ? 60 : 30)
            // Its UIKit host would take touches: a pull down from the liquid must reach the scroll view and close the folder.
            .allowsHitTesting(false)
            // On the colour behind, which SwiftUI hit-tests itself, so the pointer still stirs the liquid.
            .background(share.hue.deepColor)
            .onContinuousHover { phase in
                if case .active(let point) = phase { pointer = point } else { pointer = nil }
            }
            .accessibilityHidden(true)
    }
}

// Written out: the @Entry macro needs Xcode's plugins, and the Mac app builds with the Command Line Tools.
private struct LiquidBehindSheetKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var liquidBehindSheet: Bool {
        get { self[LiquidBehindSheetKey.self] }
        set { self[LiquidBehindSheetKey.self] = newValue }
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
            MainActor.assumeIsolated {
                // Gravity comes in the device's portrait axes; the liquid needs the screen's horizontal axis.
                let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
                let x = switch scene?.effectiveGeometry.interfaceOrientation {
                case .landscapeLeft: gravity.y
                case .landscapeRight: -gravity.y
                case .portraitUpsideDown: -gravity.x
                default: gravity.x
                }
                // Gentle: a device lying flat or on its side would otherwise give wild angles.
                self?.lean = (self?.lean ?? 0) * 0.85 - max(-0.3, min(0.3, x)) * 0.15
            }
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
    let framesPerSecond: Int

    func makeCoordinator() -> LiquidRenderer { LiquidRenderer() }

    private func make(_ context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: LiquidRenderer.gpu?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.delegate = context.coordinator
        #if os(macOS)
        context.coordinator.animate(view)
        #endif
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
        view.enableSetNeedsDisplay = still
        #if os(macOS)
        view.isPaused = true // the renderer's own display link draws
        let rate = Float(framesPerSecond)
        liquid.link?.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
        liquid.link?.isPaused = still
        if still { view.needsDisplay = true }
        #else
        view.preferredFramesPerSecond = framesPerSecond
        view.isPaused = still
        if still { view.setNeedsDisplay() }
        #endif
    }

    #if os(macOS)
    func makeNSView(context: Context) -> MTKView { make(context) }
    func updateNSView(_ view: MTKView, context: Context) { update(view, context) }
    static func dismantleNSView(_ view: MTKView, coordinator: LiquidRenderer) { coordinator.link?.invalidate() } // it retains the renderer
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
private final class LiquidRenderer: NSObject, MTKViewDelegate {
    struct GPU { let device: MTLDevice, queue: MTLCommandQueue, room: MTLRenderPipelineState, liquid: MTLRenderPipelineState }

    /// One pipeline for every vessel on screen.
    static let gpu: GPU? = {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: liquidShader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "liquidVertex")
            func pipeline(_ fragment: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                descriptor.colorAttachments[0].pixelFormat = format
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            return try GPU(device: device, queue: queue, room: pipeline("roomFragment", .rgba16Float), liquid: pipeline("liquidFragment", .bgra8Unorm))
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

    #if os(macOS)
    private(set) var link: CADisplayLink?
    private weak var view: MTKView?

    /// MTKView's own timer can stay stopped after the Mac sleeps and its displays come back; this one follows the view's display.
    func animate(_ view: MTKView) {
        self.view = view
        link = view.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick() { view?.draw() }
    #endif

    private static let start = CACurrentMediaTime()
    private var last = CACurrentMediaTime()

    func settle() {
        (level.value, energy.value, pull.value, slosh.value) = (level.target, energy.target, pull.target, slosh.target)
        (level.velocity, energy.velocity, pull.velocity, slosh.velocity) = (0, 0, 0, 0)
    }

    /// Where the drops (4) and bubbles (12) are: x, y, radius.
    private func beads(_ u: Uniforms) -> [SIMD4<Float>] {
        let top = u.size.y - u.level * (u.size.y - u.headroom)
        func fraction(_ v: Float) -> Float { v - v.rounded(.down) }
        return (0..<4).map { i in
            let k = Float(i), phase = u.time * (0.20 + 0.035 * k) + k * 1.9
            let jump = max(0, sin(phase)) * (118 + 22 * sin(k * 5))
            return [u.size.x * (0.30 + 0.175 * k) + sin(phase * 0.7) * 24, top + 34 - jump * u.energy, (15 + 7 * sin(k * 2.3 + 1)) * u.energy, 0]
        } + (1...12).map { i in
            let k = Float(i), life = fraction(u.time * (0.03 + 0.05 * fraction(k * 0.371)) + fraction(k * 0.618))
            return [fraction(k * 0.754) * u.size.x + sin(u.time + k) * 7, u.size.y + 12 - life * u.size.y * u.level, 2 + 5 * fraction(k * 0.237), 0]
        }
    }

    private var room: MTLTexture?

    /// Half a pixel per point: everything in it is soft.
    private func roomTexture(_ gpu: GPU, _ size: CGSize) -> MTLTexture? {
        let (width, height) = (max(1, Int(size.width / 2)), max(1, Int(size.height / 2)))
        if let room, room.width == width, room.height == height { return room }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        room = gpu.device.makeTexture(descriptor: descriptor)
        return room
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        #if os(macOS)
        guard view.window?.occlusionState.contains(.visible) == true else { return }
        #endif
        guard let gpu = Self.gpu, view.bounds.width > 0, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = gpu.queue.makeCommandBuffer(), let room = roomTexture(gpu, view.bounds.size) else { return }
        let now = CACurrentMediaTime()
        let gap = now - last
        let dt = Float(min(gap, 1 / 30))
        last = now
        level.step(dt); energy.step(dt); pull.step(dt); slosh.step(dt)

        var uniforms = Uniforms(
            size: [Float(view.bounds.width), Float(view.bounds.height)], pointer: [Float(pointer.x), Float(pointer.y)],
            time: Float(now - Self.start) + 20, level: level.value, energy: max(0, energy.value), lean: lean,
            headroom: headroom, pull: pull.value, slosh: slosh.value, saturation: 0.35 + 0.65 * min(1, max(0, energy.value)),
            deep: SIMD4(hue.deep, 1), body: SIMD4(hue.body, 1), bright: SIMD4(hue.bright, 1))
        let beads = beads(uniforms)
        func paint(_ pipeline: MTLRenderPipelineState, _ pass: MTLRenderPassDescriptor, _ texture: MTLTexture?) {
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentBytes(beads, length: MemoryLayout<SIMD4<Float>>.stride * beads.count, index: 1)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        let roomPass = MTLRenderPassDescriptor()
        roomPass.colorAttachments[0].texture = room
        roomPass.colorAttachments[0].loadAction = .dontCare
        roomPass.colorAttachments[0].storeAction = .store
        paint(gpu.room, roomPass, nil)
        paint(gpu.liquid, pass, room)
        buffer.present(drawable)
        #if SCREENSHOTS
        buffer.addCompletedHandler { Timing.add(gpu: ($0.gpuEndTime - $0.gpuStartTime) * 1000) }
        Timing.add(main: (CACurrentMediaTime() - now) * 1000, interval: gap * 1000)
        #endif
        buffer.commit()
    }
}

#if SCREENSHOTS
/// Set LIQUIDNFS_TIMING to print what a frame costs, in milliseconds.
private enum Timing {
    private static let on = ProcessInfo.processInfo.environment["LIQUIDNFS_TIMING"] != nil
    private static let lock = NSLock()
    nonisolated(unsafe) private static var gpu: [Double] = [], interval: [Double] = [], main: [Double] = []

    static func add(gpu value: Double) { lock.withLock { gpu.append(value) } }
    static func add(main value: Double, interval gap: Double) {
        guard on else { return }
        lock.withLock {
            main.append(value); interval.append(gap)
            guard interval.count == 180 else { return }
            func text(_ v: [Double]) -> String { let s = v.sorted(); return s.isEmpty ? "-" : String(format: "median %.2f p95 %.2f", s[s.count / 2], s[s.count * 95 / 100]) }
            print("gpu \(text(gpu)) | main \(text(main)) | frame \(text(interval))"); fflush(stdout)
            gpu = []; interval = []; main = []
        }
    }
}
#endif
