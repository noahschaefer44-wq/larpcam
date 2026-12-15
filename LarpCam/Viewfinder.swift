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
    var grid: Float = 0
    var pad: Float = 0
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
    // Profi-Anzeigen, nur im Sucher
    var peaking = false
    var peakColor = CIColor(red: 1, green: 0.84, blue: 0.04)
    var zebra = false
    var zebraLevel: Double = 0.95
    var falseColor = false
    /// Ersetzt das Live-Bild, z. B. während einer Langzeitbelichtung
    var overrideImage: CIImage? {
        get { lock.lock(); defer { lock.unlock() }; return _override }
        set { lock.lock(); _override = newValue; lock.unlock() }
    }
    private var _override: CIImage?
    private lazy var falseCube: CIFilter? = ViewfinderRenderer.makeFalseColor()
    private let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
        "inputColor0": CIColor(red: 1, green: 1, blue: 1), "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0), "inputWidth": 6
    ])?.outputImage?.transformed(by: CGAffineTransform(rotationAngle: .pi / 4))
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

    /// Fokus-Peaking, Zebra und Falschfarben
    private func assists(_ input: CIImage) -> CIImage {
        var img = input
        let e = img.extent
        if falseColor, let f = falseCube {
            f.setValue(img, forKey: kCIInputImageKey)
            img = f.outputImage ?? img
        }
        if zebra, let stripes {
            let mask = img.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": zebraLevel])
                .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: stripes.cropped(to: e)])
            img = CIImage(color: CIColor(red: 0.95, green: 0.1, blue: 0.1)).cropped(to: e)
                .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: mask])
        }
        if peaking {
            let mask = input.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 3.0])
                .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.35])
                .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 1.0])
                .cropped(to: e)
            img = CIImage(color: peakColor).cropped(to: e)
                .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: mask])
        }
        return img.cropped(to: e)
    }

    /// Falschfarben wie bei Filmkameras: Lila abgesoffen, Blau dunkel, Grün Mitte, Rosa Haut, Gelb hell, Rot ausgefressen
    static func makeFalseColor() -> CIFilter? {
        let n = 32
        var data = [Float](repeating: 0, count: n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let R = Float(r) / Float(n - 1), G = Float(g) / Float(n - 1), B = Float(b) / Float(n - 1)
            let y = 0.2126 * R + 0.7152 * G + 0.0722 * B
            var c: (Float, Float, Float)
            switch y {
            case ..<0.025: c = (0.5, 0.1, 0.7)
            case ..<0.1: c = (0.1, 0.3, 0.9)
            case 0.38..<0.48: c = (0.2, 0.75, 0.3)
            case 0.55..<0.65: c = (0.95, 0.55, 0.65)
            case 0.9..<0.97: c = (0.95, 0.85, 0.1)
            case 0.97...: c = (0.95, 0.1, 0.1)
            default: c = (y, y, y)
            }
            let i = (b * n * n + g * n + r) * 4
            data[i] = c.0; data[i + 1] = c.1; data[i + 2] = c.2; data[i + 3] = 1
        } } }
        let f = CIFilter(name: "CIColorCube")
        f?.setValue(n, forKey: "inputCubeDimension")
        f?.setValue(data.withUnsafeBufferPointer { Data(buffer: $0) }, forKey: "inputCubeData")
        return f
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable, let cb = queue.makeCommandBuffer() else { return }
        let size = view.drawableSize
        lock.lock()
        let live = frame
        let over = _override
        lock.unlock()
        let current = over ?? live

        if var img = current {
            if let lut, over == nil {
                lut.setValue(img, forKey: kCIInputImageKey)
                img = lut.outputImage ?? img
            }
            if over == nil { img = assists(img) }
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
    var grid: Int = 0
    var peaking = false
    var peakColor = CIColor(red: 1, green: 0.84, blue: 0.04)
    var zebra = false
    var zebraLevel = 0.95
    var falseColor = false
    var fps = 60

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
        u.grid = Float(grid)
        renderer.uniforms = u
        renderer.peaking = peaking
        renderer.peakColor = peakColor
        renderer.zebra = zebra
        renderer.zebraLevel = zebraLevel
        renderer.falseColor = falseColor
        if uiView.preferredFramesPerSecond != fps { uiView.preferredFramesPerSecond = fps }
        renderer.look = look
        renderer.lutID = lutID
    }
}
