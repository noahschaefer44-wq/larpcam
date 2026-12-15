import AVFoundation
import CoreImage
import CoreMotion
import Vision
import SwiftUI

final class CameraModel: NSObject, ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case auto = "Auto", frame = "Rahmen", pose = "Pose"
        var id: String { rawValue }
    }
    enum Param: String, CaseIterable, Identifiable {
        case ev = "Belichtung", iso = "ISO", shutter = "Zeit", focus = "Fokus", look = "Look"
        var id: String { rawValue }
    }

    let session = AVCaptureSession()
    let renderer: ViewfinderRenderer?
    let library = LibraryStore.shared

    // Sucher
    @Published var mode: Mode = .auto
    @Published var aspect: AspectRatio = .r3x4
    @Published var plan: Plan?
    @Published var userFrame: CGRect?
    @Published var personBox: CGRect?
    @Published var pose: Pose? = PoseLibrary.all.first
    @Published var poseResult: PoseMatcher.Result?
    @Published var advice = ExposureAdvice()
    @Published var liveScore: Float?
    @Published var roll: Double = 0
    @Published var pitch: Double = 0
    @Published var flat = false
    @Published var aligned = false
    @Published var denied = false
    @Published var look: FilmLook = .natural
    @Published var lut: String?
    /// Die KI findet hier kein lohnendes Motiv
    @Published var weakScene = false
    @Published var adviceMutedUntil = Date.distantPast
    @Published var job: LibraryItem?
    @Published var busyCapture = false

    // Hardware
    @Published var front = false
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
    @Published var rawSupported = false
    @Published var raw = false

    private let photoOut = AVCapturePhotoOutput()
    private let videoOut = AVCaptureVideoDataOutput()
    private let sessionQ = DispatchQueue(label: "bildsucher.session", qos: .userInitiated)
    private let videoQ = DispatchQueue(label: "bildsucher.video", qos: .userInteractive)
    private let analysisQ = DispatchQueue(label: "bildsucher.analysis", qos: .utility)
    private let motion = CMMotionManager()
    private var device: AVCaptureDevice?
    private var input: AVCaptureDeviceInput?
    private var baseZoom: CGFloat = 1
    private var configured = false

    // nur auf videoQ
    private var inFlight = false
    private var lastSubmit = 0.0

    // nur auf analysisQ
    private var lastAnalysis = CACurrentMediaTime()
    private var lastDetect = 0.0
    private var lastScore = 0.0
    private var scoring = false
    private var scene: SceneInfo?
    private var rawCrop: CGRect?
    private var frameRect: CGRect?
    private var filter = PlanFilter()
    private let sequence = VNSequenceRequestHandler()
    private var tracker: VNTrackObjectRequest?
    private var trackingFrame = false
    private var vis = Composer.full
    private var wantedFrame: CGRect??
    private var currentPose: Pose?
    private var cropScore: CGFloat = -10
    private var lowStreak = 0
    private var highStreak = 0

    // Aufnahme
    private var rawData: Data?
    private var processedData: Data?
    private var pendingMeta: (EditParams, Date)?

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
        setAspect(aspect)
        setPose(pose)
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
                self.attachDevice(front: false)
                if self.session.canAddOutput(self.photoOut) { self.session.addOutput(self.photoOut) }
                self.photoOut.maxPhotoQualityPrioritization = .quality
                self.videoOut.alwaysDiscardsLateVideoFrames = true
                self.videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                self.videoOut.setSampleBufferDelegate(self, queue: self.videoQ)
                if self.session.canAddOutput(self.videoOut) { self.session.addOutput(self.videoOut) }
                self.orientConnections()
                self.session.commitConfiguration()
                self.afterDeviceChange()
                self.configured = true
            }
            self.session.startRunning()
        }
    }

    private func attachDevice(front: Bool) {
        if let i = input { session.removeInput(i) }
        let types: [AVCaptureDevice.DeviceType] = front
            ? [.builtInTrueDepthCamera, .builtInWideAngleCamera]
            : [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: front ? .front : .back).devices.first
        guard let d = found, let i = try? AVCaptureDeviceInput(device: d), session.canAddInput(i) else { return }
        session.addInput(i)
        input = i
        device = d
    }

    private func orientConnections() {
        for c in [videoOut.connection(with: .video), photoOut.connection(with: .video)].compactMap({ $0 }) {
            if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            if c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = device?.position == .front
            }
        }
    }

    /// Objektive: 0,5× Ultraweitwinkel, 1× Hauptkamera, 2× Ausschnitt, Tele
    private func afterDeviceChange() {
        guard let d = device else { return }
        let sw = d.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        let hasUltra = d.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        baseZoom = hasUltra ? (sw.first ?? 1) : 1
        var list: [CGFloat] = d.position == .front ? [1] : (hasUltra ? [0.5, 1, 2] : [1, 2])
        for f in sw.dropFirst(hasUltra ? 1 : 0) { list.append(f / baseZoom) }
        list = Array(Set(list.map { ($0 * 10).rounded() / 10 })).sorted()
        if (try? d.lockForConfiguration()) != nil {
            d.videoZoomFactor = baseZoom
            d.unlockForConfiguration()
        }
        let fmt = d.activeFormat
        let proraw = photoOut.isAppleProRAWSupported
        photoOut.isAppleProRAWEnabled = proraw && raw
        let isFront = d.position == .front
        DispatchQueue.main.async {
            self.lenses = list
            self.zoom = 1
            self.front = isFront
            self.rawSupported = proraw
            if !proraw { self.raw = false }
            self.isoRange = fmt.minISO...fmt.maxISO
            self.shutterRange = max(fmt.minExposureDuration.seconds, 1.0 / 8000)...min(fmt.maxExposureDuration.seconds, 0.5)
        }
    }

    func switchCamera() {
        let toFront = !front
        clearFrame()
        sessionQ.async {
            self.session.beginConfiguration()
            self.attachDevice(front: toFront)
            self.orientConnections()
            self.session.commitConfiguration()
            self.afterDeviceChange()
        }
    }

    func toggleRAW() {
        guard rawSupported else { return }
        raw.toggle()
        let on = raw
        sessionQ.async { self.photoOut.isAppleProRAWEnabled = on && self.photoOut.isAppleProRAWSupported }
    }

    func setAspect(_ a: AspectRatio) {
        aspect = a
        let v = a.visible(in: 3.0 / 4.0)
        clearFrame()
        analysisQ.async { self.vis = v; self.filter.reset() }
    }

    func setPose(_ p: Pose?) {
        pose = p
        poseResult = nil
        analysisQ.async { self.currentPose = p }
    }

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 60
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self, let g = m?.gravity else { return }
            self.flat = abs(g.z) > 0.8
            let r = atan2(g.x, -g.y) * 180 / .pi
            let p = atan2(g.z, -g.y) * 180 / .pi
            self.roll += (r - self.roll) * 0.25
            self.pitch += (p - self.pitch) * 0.25
            self.updateAligned()
        }
    }

    // MARK: Eigener Rahmen

    /// Rahmen im Sucher setzen (normalisiert im sichtbaren Bereich). Wird danach verfolgt.
    func setFrame(_ r: CGRect) {
        userFrame = r
        plan = CropEngine.plan(r, subject: CGPoint(x: r.midX, y: r.midY))
        analysisQ.async { self.wantedFrame = .some(r) }
    }

    func clearFrame() {
        userFrame = nil
        analysisQ.async { self.wantedFrame = .some(nil) }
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

    /// Nächstes echtes Objektiv zur Zielvergrößerung, falls es nah genug liegt
    func lens(near target: CGFloat) -> CGFloat? {
        guard let best = lenses.min(by: { abs($0 - target) < abs($1 - target) }) else { return nil }
        return abs(best - target) / max(0.1, target) < 0.15 && abs(best - zoom) > 0.05 ? best : nil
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

    /// EV-Empfehlung mit einem Tipp übernehmen
    func applyAdvice() {
        adviceMutedUntil = Date().addingTimeInterval(4)
        setBias(max(-2, min(2, bias + advice.ev)))
        if advice.flash && photoOut.supportedFlashModes.contains(.auto) { flash = .auto }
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

    /// Fokus und Belichtung auf einen Punkt im Sucher (normalisiert im sichtbaren Bereich)
    func focusTap(at p: CGPoint) {
        guard let d = device else { return }
        let v = aspect.visible(in: 3.0 / 4.0)
        var fx = v.minX + p.x * v.width
        let fy = v.minY + p.y * v.height
        if front { fx = 1 - fx }
        let poi = CGPoint(x: fy, y: 1 - fx)
        manual = false
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusPointOfInterestSupported, d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusPointOfInterest = poi
                d.focusMode = .continuousAutoFocus
            }
            if d.isExposurePointOfInterestSupported, d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposurePointOfInterest = poi
                d.exposureMode = .continuousAutoExposure
            }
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
        while i < order.count * 2 {
            let m = order[i % order.count]
            if m == .off || modes.contains(m) { flash = m; return }
            i += 1
        }
    }

    /// Setzt Zoom samt Objektiv, Fokus, Belichtung und Blitz nach dem Vorschlag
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
            }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            let nb = min(max(d.exposureTargetBias + a.ev, max(-2, d.minExposureTargetBias)), min(2, d.maxExposureTargetBias))
            d.setExposureTargetBias(nb, completionHandler: nil)
            d.unlockForConfiguration()
            DispatchQueue.main.async {
                self.zoom = target / self.baseZoom
                self.bias = nb
            }
        }
    }

    // MARK: Ausrichtung mit Hysterese

    /// Wie nah der Sucher am Vorschlag ist, 0 bis 1
    var alignScore: Double {
        var s = 1.0
        if let p = plan {
            let d = hypot(Double(p.crop.midX - 0.5), Double(p.crop.midY - 0.5))
            s -= d * 5
            s -= max(0, Double(p.zoom) - 1) * 1.2
        }
        if !flat { s -= max(0, abs(roll) - 1) * 0.08 }
        if mode == .pose {
            s = min(s, poseResult?.score ?? 0)
        }
        return max(0, min(1, s))
    }

    private func updateAligned() {
        let s = alignScore
        let ready = plan != nil || mode == .pose
        if !aligned && ready && s >= 0.85 { aligned = true }
        else if aligned && (s < 0.78 || !ready) { aligned = false }
    }

    // MARK: Auslösen

    func capture() {
        guard !busyCapture else { return }
        busyCapture = true
        let mode = flash
        let useRaw = raw
        var params = EditParams()
        params.aspect = aspect
        params.apply(look)
        params.lut = lut
        if !flat, abs(pitch) >= 1.5, abs(pitch) <= 20, !front { params.keystone = pitch }
        if let d = device {
            params.fov = Double(d.activeFormat.videoFieldOfView)
            params.zoomFactor = Double(d.videoZoomFactor)
        }
        let date = Date()
        sessionQ.async {
            self.rawData = nil
            self.processedData = nil
            self.pendingMeta = (params, date)
            var settings = AVCapturePhotoSettings()
            if useRaw, self.photoOut.isAppleProRAWEnabled,
               let fmt = self.photoOut.availableRawPhotoPixelFormatTypes.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) {
                let processed: [String: Any]? = self.photoOut.availablePhotoCodecTypes.contains(.hevc) ? [AVVideoCodecKey: AVVideoCodecType.hevc] : nil
                settings = AVCapturePhotoSettings(rawPixelFormatType: fmt, processedFormat: processed)
            } else if self.photoOut.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            }
            if self.photoOut.supportedFlashModes.contains(mode) { settings.flashMode = mode }
            settings.photoQualityPrioritization = .balanced
            self.orientConnections()
            self.photoOut.capturePhoto(with: settings, delegate: self)
        }
    }

    // MARK: Analyse (Hintergrund, gedrosselt)

    private func toFull(_ r: CGRect) -> CGRect {
        CGRect(x: vis.minX + r.minX * vis.width, y: vis.minY + r.minY * vis.height, width: r.width * vis.width, height: r.height * vis.height)
    }
    private func toVis(_ r: CGRect) -> CGRect {
        CGRect(x: (r.minX - vis.minX) / vis.width, y: (r.minY - vis.minY) / vis.height, width: r.width / vis.width, height: r.height / vis.height)
    }

    private func analyze(_ pb: CVPixelBuffer) {
        let now = CACurrentMediaTime()
        let dt = min(0.5, now - lastAnalysis)
        lastAnalysis = now
        let thermal = ProcessInfo.processInfo.thermalState
        let detectEvery = thermal == .serious || thermal == .critical ? 0.6 : 0.25

        if let w = wantedFrame {
            wantedFrame = nil
            frameRect = w
            filter.reset()
            if let r = w { startTracker(toFull(r)); trackingFrame = true } else { tracker = nil; trackingFrame = false }
        }

        let image = CIImage(cvPixelBuffer: pb)
        let visImage = Composer.crop(image, vis)

        if now - lastDetect > detectEvery || (tracker == nil && frameRect == nil) {
            lastDetect = now
            let small = Composer.downscaled(visImage, maxSide: 480)
            scene = SceneAnalyzer.analyze(small, pose: true)
            if frameRect == nil {
                if let info = scene {
                    rawCrop = choose(info)
                    startTracker(toFull(info.box))
                    trackingFrame = false
                } else {
                    rawCrop = nil
                    cropScore = -10
                    tracker = nil
                }
            }
        } else if let tb = track(pb) {
            let vb = toVis(tb)
            if trackingFrame, let f = frameRect {
                let moved = CGRect(x: vb.midX - f.width / 2, y: vb.midY - f.height / 2, width: f.width, height: f.height)
                frameRect = moved
            } else if var info = scene {
                let dx = vb.midX - info.box.midX, dy = vb.midY - info.box.midY
                info.box = vb
                info.point = CGPoint(x: info.point.x + dx, y: info.point.y + dy)
                info.named = info.named.mapValues { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                scene = info
                if let c = rawCrop { rawCrop = CropEngine.clamp(c.offsetBy(dx: dx, dy: dy)) }
            }
        }

        let adv = ExposureMeter.measure(pb, subject: scene.map { toFull($0.box) })
        var smoothed: Plan?
        if let f = frameRect {
            smoothed = filter.update(CropEngine.plan(f, subject: CGPoint(x: f.midX, y: f.midY)), dt: max(0.016, dt), clampCrop: false)
        } else if let c = rawCrop, let s = scene {
            smoothed = filter.update(CropEngine.plan(c, subject: s.point), dt: max(0.016, dt), clampCrop: true)
        } else {
            filter.reset()
        }
        let personBox = scene.flatMap { $0.kind == .object ? nil : $0.box }
        let poseRes = currentPose.flatMap { p in scene.flatMap { PoseMatcher.match(p, live: $0.named) } }
        let currentFrame = frameRect

        let d = device
        DispatchQueue.main.async {
            self.plan = self.weakScene && self.userFrame == nil ? nil : smoothed
            if self.userFrame != nil, let f = currentFrame { self.userFrame = f }
            self.personBox = personBox
            if self.mode == .pose { self.poseResult = poseRes }
            if adv != self.advice { self.advice = adv }
            if let d, !self.manual {
                self.iso = d.iso
                self.shutter = d.exposureDuration.seconds
            }
            self.updateAligned()
        }

        // Ästhetik-Bewertung des Sucherbilds etwa einmal pro Sekunde
        if !scoring, now - lastScore > 1 {
            let small = Composer.downscaled(visImage, maxSide: 512)
            if let cg = Composer.ctx.createCGImage(small, from: small.extent) {
                lastScore = now
                scoring = true
                let hasPerson = scene.map { $0.kind != .object } ?? false
                let hasSubject = scene != nil
                Task {
                    let r = await Aesthetics.evaluate(cg)
                    self.analysisQ.async {
                        self.scoring = false
                        // Schwache Szene: niedrige Wertung mehrmals hintereinander, kein Mensch im Bild
                        let s = r?.score ?? 0
                        if !hasPerson && (s < -0.2 || !hasSubject) { self.lowStreak += 1; self.highStreak = 0 }
                        else if s > -0.05 || hasPerson { self.highStreak += 1; self.lowStreak = 0 }
                        let weak: Bool? = self.lowStreak >= 2 ? true : (self.highStreak >= 1 ? false : nil)
                        DispatchQueue.main.async {
                            self.liveScore = r?.score
                            if let weak, weak != self.weakScene { self.weakScene = weak }
                        }
                    }
                }
            }
        }
    }

    /// Wählt den Ausschnitt mit Hysterese: Ein neuer Vorschlag ersetzt den alten nur,
    /// wenn er deutlich besser ist. Ist das aktuelle Bild schon fast so gut, bleibt es ganz.
    private func choose(_ info: SceneInfo) -> CGRect {
        let best = CropEngine.ranked(info, limit: 1).first ?? Composer.full
        let bestScore = CropEngine.score(best, info)
        let fullScore = CropEngine.score(Composer.full, info)
        if fullScore >= bestScore - 0.12 {
            cropScore = fullScore
            return Composer.full
        }
        if let current = rawCrop {
            let cur = CropEngine.score(current, info)
            if cur > -9 && bestScore < cur + 0.15 {
                cropScore = cur
                return current
            }
        }
        cropScore = bestScore
        return best
    }

    private func startTracker(_ full: CGRect) {
        let box = full.intersection(Composer.full)
        guard !box.isNull, box.width * box.height < 0.7, box.width > 0.02 else { tracker = nil; return }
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
        // Der Sucher bekommt jeden Frame, die KI höchstens 12 pro Sekunde
        renderer?.push(CIImage(cvPixelBuffer: pb))
        let now = CACurrentMediaTime()
        guard !inFlight, now - lastSubmit >= 1.0 / 12 else { return }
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
        guard let data = photo.fileDataRepresentation() else { return }
        if photo.isRawPhoto { rawData = data } else { processedData = data }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        let rawD = rawData, proc = processedData
        guard let meta = pendingMeta, let original = rawD ?? proc else {
            DispatchQueue.main.async { self.busyCapture = false }
            return
        }
        var params = meta.0
        let date = meta.1
        if let p = proc, let img = CIImage(data: p) {
            params.info = ShotInfo(properties: img.properties, date: date)
        } else {
            params.info.date = date
        }
        DispatchQueue.main.async {
            let item = self.library.add(original: original, raw: rawD != nil, processed: rawD != nil ? proc : nil, params: params)
            self.busyCapture = false
            self.job = item
        }
    }
}
