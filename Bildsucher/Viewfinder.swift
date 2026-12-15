import MetalKit
import CoreImage
import SwiftUI

/// Muss zu OverlayUniforms in Shaders.metal passen
struct OverlayUniforms {
    var crop = SIMD4<Float>(0, 0, 1, 1)
    var subject = SIMD2<Float>(0.5, 0.5)
    var target = SIMD2<Float>(0.5, 0.5)
    var size = SIMD2<Float>(1, 1)
    var roll: Float = 0
    var hasPlan: Float = 0
    var scale: Float = 3
    var level: Float = 0
    var aligned: Float = 0
}

/// Sucher auf der GPU: Kamerabild + 3D-LUT über Core Image auf Metal,
/// danach Rahmen, Raster, Pfeil und Wasserwaage in einem Fragment-Shader
final class ViewfinderRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let ci: CIContext
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let lock = NSLock()
    private var frame: CIImage?
    private var lut: CIFilter?

    var uniforms = OverlayUniforms()
    var look: FilmLook = .natural {
        didSet { if look != oldValue { refreshLUT() } }
    }
    var lutID: String? {
        didSet { if lutID != oldValue { refreshLUT() } }
    }

    private func refreshLUT() {
        lut = lutID.flatMap { LUTStore.shared.filter($0) } ?? look.filter()
    }

    init?(device: MTLDevice) {
        guard let q = device.makeCommandQueue(),
              let lib = device.makeDefaultLibrary(),
              let v = lib.makeFunction(name: "overlayVertex"),
              let f = lib.makeFunction(name: "overlayFragment") else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = v
        desc.fragmentFunction = f
        let ca = desc.colorAttachments[0]!
        ca.pixelFormat = .bgra8Unorm
        ca.isBlendingEnabled = true
        ca.rgbBlendOperation = .add
        ca.alphaBlendOperation = .add
        ca.sourceRGBBlendFactor = .sourceAlpha
        ca.sourceAlphaBlendFactor = .one
        ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
        ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let p = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        self.device = device
        self.queue = q
        self.pipeline = p
        self.ci = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        super.init()
    }

    /// Wird vom Video-Thread mit jedem Frame aufgerufen
    func push(_ image: CIImage) {
        lock.lock()
        frame = image
        lock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable, let cb = queue.makeCommandBuffer() else { return }
        let size = view.drawableSize
        lock.lock()
        let current = frame
        lock.unlock()

        if var img = current {
            if let lut {
                lut.setValue(img, forKey: kCIInputImageKey)
                img = lut.outputImage ?? img
            }
            let e = img.extent
            let k = max(size.width / e.width, size.height / e.height)
            let placed = Composer.origin(img)
                .transformed(by: CGAffineTransform(scaleX: k, y: k))
                .transformed(by: CGAffineTransform(translationX: (size.width - e.width * k) / 2,
                                                   y: (size.height - e.height * k) / 2))
            let dest = CIRenderDestination(mtlTexture: drawable.texture, commandBuffer: cb)
            dest.colorSpace = colorSpace
            _ = try? ci.startTask(toRender: placed, to: dest)
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = current == nil ? .clear : .load
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: pass) {
            var u = uniforms
            u.size = SIMD2<Float>(Float(size.width), Float(size.height))
            u.scale = Float(view.contentScaleFactor)
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentBytes(&u, length: MemoryLayout<OverlayUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        cb.present(drawable)
        cb.commit()
    }
}

struct MetalViewfinder: UIViewRepresentable {
    let renderer: ViewfinderRenderer
    let plan: Plan?
    let roll: Double
    let showLevel: Bool
    let look: FilmLook
    let lutID: String?
    let aligned: Bool

    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: renderer.device)
        v.colorPixelFormat = .bgra8Unorm
        v.framebufferOnly = false
        v.preferredFramesPerSecond = 60
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        v.delegate = renderer
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        var u = renderer.uniforms
        if let p = plan {
            u.hasPlan = 1
            u.crop = SIMD4<Float>(Float(p.crop.minX), Float(p.crop.minY), Float(p.crop.width), Float(p.crop.height))
            u.subject = SIMD2<Float>(Float(p.subject.x), Float(p.subject.y))
            u.target = SIMD2<Float>(Float(p.target.x), Float(p.target.y))
        } else {
            u.hasPlan = 0
        }
        u.roll = Float(roll)
        u.level = showLevel ? 1 : 0
        u.aligned = aligned ? 1 : 0
        renderer.uniforms = u
        renderer.look = look
        renderer.lutID = lutID
    }
}
