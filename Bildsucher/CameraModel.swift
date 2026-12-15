import AVFoundation
import CoreImage
import CoreMotion
import Vision
import SwiftUI

/// Daten zum Moment der Aufnahme, die der Editor braucht
struct EditJob: Identifiable {
    let id = UUID()
    let image: CIImage
    let meta: CaptureMeta
}

struct CaptureMeta {
    var pitch: Double?        // Grad, positiv = Kamera nach oben gekippt
    var fov: Double?          // vertikaler Bildwinkel in Grad bei Zoom 1
    var zoomFactor: Double = 1
    var look: Look = .natural
}

final class CameraModel: NSObject, ObservableObject {
    enum Param: String, CaseIterable, Identifiable {
        case iso = "ISO", shutter = "Zeit", ev = "EV", focus = "Fokus"
        var id: String { rawValue }
    }

    let session = AVCaptureSession()
    let renderer: ViewfinderRenderer?

    // Sucher
    @Published var plan: Plan?
    @Published var kind: SceneInfo.Kind?
    @Published var advice = ExposureAdvice()
    @Published var liveScore: Float?
    @Published var roll: Double = 0
    @Published var pitch: Double = 0
    @Published var flat = false
    @Published var denied = false
    @Published var job: EditJob?
    @Published var look: Look = .natural

    // Hardware
    @Published var lenses: [CGFloat] = [1, 2]
    @Published var zoom: CGFloat = 1
    @Published var manual = false
    @Published var iso: Float = 100
    @Published var shutter: Double = 1.0 / 60
    @Published var bias: Float = 0
    @Published var focus: Float = 0.5
    @Published var isoRange: ClosedRange<Float> = 32...3200
    @Published var shutterRange: ClosedRange<Double> = (1.0 / 8000)...(1.0 / 4)
    @Published var flash: AVCaptureDevice.FlashMode = .off
    @Published var applied = false

    private let photoOut = AVCapturePhotoOutput()
    private let videoOut = AVCaptureVideoDataOutput()
    private let sessionQ = DispatchQueue(label: "bildsucher.session")
    private let videoQ = DispatchQueue(label: "bildsucher.video", qos: .userInteractive)
    private let analysisQ = DispatchQueue(label: "bildsucher.analysis", qos: .userInitiated)
    private let motion = CMMotionManager()
    private var device: AVCaptureDevice?
    private var baseZoom: CGFloat = 1
    private var configured = false

    // nur auf videoQ
    private var inFlight = false
    private var lastSubmit = 0.0
    // Analyse-Zustand (nur auf analysisQ)
    private var lastAnalysis = CACurrentMediaTime()
    private var lastDetect = 0.0
    private var lastScore = 0.0
    private var scoring = false
    private var scene: SceneInfo?
    private var rawCrop: CGRect?
    private var filter = PlanFilter()
    private let sequence = VNSequenceRequestHandler()
    private var tracker: VNTrackObjectRequest?

    override init() {
        renderer = MTLCreateSystemDefaultDevice().flatMap { ViewfinderRenderer(device: $0) }
        super.init()
    }

