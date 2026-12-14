import Metal
import PencilKit
import QuartzCore

/// The matching MSL struct contains four float4s. One instance draws two
/// rectangles covering the contact ellipse and the preceding support bridge.
struct MetalInkPrimitive {
    let centerRadii: SIMD4<Float>
    let pose: SIMD4<Float>
    let ab: SIMD4<Float>
    let cd: SIMD4<Float>

    init?(_ model: InkModel, index: Int) {
        guard model.points.indices.contains(index) else { return nil }
        let sample = model.points[index]
        let p = sample.point, nib = model.nib(sample)
        let center = SIMD4<Float>(Float(p.x), Float(p.y), Float(nib.rx), Float(nib.ry))
        guard center.x.isFinite, center.y.isFinite, center.z.isFinite, center.w.isFinite,
              center.z > 0, center.w > 0, nib.angle.isFinite else { return nil }
        centerRadii = center
        var first = SIMD4<Float>(repeating: 0), second = first
        var bridge: Float = 0
        if index > 0 {
            let previous = model.points[index - 1]
            let q = previous.point
            let dx = p.x - q.x, dy = p.y - q.y
            let length = hypot(dx, dy)
            guard length.isFinite else { return nil }
            if length > 0 {
                // Keep the winding and both support offsets in sync with InkModel.path.
                let a = model.nib(previous).support(nx: -dy / length, ny: dx / length)
                let b = nib.support(nx: -dy / length, ny: dx / length)
                first = SIMD4(Float(q.x + a.x), Float(q.y + a.y), Float(q.x - a.x), Float(q.y - a.y))
                second = SIMD4(Float(p.x - b.x), Float(p.y - b.y), Float(p.x + b.x), Float(p.y + b.y))
                for k in 0..<4 where !first[k].isFinite || !second[k].isFinite { return nil }
                bridge = 1
            }
        }
        ab = first
        cd = second
        pose = SIMD4(Float(cos(nib.angle)), Float(sin(nib.angle)), bridge, 0)
    }
}

final class MetalInkResources: @unchecked Sendable {
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let buffers: [MTLBuffer]
    static let capacity = 8192

    init?(_ device: MTLDevice) {
        guard let commands = device.makeCommandQueue(maxCommandBufferCount: 3),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "milesInkVertex"),
              let fragment = library.makeFunction(name: "milesInkFragment") else { return nil }
        let recipe = MTLRenderPipelineDescriptor()
        recipe.vertexFunction = vertex
        recipe.fragmentFunction = fragment
        let color = recipe.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        // Premultiplied coverage union. Crossing a translucent marker with
        // itself must not double the opacity of a single stroke.
        color.isBlendingEnabled = true
        color.rgbBlendOperation = .max
        color.alphaBlendOperation = .max
        color.sourceRGBBlendFactor = .one
        color.destinationRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .one
        let length = Self.capacity * MemoryLayout<MetalInkPrimitive>.stride
        guard let state = try? device.makeRenderPipelineState(descriptor: recipe),
              let a = device.makeBuffer(length: length, options: .storageModeShared),
              let b = device.makeBuffer(length: length, options: .storageModeShared) else { return nil }
        queue = commands
        pipeline = state
        buffers = [a, b]
        for buffer in buffers {
            _ = buffer.contents().bindMemory(to: MetalInkPrimitive.self, capacity: Self.capacity)
        }
    }

    func encode(_ command: MTLCommandBuffer, slot: Int, texture: MTLTexture, view: CGRect,
                scale: CGFloat, model: InkModel, color: SIMD4<Float>) -> Bool {
        let pass = MTLRenderPassDescriptor()
        let target = pass.colorAttachments[0]!
        target.texture = texture
        target.loadAction = .clear
        target.clearColor = MTLClearColorMake(0, 0, 0, 0)
        target.storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var viewport = SIMD4<Float>(Float(view.minX), Float(view.minY), Float(view.width), Float(view.height))
        var metrics = SIMD2<Float>(Float(model.zoom), Float(1 / (model.zoom * scale)))
        var tint = color
        if model.instrument == .marker { tint.w *= 0.46 }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffers[slot], offset: 0, index: 0)
        encoder.setVertexBytes(&viewport, length: 16, index: 1)
        encoder.setVertexBytes(&metrics, length: 8, index: 2)
        encoder.setFragmentBuffer(buffers[slot], offset: 0, index: 0)
        encoder.setFragmentBytes(&tint, length: 16, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 12, instanceCount: model.points.count)
        encoder.endEncoding()
        return true
    }
}

