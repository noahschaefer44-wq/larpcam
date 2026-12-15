import AVFoundation
import CoreImage
import CoreMotion
import Vision
import SwiftUI

final class CameraModel: NSObject, ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case auto = "Auto", pose = "Rollen"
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
    /// Zustand der Führung, wie bei Framed: scannen, Rahmen festlegen, hinführen
    enum Guide: Equatable { case idle, scanning, guiding, reached, weak, lost }
    @Published var guide: Guide = .idle
    /// Fortschritt des automatischen Auslösens, 0 bis 1
    @Published var autoShot: Double = 0
    /// Die KI findet hier kein lohnendes Motiv
    @Published var weakScene = false
    @Published var adviceMutedUntil = Date.distantPast
    @Published var job: LibraryItem?
    /// Zielpose, auf die erkannte Person gelegt (Sucher-Koordinaten)
    @Published var ghost: [String: CGPoint]?
    @Published var hints: [PoseFit.Hint] = []
    /// Selbstauslöser in Sekunden: 0, 3 oder 10
    @Published var timer = 0
    @Published var countdown: Int?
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
    private let sessionQ = DispatchQueue(label: "larpcam.session", qos: .userInitiated)
    private let videoQ = DispatchQueue(label: "larpcam.video", qos: .userInteractive)
    private let analysisQ = DispatchQueue(label: "larpcam.analysis", qos: .utility)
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
    private var lastScore = 0.0
    private var scoring = false
    private var scene: SceneInfo?
    private var frameRect: CGRect?
    private var filter = PlanFilter()
    private let sequence = VNSequenceRequestHandler()
    private var tracker: VNTrackObjectRequest?
    private var vis = Composer.full
    private var wantedFrame: CGRect??
    private var currentPose: Pose?
    private var lowStreak = 0
    private var highStreak = 0
    private var scanRequested = false
    private var scanFrames: [CIImage] = []
    private var lastLostFrame: CGRect?
    private var visAspect: CGFloat = 0.75
    private var ghostCurrent: [String: CGPoint]?
    private var ghostTarget: PoseFit.Fit?
    private var running = false
    // Serienbild
    private var burstTarget = 1
    private var shots: [(raw: Data?, processed: Data?)] = []
    private var guideState: Guide = .idle
    private var lastPoseScan = 0.0
    private var steadySince: Date?
    private var movingSince: Date?
    private var reachedSince: Date?
    private var zoomingUntil = Date.distantPast
    private var cooldownUntil = Date.distantPast
    let settings = AppSettings.shared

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
        setAspect(settings.defaultAspect)
        setPose(pose)
    }

    /// Kamera anhalten, solange Editor oder Bibliothek offen sind: spart Akku und Wärme
    func pause() {
        sessionQ.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    func resume() {
        guard !denied else { return }
        sessionQ.async { if self.configured && !self.session.isRunning { self.session.startRunning() } }
    }

    func cycleTimer() {
        timer = timer == 0 ? 3 : (timer == 3 ? 10 : 0)
    }

    /// Auslöser: mit Selbstauslöser erst herunterzählen
    func trigger() {
        guard !busyCapture else { return }
        if countdown != nil { countdown = nil; return }
        guard timer > 0 else { capture(); return }
        countdown = timer
        tickCountdown()
    }

    private func tickCountdown() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard let c = self.countdown else { return }
            if c <= 1 {
                self.countdown = nil
                self.capture()
            } else {
                self.countdown = c - 1
                if self.settings.haptics { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
                self.tickCountdown()
            }
        }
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
        let ar = a.value
        analysisQ.async { self.vis = v; self.visAspect = ar; self.filter.reset() }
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
            guard let self, let m else { return }
            let g = m.gravity
            self.flat = abs(g.z) > 0.8
            let r = atan2(g.x, -g.y) * 180 / .pi
            let p = atan2(g.z, -g.y) * 180 / .pi
            self.roll += (r - self.roll) * 0.25
            self.pitch += (p - self.pitch) * 0.25
            let rate = m.rotationRate
            let speed = sqrt(rate.x * rate.x + rate.y * rate.y + rate.z * rate.z)
            self.motionTick(speed: speed)
            self.updateAligned()
        }
    }

    // MARK: Eigener Rahmen

    /// Rahmen im Sucher setzen (normalisiert im sichtbaren Bereich). Wird danach verfolgt.
    func setFrame(_ r: CGRect) {
        userFrame = r
        plan = guidePlan(r)
        guide = .guiding
        analysisQ.async { self.wantedFrame = .some(r); self.guideState = .guiding }
    }

    func clearFrame() {
        userFrame = nil
        plan = nil
        guide = .idle
        analysisQ.async { self.wantedFrame = .some(nil); self.guideState = .idle }
    }

    /// Szene neu scannen: die KI wählt das beste Bild und legt einen festen Rahmen darauf
    func scan() {
        guard userFrame == nil else { return }
        userFrame = nil
        guide = .scanning
        weakScene = false
        analysisQ.async { self.scanRequested = true; self.guideState = .scanning }
    }

    /// Anzeige: Kreis in der Bildmitte, Pfeil zur Mitte des Rahmens
    func guidePlan(_ r: CGRect) -> Plan {
        Plan(crop: r, subject: CGPoint(x: 0.5, y: 0.5), target: CGPoint(x: r.midX, y: r.midY))
    }

    /// Bewegung des iPhones: Stillhalten startet den Scan, starkes Bewegen beendet ein erreichtes Ziel
    private func motionTick(speed: Double) {
        let now = Date()
        if speed < 0.12 {
            movingSince = nil
            if steadySince == nil { steadySince = now }
        } else {
            steadySince = nil
            if speed > 0.6 && movingSince == nil { movingSince = now }
        }
        if settings.autoScan, userFrame == nil, now > cooldownUntil, countdown == nil,
           guide == .idle || guide == .lost || guide == .weak,
           let st = steadySince, now.timeIntervalSince(st) > (guide == .weak ? 2.5 : 0.8) {
            steadySince = nil
            scan()
        }
        if guide == .reached, let mv = movingSince, now.timeIntervalSince(mv) > 0.6 {
            movingSince = nil
            plan = nil
            guide = .idle
            analysisQ.async { self.guideState = .idle; self.frameRect = nil; self.tracker = nil }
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

    /// Wie nah der Sucher am Rahmen ist, 0 bis 1
    var alignScore: Double {
        var s = 1.0
        if let p = plan {
            let d = hypot(Double(p.crop.midX - 0.5), Double(p.crop.midY - 0.5))
            s -= d * 5
            s -= max(0, Double(p.zoom) - 1) * 1.2
        }
        if !flat { s -= max(0, abs(roll) - 1) * 0.08 }
        if mode == .pose { s = min(s, poseResult?.score ?? 0) }
        return max(0, min(1, s))
    }

    private func updateAligned() {
        let ready = guide == .reached || guide == .guiding || mode == .pose
        let s = guide == .reached ? max(alignScore, 0.9) : alignScore
        if !aligned && ready && s >= 0.85 { aligned = true }
        else if aligned && (s < 0.78 || !ready) { aligned = false }

        // Automatisch auslösen, wenn alles eine Weile passt
        if settings.autoCapture && aligned && !busyCapture && Date() > cooldownUntil {
            if reachedSince == nil { reachedSince = Date() }
            let t = Date().timeIntervalSince(reachedSince!)
            autoShot = min(1, t / 1.2)
            if t >= 1.2 {
                reachedSince = nil
                autoShot = 0
                cooldownUntil = Date().addingTimeInterval(2.5)
                capture()
            }
        } else {
            reachedSince = nil
            if autoShot != 0 { autoShot = 0 }
        }
    }

    // MARK: Auslösen

    func capture() {
        guard !busyCapture else { return }
        busyCapture = true
        let flashSetting = flash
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
        let burst = mode == .pose && settings.burst ? 4 : 1
        let flashMode = burst > 1 ? AVCaptureDevice.FlashMode.off : flashSetting
        sessionQ.async {
            self.rawData = nil
            self.processedData = nil
            self.shots = []
            self.burstTarget = burst
            self.pendingMeta = (params, date)
            for i in 0..<burst {
                self.sessionQ.asyncAfter(deadline: .now() + Double(i) * 0.22) {
                    self.shoot(raw: useRaw && burst == 1, flash: flashMode)
                }
            }
        }
    }

    private func shoot(raw useRaw: Bool, flash mode: AVCaptureDevice.FlashMode) {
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

        if let w = wantedFrame {
            wantedFrame = nil
            frameRect = w
            filter.reset()
            if let r = w { startTracker(toFull(r)) } else { tracker = nil }
        }

        let image = CIImage(cvPixelBuffer: pb)
        let visImage = Composer.crop(image, vis)

        // 1 Scan: einmal das beste Bild suchen und festhalten
        if scanRequested {
            scanFrames.append(Composer.downscaled(visImage, maxSide: 512))
            if scanFrames.count >= 3 {
                scanRequested = false
                let frames = scanFrames
                scanFrames = []
                runScan(frames)
            }
        }

        // 2 Rahmen verfolgen, ohne neu zu wählen
        var state = guideState
        if state == .guiding, frameRect != nil {
            if let tb = track(pb) {
                let vb = toVis(tb)
                let side = (vb.width + vb.height) / 2
                frameRect = CGRect(x: vb.midX - side / 2, y: vb.midY - side / 2, width: side, height: side)
            } else {
                // Rahmen verloren: an der letzten Stelle neu suchen
                lastLostFrame = frameRect
                frameRect = nil
                filter.reset()
                if settings.autoScan {
                    state = .scanning
                    scanRequested = true
                    scanFrames = []
                } else {
                    state = .lost
                }
            }
        }

        // 3 Motiv für Pose und Belichtung, seltener
        let thermal = ProcessInfo.processInfo.thermalState
        let every = thermal == .serious || thermal == .critical ? 1.0 : (currentPose != nil ? 0.15 : 0.4)
        if now - lastPoseScan > every {
            lastPoseScan = now
            scene = SceneAnalyzer.analyze(Composer.downscaled(visImage, maxSide: 480), pose: currentPose != nil)
        }

        var smoothed: Plan?
        if state == .guiding, let f = frameRect {
            let p = filter.update(CropEngine.plan(f, subject: CGPoint(x: f.midX, y: f.midY)), dt: max(0.016, dt), clampCrop: false)
            smoothed = guidePlan(p.crop)
            // Ziel erreicht: Rahmen füllt das Bild
            let c = p.crop
            if abs(c.midX - 0.5) < 0.035 && abs(c.midY - 0.5) < 0.035 && c.width > 0.9 {
                state = .reached
                frameRect = nil
                tracker = nil
                smoothed = guidePlan(Composer.full)
            }
        } else if state == .reached {
            smoothed = guidePlan(Composer.full)
        }
        guideState = state

        let adv = ExposureMeter.measure(pb, subject: scene.map { toFull($0.box) })
        let personBox = scene.flatMap { $0.kind == .object ? nil : $0.box }
        let ar = visAspect
        let poseRes = currentPose.flatMap { p in scene.flatMap { PoseMatcher.match(p, live: $0.named, aspect: ar) } }
        // Zielpose auf die Person legen und weich dorthin morphen
        var ghostOut: [String: CGPoint]?
        var hintsOut: [PoseFit.Hint] = []
        if let p = currentPose, let named = scene?.named, let fit = PoseFit.fit(p, live: named, aspect: ar) {
            ghostTarget = fit
            let start = ghostCurrent ?? p.joints.mapValues { CGPoint(x: 0.5 + ($0.x - 0.5) * 0.74 / ar, y: 0.14 + $0.y * 0.74) }
            ghostCurrent = PoseFit.lerp(start, fit.joints, 0.3)
            ghostOut = ghostCurrent
            hintsOut = fit.hints
        } else {
            ghostTarget = nil
            ghostCurrent = nil
        }
        let currentFrame = frameRect
        let d = device
        DispatchQueue.main.async {
            if self.guide != .scanning || state == .weak || state == .guiding || state == .reached {
                if state != self.guide { self.guide = state }
            }
            self.plan = smoothed
            if self.userFrame != nil {
                if let f = currentFrame { self.userFrame = f } else if state != .guiding { self.userFrame = nil }
            }
            self.personBox = personBox
            if self.mode == .pose {
                self.poseResult = poseRes
                self.ghost = ghostOut
                self.hints = hintsOut
            } else if self.ghost != nil {
                self.ghost = nil
                self.hints = []
            }
            if adv != self.advice { self.advice = adv }
            if let d, !self.manual {
                self.iso = d.iso
                self.shutter = d.exposureDuration.seconds
            }
            self.autoZoomIfCentered()
            self.updateAligned()
        }

        // Live-Bildwertung etwa einmal pro Sekunde
        if !scoring, now - lastScore > 1 {
            let small = Composer.downscaled(visImage, maxSide: 512)
            if let cg = Composer.ctx.createCGImage(small, from: small.extent) {
                lastScore = now
                scoring = true
                Task {
                    let r = await Aesthetics.evaluate(cg)
                    await MainActor.run { self.liveScore = r?.score }
                    self.analysisQ.async { self.scoring = false }
                }
            }
        }
    }

    /// Wie bei Framed: alle Motive finden, für jedes die besten Ausschnitte bilden,
    /// von der KI bewerten lassen und das beste als festen Rahmen setzen
    private func runScan(_ frames: [CIImage]) {
        guard let small = frames.last else { return }
        // Motive aus drei Bildern: nur was in mindestens zwei davon auftaucht, gilt als stabil
        let all = frames.map { SceneAnalyzer.subjects($0) }
        let latest = all.last ?? []
        let stable = latest.filter { s in
            all.dropLast().contains { other in other.contains { SceneAnalyzer.iou($0.box, s.box) > 0.3 } }
        }
        let subjects = stable.isEmpty ? latest : stable
        let near = lastLostFrame
        lastLostFrame = nil
        guard let fullCG = Composer.ctx.createCGImage(small, from: small.extent) else { return }
        let fullScore = Aesthetics.evaluateSync(fullCG)

        var cands: [(CGRect, CGFloat, Bool)] = []
        for s in subjects {
            for c in CropEngine.ranked(s, limit: 3) where !cands.contains(where: { SceneAnalyzer.iou($0.0, c) > 0.85 }) {
                cands.append((c, CropEngine.score(c, s), s.kind != .object))
            }
        }
        cands = Array(cands.sorted { $0.1 > $1.1 }.prefix(8))

        var best: (CGRect, Float, Bool)?
        if let top = cands.first?.1 {
            for (c, rule, person) in cands {
                let cropped = Composer.crop(small, c)
                guard let cg = Composer.ctx.createCGImage(cropped, from: cropped.extent),
                      let r = Aesthetics.evaluateSync(cg) else { continue }
                var total = r.score + Float(max(-2, rule - top)) * 0.15
                if let n = near, SceneAnalyzer.iou(n, c) > 0.3 { total += 0.15 }
                if best == nil || total > best!.1 { best = (c, total, person) }
            }
        }

        let hasPerson = subjects.contains { $0.kind != .object }
        let full = fullScore?.score ?? 0
        var state: Guide
        var frame: CGRect?
        if subjects.isEmpty || (!hasPerson && max(full, best?.1 ?? -1) < -0.25) || (fullScore?.utility == true && !hasPerson) {
            state = .weak
        } else if let b = best, b.1 > full + 0.05 {
            state = .guiding
            frame = b.0
        } else {
            state = .reached
        }

        guideState = state
        frameRect = frame
        filter.reset()
        if let f = frame { startTracker(toFull(f)) } else { tracker = nil }
        DispatchQueue.main.async {
            self.guide = state
            self.weakScene = state == .weak
            self.plan = frame.map { self.guidePlan($0) } ?? (state == .reached ? self.guidePlan(Composer.full) : nil)
            if state == .reached && self.settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
    }

    /// Steht der Rahmen mittig, zoomt die Kamera selbst hinein
    private func autoZoomIfCentered() {
        guard settings.autoZoom, guide == .guiding, let p = plan, Date() > zoomingUntil, let d = device else { return }
        let c = p.crop
        guard abs(c.midX - 0.5) < 0.05, abs(c.midY - 0.5) < 0.05, c.width < 0.88 else { return }
        zoomingUntil = Date().addingTimeInterval(1.5)
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            let maxZoom = min(d.maxAvailableVideoZoomFactor, self.baseZoom * 10)
            let target = min(max(d.videoZoomFactor / max(0.1, c.width), d.minAvailableVideoZoomFactor), maxZoom)
            d.ramp(toVideoZoomFactor: target, withRate: 3)
            d.unlockForConfiguration()
            DispatchQueue.main.async { self.zoom = target / self.baseZoom }
        }
    }

    private func startTracker(_ full: CGRect) {
        let box = full.intersection(Composer.full)
        guard !box.isNull, box.width > 0.02 else { tracker = nil; return }
        let vb = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        let req = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: vb))
        req.trackingLevel = .accurate
        tracker = req
    }

    private func track(_ pb: CVPixelBuffer) -> CGRect? {
        guard let req = tracker else { return nil }
        do { try sequence.perform([req], on: pb, orientation: .up) } catch { tracker = nil; return nil }
        guard let obs = req.results?.first as? VNDetectedObjectObservation, obs.confidence > 0.25 else {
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
        shots.append((raw: rawData, processed: processedData))
        rawData = nil
        processedData = nil
        guard shots.count >= burstTarget else { return }
        let all = shots
        shots = []
        guard let meta = pendingMeta else {
            DispatchQueue.main.async { self.busyCapture = false }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            // Bei Serienbildern wählt die KI das beste: Gesichtsqualität (offene Augen, Schärfe), sonst Bildwertung
            let datas = all.map { $0.processed ?? $0.raw }
            let pick = all.count > 1 ? CameraModel.bestShot(datas) : 0
            let shot = all[pick]
            guard let original = shot.raw ?? shot.processed else {
                DispatchQueue.main.async { self.busyCapture = false }
                return
            }
            var params = meta.0
            if let p = shot.processed, let img = CIImage(data: p) {
                params.info = ShotInfo(properties: img.properties, date: meta.1)
            } else {
                params.info.date = meta.1
            }
            DispatchQueue.main.async {
                var item = self.library.add(original: original, raw: shot.raw != nil,
                                            processed: shot.raw != nil ? shot.processed : nil, params: params)
                if all.count > 1 {
                    item.burstOf = all.count
                    self.library.save(item)
                }
                self.busyCapture = false
                self.job = item
            }
        }
    }

    static func bestShot(_ datas: [Data?]) -> Int {
        var best = 0
        var bestScore = -Float.infinity
        for (i, d) in datas.enumerated() {
            guard let d, let img = CIImage(data: d, options: [.applyOrientationProperty: true]) else { continue }
            let small = Composer.downscaled(Composer.origin(img), maxSide: 900)
            let req = VNDetectFaceCaptureQualityRequest()
            try? VNImageRequestHandler(ciImage: small, options: [:]).perform([req])
            var score: Float
            let faces = (req.results ?? []).compactMap { $0.faceCaptureQuality }
            if !faces.isEmpty {
                score = faces.reduce(0, +) / Float(faces.count)
            } else if let cg = Composer.ctx.createCGImage(small, from: small.extent) {
                score = Aesthetics.evaluateSync(cg)?.score ?? 0
            } else {
                score = 0
            }
            if score > bestScore { bestScore = score; best = i }
        }
        return best
    }
}