    // MARK: Start

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { self.denied = !ok }
                if ok { self.configure() }
            }
        default:
            denied = true
        }
        startMotion()
    }

    func stop() {
        sessionQ.async { self.session.stopRunning() }
        motion.stopDeviceMotionUpdates()
    }

    private func configure() {
        sessionQ.async {
            if !self.configured {
                self.session.beginConfiguration()
                self.session.sessionPreset = .photo
                let types: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
                let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back).devices.first
                guard let d = found,
                      let input = try? AVCaptureDeviceInput(device: d),
                      self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    return
                }
                self.session.addInput(input)
                self.device = d
                if self.session.canAddOutput(self.photoOut) { self.session.addOutput(self.photoOut) }
                self.videoOut.alwaysDiscardsLateVideoFrames = true
                self.videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                self.videoOut.setSampleBufferDelegate(self, queue: self.videoQ)
                if self.session.canAddOutput(self.videoOut) { self.session.addOutput(self.videoOut) }
                if let c = self.videoOut.connection(with: .video), c.isVideoRotationAngleSupported(90) {
                    c.videoRotationAngle = 90
                }
                self.session.commitConfiguration()
                self.setupLenses(d)
                self.configured = true
            }
            self.session.startRunning()
        }
    }

    /// Physische Objektive: 0,5× Ultraweitwinkel, 1× Hauptkamera, 2× Ausschnitt, Tele
    private func setupLenses(_ d: AVCaptureDevice) {
        let sw = d.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        let hasUltra = d.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        baseZoom = hasUltra ? (sw.first ?? 1) : 1
        var list: [CGFloat] = hasUltra ? [0.5, 1, 2] : [1, 2]
        for f in sw.dropFirst(hasUltra ? 1 : 0) { list.append(f / baseZoom) }
        list = Array(Set(list.map { ($0 * 10).rounded() / 10 })).sorted()
        let fmt = d.activeFormat
        if (try? d.lockForConfiguration()) != nil {
            d.videoZoomFactor = baseZoom
            d.unlockForConfiguration()
        }
        DispatchQueue.main.async {
            self.lenses = list
            self.zoom = 1
            self.isoRange = fmt.minISO...fmt.maxISO
            self.shutterRange = max(fmt.minExposureDuration.seconds, 1.0 / 8000)...min(fmt.maxExposureDuration.seconds, 0.5)
        }
    }

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self, let g = m?.gravity else { return }
            self.flat = abs(g.z) > 0.8
            let r = atan2(g.x, -g.y) * 180 / .pi
            let p = atan2(g.z, -g.y) * 180 / .pi
            self.roll += (r - self.roll) * 0.3
            self.pitch += (p - self.pitch) * 0.3
        }
    }

    // MARK: Objektiv und Zoom

    func selectLens(_ display: CGFloat) {
        guard let d = device else { return }
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            let f = min(max(display * self.baseZoom, d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
            d.ramp(toVideoZoomFactor: f, withRate: 8)
            d.unlockForConfiguration()
            DispatchQueue.main.async { self.zoom = f / self.baseZoom }
        }
    }

    // MARK: Manuelle Steuerung

    func setManualExposure(iso newISO: Float? = nil, shutter newShutter: Double? = nil) {
        guard let d = device, d.isExposureModeSupported(.custom) else { return }
        let i = min(max(newISO ?? iso, d.activeFormat.minISO), d.activeFormat.maxISO)
        let s = min(max(newShutter ?? shutter, shutterRange.lowerBound), shutterRange.upperBound)
        iso = i; shutter = s; manual = true
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.setExposureModeCustom(duration: CMTime(seconds: s, preferredTimescale: 1_000_000), iso: i, completionHandler: nil)
            d.unlockForConfiguration()
        }
    }

    func setBias(_ v: Float) {
        guard let d = device else { return }
        bias = v
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.setExposureTargetBias(min(max(v, d.minExposureTargetBias), d.maxExposureTargetBias), completionHandler: nil)
            d.unlockForConfiguration()
        }
    }

    func setFocus(_ v: Float) {
        guard let d = device, d.isFocusModeSupported(.locked) else { return }
        focus = v; manual = true
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.setFocusModeLocked(lensPosition: v, completionHandler: nil)
            d.unlockForConfiguration()
        }
    }

    func setAuto() {
        guard let d = device else { return }
        manual = false
        bias = 0
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            d.setExposureTargetBias(0, completionHandler: nil)
            d.unlockForConfiguration()
        }
    }

    func cycleFlash() {
        let modes = photoOut.supportedFlashModes
        let order: [AVCaptureDevice.FlashMode] = [.off, .auto, .on]
        var i = (order.firstIndex(of: flash) ?? 0) + 1
        while i < order.count + 3 {
            let m = order[i % order.count]
            if modes.contains(m) || m == .off { flash = m; return }
            i += 1
        }
    }

    // MARK: Automatisch einstellen

    /// Setzt Zoom (inklusive Objektivwechsel), Fokus, Belichtung und Blitz nach dem Vorschlag
    func applySettings() {
        guard let d = device else { return }
        let p = plan, a = advice
        if a.flash && photoOut.supportedFlashModes.contains(.auto) { flash = .auto }
        manual = false
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            var target = d.videoZoomFactor
            if let p {
                let maxZoom = min(d.maxAvailableVideoZoomFactor, self.baseZoom * 10)
                target = min(max(d.videoZoomFactor * p.zoom, d.minAvailableVideoZoomFactor), maxZoom)
                d.ramp(toVideoZoomFactor: target, withRate: 6)
                // Sensor-Koordinaten liegen quer: Hochformat (x, y) → (y, 1 − x)
                let poi = CGPoint(x: p.subject.y, y: 1 - p.subject.x)
                if d.isFocusPointOfInterestSupported, d.isFocusModeSupported(.continuousAutoFocus) {
                    d.focusPointOfInterest = poi
                    d.focusMode = .continuousAutoFocus
                }
                if d.isExposurePointOfInterestSupported, d.isExposureModeSupported(.continuousAutoExposure) {
                    d.exposurePointOfInterest = poi
                    d.exposureMode = .continuousAutoExposure
                }
            } else if d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposureMode = .continuousAutoExposure
            }
            let nb = min(max(d.exposureTargetBias + a.ev, max(-2, d.minExposureTargetBias)), min(2, d.maxExposureTargetBias))
            d.setExposureTargetBias(nb, completionHandler: nil)
            d.unlockForConfiguration()
            DispatchQueue.main.async {
                self.zoom = target / self.baseZoom
                self.bias = nb
                self.applied = true
            }
        }
    }

    func resetSettings() {
        setAuto()
        selectLens(1)
        flash = .off
        applied = false
        guard let d = device else { return }
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
            if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5) }
            d.unlockForConfiguration()
        }
    }

    // MARK: Auslösen

    func capture() {
        let mode = flash
        sessionQ.async {
            let settings = AVCapturePhotoSettings()
            if self.photoOut.supportedFlashModes.contains(mode) { settings.flashMode = mode }
            if let c = self.photoOut.connection(with: .video), c.isVideoRotationAngleSupported(90) {
                c.videoRotationAngle = 90
            }
            self.photoOut.capturePhoto(with: settings, delegate: self)
        }
    }

    private func meta() -> CaptureMeta {
        var m = CaptureMeta()
        if !flat { m.pitch = pitch }
        if let d = device {
            m.fov = Double(d.activeFormat.videoFieldOfView)
            m.zoomFactor = Double(d.videoZoomFactor)
        }
        m.look = look
        return m
    }

    // MARK: Analyse (Hintergrund, gedrosselt)

    private func analyze(_ pb: CVPixelBuffer) {
        let now = CACurrentMediaTime()
        let dt = min(0.5, now - lastAnalysis)
        lastAnalysis = now
        let thermal = ProcessInfo.processInfo.thermalState
        let detectEvery = thermal == .serious || thermal == .critical ? 0.6 : 0.2

        let image = CIImage(cvPixelBuffer: pb)
        if tracker == nil || now - lastDetect > detectEvery {
            lastDetect = now
            let small = Composer.downscaled(image, maxSide: 480)
            if let info = SceneAnalyzer.analyze(small, pose: true) {
                scene = info
                rawCrop = CropEngine.ranked(info, limit: 1).first ?? Composer.full
                startTracker(info.box)
            } else {
                scene = nil
                rawCrop = nil
                tracker = nil
            }
        } else if let tb = track(pb), var info = scene {
            // Zwischen den Erkennungen folgt der Rahmen dem verfolgten Motiv
            let dx = tb.midX - info.box.midX, dy = tb.midY - info.box.midY
            info.box = tb
            info.point = CGPoint(x: info.point.x + dx, y: info.point.y + dy)
            info.joints = info.joints.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            scene = info
            if let c = rawCrop { rawCrop = CropEngine.clamp(c.offsetBy(dx: dx, dy: dy)) }
        }

        let adv = ExposureMeter.measure(pb, subject: scene?.box)
        var smoothed: Plan?
        if let c = rawCrop, let s = scene {
            smoothed = filter.update(CropEngine.plan(c, subject: s.point), dt: max(0.016, dt))
        } else {
            filter.reset()
        }

        let d = device
        let kind = scene?.kind
        DispatchQueue.main.async {
            self.plan = smoothed
            self.kind = kind
            if adv != self.advice { self.advice = adv }
            if let d, !self.manual {
                self.iso = d.iso
                self.shutter = d.exposureDuration.seconds
            }
        }

        // Die Ästhetik-KI bewertet das Sucherbild etwa einmal pro Sekunde
        if !scoring, now - lastScore > 1 {
            let small = Composer.downscaled(image, maxSide: 512)
            if let cg = Composer.ctx.createCGImage(small, from: small.extent) {
                lastScore = now
                scoring = true
                Task {
                    let s = await Aesthetics.score(cg)
                    await MainActor.run { self.liveScore = s }
                    self.analysisQ.async { self.scoring = false }
                }
            }
        }
    }

    private func startTracker(_ box: CGRect) {
        guard box.width * box.height < 0.6 else { tracker = nil; return }
        let vb = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        let req = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: vb))
        req.trackingLevel = .fast
        tracker = req
    }

    private func track(_ pb: CVPixelBuffer) -> CGRect? {
        guard let req = tracker else { return nil }
        do { try sequence.perform([req], on: pb, orientation: .up) } catch { tracker = nil; return nil }
        guard let obs = req.results?.first as? VNDetectedObjectObservation, obs.confidence > 0.3 else {
            tracker = nil
            return nil
        }
        req.inputObservation = obs
        let b = obs.boundingBox
        return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
    }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Sucher bekommt jeden Frame, die KI höchstens 15 pro Sekunde
        renderer?.push(CIImage(cvPixelBuffer: pb))
        let now = CACurrentMediaTime()
        guard !inFlight, now - lastSubmit >= 1.0 / 15 else { return }
        inFlight = true
        lastSubmit = now
        analysisQ.async {
            self.analyze(pb)
            self.videoQ.async { self.inFlight = false }
        }
    }
}

extension CameraModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let data = photo.fileDataRepresentation(),
              let img = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return }
        DispatchQueue.main.async { self.job = EditJob(image: img, meta: self.meta()) }
    }
}