/// Current real stroke only. The owner keeps CA for predictions and for
/// fallback. Never wait for compilation, a drawable or a frame slot on input.
@MainActor
final class MetalInk {
    private weak var canvas: UIView?
    private let layer = CAMetalLayer()
    private var resources: MetalInkResources?
    private var occupied = [false, false]
    private var pending = [0, 0]
    private var reserved: CAMetalDrawable?
    private var acquiring = false
    private var epoch = 0
    var hasVisibleFrame: Bool { !layer.isHidden }
    var onFirstFrame: ((MetalInk) -> Void)?

    init?() {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        layer.allowsNextDrawableTimeout = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = false
        layer.isHidden = true
        layer.masksToBounds = true
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                MetalInkResources(device)
            }.value
            self?.resources = result
            self?.prepare()
        }
    }

    deinit {
        let retired = DrawableSource(layer: layer)
        DispatchQueue.main.async { retired.layer.removeFromSuperlayer() }
    }

    func attach(to canvas: UIView) {
        self.canvas = canvas
        canvas.layer.addSublayer(layer)
        prepare()
    }

    // Never wait on compilation or drawable acquisition for a new stroke.
    func canStartStroke() -> Bool {
        prepare()
        return resources != nil && reserved != nil && canvas?.bounds == layer.frame
    }

    func prepare() {
        guard resources != nil, let canvas, !canvas.bounds.isEmpty,
              canvas.window?.windowScene?.activationState == .foregroundActive else { return }
        let rect = canvas.bounds
        let scale = min(canvas.window?.screen.scale ?? 2, sqrt(4_194_304 / (rect.width * rect.height)))
        guard scale > 0, scale.isFinite, rect.minX.isFinite, rect.minY.isFinite else { return }
        let size = CGSize(width: ceil(rect.width * scale), height: ceil(rect.height * scale))
        guard size.width <= 8192, size.height <= 8192,
              size == layer.drawableSize || (!acquiring && !occupied.contains(true)) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if layer.frame != rect { layer.frame = rect }
        if layer.drawableSize != size {
            reserved = nil
            layer.contentsScale = scale
            layer.drawableSize = size
        }
        CATransaction.commit()
        requestDrawable()
    }

    // nextDrawable may block and is safe on a render worker. Keep every
    // other layer operation on the main actor, including drawable-size checks.
    private struct DrawableSource: @unchecked Sendable {
        let layer: CAMetalLayer
        func next() -> CAMetalDrawable? { layer.nextDrawable() }
    }

    private func requestDrawable() {
        guard !acquiring, reserved == nil else { return }
        acquiring = true
        let source = DrawableSource(layer: layer)
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let drawable = source.next()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.acquiring = false
                guard let drawable else { return }
                let size = self.layer.drawableSize
                if drawable.texture.width == Int(size.width), drawable.texture.height == Int(size.height) {
                    self.reserved = drawable
                } else { self.requestDrawable() }
            }
        }
    }

    func hide() {
        epoch &+= 1
        pending = [0, 0]
        layer.isHidden = true
    }

    func draw(_ model: InkModel, dirty: Int, color: UIColor) -> Bool {
        prepare()
        guard let canvas, let resources, let drawable = reserved, !canvas.bounds.isEmpty,
              canvas.bounds == layer.frame, canvas.window?.windowScene?.activationState == .foregroundActive,
              !model.points.isEmpty,
              model.points.count <= MetalInkResources.capacity, let slot = occupied.firstIndex(of: false),
              let command = resources.queue.makeCommandBuffer() else { hide(); return false }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.resolvedColor(with: canvas.traitCollection).getRed(&r, green: &g, blue: &b, alpha: &a)
        else { hide(); return false }

        // Each in-flight buffer tracks its own earliest outstanding correction.
        let start = min(model.points.count, max(0, dirty))
        for i in pending.indices { pending[i] = min(pending[i], start) }
        let buffer = resources.buffers[slot]
        let entries = buffer.contents().assumingMemoryBound(to: MetalInkPrimitive.self)
        for i in pending[slot]..<model.points.count {
            guard let primitive = MetalInkPrimitive(model, index: i) else { hide(); return false }
            entries[i] = primitive
        }
        pending[slot] = model.points.count

        let colorVector = SIMD4<Float>(Float(r), Float(g), Float(b), Float(a))
        guard resources.encode(command, slot: slot, texture: drawable.texture, view: canvas.bounds,
                               scale: layer.contentsScale, model: model, color: colorVector) else {
            hide()
            return false
        }
        let token = epoch
        occupied[slot] = true
        reserved = nil
        command.present(drawable)
        command.addCompletedHandler { [weak self] completed in
            let ok = completed.status == .completed
            Task { @MainActor in
                guard let self else { return }
                self.occupied[slot] = false
                guard token == self.epoch else { return }
                if !ok { self.resources = nil; self.hide(); return }
                guard self.layer.isHidden else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.onFirstFrame?(self)
                self.layer.isHidden = false
                CATransaction.commit()
            }
        }
        command.commit()
        requestDrawable()
        return true
    }
}
