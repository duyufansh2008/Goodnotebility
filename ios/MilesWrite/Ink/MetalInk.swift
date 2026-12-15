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

    init?(_ model: InkModel, index: Int, previousNib: InkModel.Nib? = nil,
          currentNib: InkModel.Nib? = nil, tipOnly: Bool = false) {
        guard model.points.indices.contains(index) else { return nil }
        let sample = model.points[index]
        let p = sample.point, nib = currentNib ?? model.nib(sample)
        let center = SIMD4<Float>(Float(p.x), Float(p.y), Float(nib.rx), Float(nib.ry))
        guard center.x.isFinite, center.y.isFinite, center.z.isFinite, center.w.isFinite,
              center.z > 0, center.w > 0, nib.angle.isFinite else { return nil }
        centerRadii = center
        var first = SIMD4<Float>(repeating: 0), second = first
        var bridge: Float = 0
        if index > 0 && !tipOnly {
            let previous = model.points[index - 1]
            let q = previous.point
            let dx = p.x - q.x, dy = p.y - q.y
            let length = hypot(dx, dy)
            guard length.isFinite else { return nil }
            if length > 0 {
                // Keep the winding and both support offsets in sync with InkModel.path.
                let a = (previousNib ?? model.nib(previous)).support(nx: -dy / length, ny: dx / length)
                let b = nib.support(nx: -dy / length, ny: dx / length)
                let left = SIMD2(Double(q.x), Double(q.y)), right = SIMD2(Double(p.x), Double(p.y))
                let u = SIMD2(Double(a.x),Double(a.y)), v = SIMD2(Double(b.x),Double(b.y))
                first = SIMD4(lowHalf: SIMD2<Float>(left + u), highHalf: SIMD2<Float>(left - u))
                second = SIMD4(lowHalf: SIMD2<Float>(right - v), highHalf: SIMD2<Float>(right + v))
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
    let copyPrefix: MTLRenderPipelineState?
    let compute: MTLComputePipelineState?
    let inputs: [MTLBuffer]
    static func batch(_ count: Int, enabled: Bool) -> Bool {
        enabled && count >= 32 && count <= capacity
    }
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
        let copy = MTLRenderPipelineDescriptor()
        copy.vertexFunction = library.makeFunction(name:"milesPrefixVertex")
        copy.fragmentFunction = library.makeFunction(name:"milesPrefixFragment")
        copy.colorAttachments[0].pixelFormat = .bgra8Unorm
        copyPrefix = copy.vertexFunction != nil && copy.fragmentFunction != nil
            ? try? device.makeRenderPipelineState(descriptor:copy) : nil
        queue = commands
        pipeline = state
        buffers = [a, b]
        let shader = library.makeFunction(name:"milesBuildBridges")
        compute = shader.flatMap { try? device.makeComputePipelineState(function:$0) }
        inputs = (0..<2).compactMap { _ in device.makeBuffer(length:length,options:.storageModeShared) }
        for input in inputs { _ = input.contents().bindMemory(to:MetalInkPrimitive.self, capacity:Self.capacity) }
        for buffer in buffers {
            _ = buffer.contents().bindMemory(to: MetalInkPrimitive.self, capacity: Self.capacity)
        }
    }

    func bridges(_ command: MTLCommandBuffer, slot:Int, start:Int, count:Int) -> Bool {
        guard let compute, let pass = command.makeComputeCommandEncoder() else { return false }
        var range = SIMD2(UInt32(start),UInt32(count))
        pass.setComputePipelineState(compute)
        pass.setBuffer(inputs[slot],offset:0,index:0)
        pass.setBuffer(buffers[slot],offset:0,index:1)
        pass.setBytes(&range,length:MemoryLayout.size(ofValue:range),index:2)
        let w = compute.threadExecutionWidth
        pass.dispatchThreadgroups(.init(width:(count-start+w-1)/w,height:1,depth:1),
                                  threadsPerThreadgroup:.init(width:w,height:1,depth:1))
        pass.endEncoding()
        return true
    }

    func encode(_ command: MTLCommandBuffer, slot: Int, texture: MTLTexture, view: CGRect,
                scale: CGFloat, model: InkModel, color: SIMD4<Float>, prefix: MTLTexture? = nil,
                from start: Int = 0, through end: Int? = nil) -> Bool {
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
        if let prefix, let copyPrefix {
            encoder.setRenderPipelineState(copyPrefix)
            encoder.setFragmentTexture(prefix,index:0)
            encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffers[slot], offset: 0, index: 0)
        encoder.setVertexBytes(&viewport, length: 16, index: 1)
        encoder.setVertexBytes(&metrics, length: 8, index: 2)
        encoder.setFragmentBuffer(buffers[slot], offset: 0, index: 0)
        encoder.setFragmentBytes(&tint, length: 16, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 12, instanceCount: (end ?? model.points.count)-start, baseInstance:start)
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
    private var preparedBounds = CGRect.null
    private var strokeFrame: CGRect?
    private var batchEnabled = false
    // At most one private render target per free frame slot (16 MiB total).
    // Metal retains in-flight resources even when a memory warning drops our references.
    private var pool: [MTLTexture?] = [nil,nil]
    private var prefixes = [0,0]
    func trimTextures() {
        pool = [nil,nil]
        prefixes = [0,0]
    }

    private func prefixTexture(_ target: MTLTexture, slot: Int) -> MTLTexture? {
        guard !occupied[slot], target.width * target.height <= 2_097_152 else { return nil }
        if let t = pool[slot], t.width == target.width, t.height == target.height,
           t.pixelFormat == target.pixelFormat { return t }
        prefixes[slot] = 0
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:target.pixelFormat,
            width:target.width,height:target.height,mipmapped:false)
        d.usage = [.renderTarget,.shaderRead]
        d.storageMode = .private
        pool[slot] = target.device.makeTexture(descriptor:d)
        return pool[slot]
    }

    // Keep drawable dimensions stable through a stroke. A contact that
    // outgrows this window hands the whole path back to the chunk renderer.
    static func region(in bounds: CGRect, around point: CGPoint, pad: Bool) -> CGRect {
        guard pad else { return bounds }
        let w = min(512, bounds.width), h = min(512, bounds.height)
        let x = max(bounds.minX, min(bounds.maxX - w, floor(point.x - w / 2)))
        let y = max(bounds.minY, min(bounds.maxY - h, floor(point.y - h / 2)))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    static func contains(_ primitive: MetalInkPrimitive, zoom: CGFloat, frame: CGRect, viewport: CGRect) -> Bool {
        // Both ends of every bridge are contained in the two tip envelopes.
        let tip = primitive.centerRadii
        let radius = CGFloat(max(tip.z, tip.w)) * zoom + 2
        let box = CGRect(x: CGFloat(tip.x) * zoom - radius, y: CGFloat(tip.y) * zoom - radius,
                         width: 2 * radius, height: 2 * radius)
        return (frame.minX <= viewport.minX || box.minX >= frame.minX) &&
            (frame.minY <= viewport.minY || box.minY >= frame.minY) &&
            (frame.maxX >= viewport.maxX || box.maxX <= frame.maxX) &&
            (frame.maxY >= viewport.maxY || box.maxY <= frame.maxY)
    }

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
        return resources != nil && reserved != nil && canvas?.bounds == preparedBounds
    }

    func prepare() {
        guard resources != nil, let canvas, !canvas.bounds.isEmpty,
              canvas.window?.windowScene?.activationState == .foregroundActive else { return }
        if preparedBounds == canvas.bounds, layer.contentsScale == canvas.window?.screen.scale {
            requestDrawable()
            return
        }
        guard strokeFrame == nil else { return }
        let rect = Self.region(in: canvas.bounds, around: canvas.bounds.origin,
                               pad: UIDevice.current.userInterfaceIdiom == .pad)
        let scale = min(canvas.window?.screen.scale ?? 2, sqrt(4_194_304 / (rect.width * rect.height)))
        guard scale > 0, scale.isFinite, rect.minX.isFinite, rect.minY.isFinite else { return }
        let size = CGSize(width: ceil(rect.width * scale), height: ceil(rect.height * scale))
        guard size.width <= 8192, size.height <= 8192,
              size == layer.drawableSize || (!acquiring && !occupied.contains(true)) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preparedBounds = canvas.bounds
        if layer.frame != rect { layer.frame = rect }
        layer.contentsScale = scale
        if layer.drawableSize != size {
            reserved = nil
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
        prefixes = [0,0]
        strokeFrame = nil
        layer.isHidden = true
    }

    func draw(_ model: InkModel, dirty: Int, color: UIColor, meter: FrameMonitor? = nil) -> Bool {
        prepare()
        guard let canvas, let resources, let drawable = reserved, !canvas.bounds.isEmpty,
              canvas.bounds == preparedBounds, canvas.window?.windowScene?.activationState == .foregroundActive,
              !model.points.isEmpty,
              model.points.count <= MetalInkResources.capacity, let slot = occupied.firstIndex(of: false),
              let command = resources.queue.makeCommandBuffer() else { hide(); return false }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.resolvedColor(with: canvas.traitCollection).getRed(&r, green: &g, blue: &b, alpha: &a)
        else { hide(); return false }

        if strokeFrame == nil {
            let start = model.points[0].point
            let contact = CGPoint(x: start.x * model.zoom, y: start.y * model.zoom)
            guard contact.x.isFinite, contact.y.isFinite else { hide(); return false }
            let region = Self.region(in: canvas.bounds, around: contact, pad: UIDevice.current.userInterfaceIdiom == .pad)
            guard region.size == layer.frame.size else { hide(); return false }
            batchEnabled = UserDefaults.standard.bool(forKey:"metalBatchInk") &&
                !ProcessInfo.processInfo.isLowPowerModeEnabled && resources.compute != nil && resources.inputs.count == 2
            strokeFrame = region
            layer.frame = region
        }
        guard let frame = strokeFrame else { hide(); return false }
        // Each in-flight buffer tracks its own earliest outstanding correction.
        let start = min(model.points.count, max(0, dirty))
        for i in pending.indices { pending[i] = min(pending[i], start) }
        let first = pending[slot]
        let batch = MetalInkResources.batch(model.points.count-first,enabled:batchEnabled)
        let buffer = batch ? resources.inputs[slot] : resources.buffers[slot]
        let entries = buffer.contents().assumingMemoryBound(to: MetalInkPrimitive.self)
        var prior: InkModel.Nib?
        for i in (batch ? max(0,first-1) : first)..<model.points.count {
            let nib = model.nib(model.points[i])
            guard let primitive = MetalInkPrimitive(model, index: i, previousNib: prior, currentNib: nib, tipOnly:batch),
                  Self.contains(primitive, zoom: model.zoom, frame: frame, viewport: canvas.bounds)
            else { hide(); return false }
            entries[i] = primitive
            prior = nib
        }
        if batch && !resources.bridges(command,slot:slot,start:first,count:model.points.count) {
            hide()
            return false
        }
        pending[slot] = model.points.count

        let colorVector = SIMD4<Float>(Float(r), Float(g), Float(b), Float(a))
        var prefix: MTLTexture?
        var rendered = 0
        for i in prefixes.indices where start < prefixes[i] { prefixes[i] = 0 }
        if batchEnabled, model.points.count >= 256, resources.copyPrefix != nil,
           let image = prefixTexture(drawable.texture,slot:slot) {
            let count = ((model.points.count-32)/128)*128
            if count != prefixes[slot] {
                guard resources.encode(command,slot:slot,texture:image,view:frame,
                                       scale:layer.contentsScale,model:model,color:colorVector,through:count)
                else { hide(); return false }
                prefixes[slot] = count
            }
            rendered = count
            prefix = image
        }
        guard resources.encode(command, slot: slot, texture: drawable.texture, view: frame,
                               scale: layer.contentsScale, model: model, color: colorVector,
                               prefix:prefix,from:rendered) else {
            hide()
            return false
        }
        let token = epoch
        occupied[slot] = true
        reserved = nil
        // Simulator drawables have no presentation timestamp. GPU completion
        // cannot be counted as an actual display presentation.
        #if !targetEnvironment(simulator)
        if let meter, meter.enabled {
            let epoch = meter.sampleEpoch
            let submitted = CACurrentMediaTime()
            drawable.addPresentedHandler { [weak meter] frame in
                let elapsed = frame.presentedTime - submitted
                guard elapsed > 0 else { return }
                Task { @MainActor [weak meter] in meter?.presentedMetalFrame(after: elapsed, epoch: epoch) }
            }
        }
        #endif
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
