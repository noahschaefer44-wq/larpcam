import AVFoundation
import CoreImage
import CoreMotion
import Vision
import SwiftUI

final class CameraModel: NSObject, ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case timelapse = "Zeitraffer", slowmo = "Zeitlupe", cinema = "Kino", video = "Video",
             auto = "Foto", pose = "Rollen", macro = "Makro", food = "Essen", pet = "Tier", night = "Nacht",
             clone = "Klon", longExposure = "Langzeit", booth = "Automat", double = "Doppel", disposable = "Einweg", text = "Text"
        var id: String { rawValue }
        /// Modi mit Scan, Rahmen und Pfeil
        var guided: Bool { [.auto, .pose, .food, .pet, .video, .cinema].contains(self) }
        var isVideo: Bool { [.timelapse, .slowmo, .cinema, .video].contains(self) }
    }
    enum CaptureKind { case normal, burst, stack, bracket, booth, double, disposable, clone }
    enum Param: String, CaseIterable, Identifiable {
        case ev = "Belichtung", iso = "ISO", shutter = "Zeit", focus = "Fokus", wb = "Weiß", bracket = "Reihe", look = "Look"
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
    /// Augen der Personen offen (für das automatische Auslösen)
    @Published var eyesOpen = true
    @Published var pose: Pose? = PoseLibrary.all.first
    @Published var poseResult: PoseMatcher.Result?
    @Published var advice = ExposureAdvice()
    @Published var liveScore: Float?
    // Der Bewegungssensor meldet 60-mal pro Sekunde. Diese Werte lösen bewusst kein Neuzeichnen aus;
    // die Oberfläche bekommt nur die Zustände darunter, wenn sie wirklich wechseln.
    private(set) var roll: Double = 0
    private(set) var pitch: Double = 0
    private(set) var flat = false
    /// Aufrecht genug, dass eine Wasserwaage Sinn ergibt
    @Published private(set) var upright = true
    /// Schief gehalten
    @Published private(set) var tilted = false
    /// Kamera kippt nach oben (1) oder unten (−1), stürzende Linien
    @Published private(set) var pitchCue = 0
    /// Vierteldrehung des iPhones: 0 hochkant, −1 und +1 quer
    @Published private(set) var held = 0
    @Published var aligned = false
    @Published var denied = false
    /// Filter im Sucher, geht so auch ins Foto und ins Video
    @Published var grade = Grade.none { didSet { if grade != oldValue { fx.setGrade(grade) } } }
    /// Look-Vorschläge zum letzten Scan
    @Published var picks: [LookPick] = []
    /// Kurzer Begleittext oben im Sucher: warum dieser Look, warum dieser Ausschnitt
    @Published var note: String?
    private var noteRun = 0
    /// Aufbau des gewählten Rahmens in einem Satz
    private var compositionNote: String?
    /// Weitere Rahmen aus demselben Scan
    @Published var variantCount = 0
    @Published var variantIndex = 0
    private var alternates: [CGRect] = []         // analysisQ
    private var chosenBase = CGRect.zero          // analysisQ
    /// Motiv, das vor dem Scan angetippt wurde
    private var marked: (CGPoint, Date)?
    private var snapshotWanted: ((CIImage) -> Void)?   // analysisQ
    /// Zustand der Führung, wie bei Framed: scannen, Rahmen festlegen, hinführen
    enum Guide: Equatable { case idle, scanning, guiding, reached, weak, lost }
    @Published var guide: Guide = .idle
    /// Fortschritt des automatischen Auslösens, 0 bis 1
    @Published var autoShot: Double = 0
    /// Die KI findet hier kein lohnendes Motiv
    @Published var weakScene = false
    @Published var adviceMutedUntil = Date.distantPast
    @Published var job: LibraryItem?
    @Published var songOffer: SongOffer?
    @Published var storyItem: SongOffer?
    /// Zielpose, auf die erkannte Person gelegt (Sucher-Koordinaten)
    @Published var ghost: [String: CGPoint]?
    @Published var hints: [PoseFit.Hint] = []
    /// Selbstauslöser in Sekunden: 0, 3 oder 10
    @Published var timer = 0
    @Published var countdown: Int?
    @Published var busyCapture = false

    // Motiv-Modi und Profi-Werkzeuge
    @Published var suggested: Mode?
    @Published var downAngle: Double = 0
    private var downSmooth: Double = 0
    @Published var foodTarget: Double = 90
    @Published var tripod = false
    @Published var trailsMax = true
    @Published var exposureSeconds = 4.0
    @Published var recording: Double?
    @Published var petEyes: [CGPoint] = []
    @Published var petBox: CGRect?
    @Published var boothLeft = 0
    @Published var doubleFirst: UIImage?
    @Published var blend: BlendMode = .screen
    @Published var toast: String?
    @Published var aeLocked = false
    @Published var wbManual = false
    @Published var wbKelvin: Float = 5500
    @Published var wbTint: Float = 0
    @Published var bracket = 0
    @Published var stackFocus = true
    @Published var lensLock = false
    @Published var sceneRoles: [String] = []
    /// Was im Rahmen liegt, auf Deutsch, z. B. „Kaktus“
    @Published var subject: String?
    /// Hinweis zum Rahmen (Apple Intelligence oder Vorlage)
    @Published var scanHint: String?
    /// Stimmung, die Apple Intelligence zur Szene vorschlägt
    var aiLook: String?
    /// Rahmen und Motiv des letzten Scans, zum Lernen beim Auslösen
    var scanFrame: CGRect?
    var scanSubject: CGRect?
    /// Zoom vor dem Scan, damit nach dem Foto wieder die ganze Szene zu sehen ist
    private var zoomBeforeGuide: CGFloat?
    /// Rahmen der letzten Fotos (in der Ansicht vor dem Heranzoomen) und wann
    private var recentShots: [(CGRect, Date)] = []
    /// nur auf analysisQ: Rahmen, die der Scan nicht noch einmal vorschlagen soll
    private var avoidFrames: [CGRect] = []
    private var autoShotNow = false
    private var wantedSubject: CGPoint?           // analysisQ
    /// Nach der Aufnahme auf diesen Zoom zurück
    private var zoomAfterShot: CGFloat?
    /// Dreht Fotos in die Richtung, in der das iPhone gehalten wird
    private var rotation: AVCaptureDevice.RotationCoordinator?
    /// Ausrichtung der nächsten Aufnahme, nur auf sessionQ
    private var shotAngle: CGFloat = 90
    // Bewegungssensor-Stand der letzten Analyse, damit der Rahmen dazwischen flüssig weiterläuft (Hauptthread)
    private var planGyro = CGPoint.zero
    private var planGain = CGPoint.zero
    private var gyroSeen = (x: 0, y: 0)           // analysisQ: wie oft der Faktor je Achse gelernt wurde
    private var heldSensor = 0                    // geschützt durch gyroLock
    private var scanTurn = 0                      // analysisQ
    /// Motive und GAIC-Merkmale der früheren Scan-Bilder, schon während des Sammelns gerechnet (nur scanQ)
    private var earlySubjects: [[SceneInfo]] = []
    private var earlyFeatures: GAIC.Features?
    /// Histogramm nur rechnen, wenn es jemand sieht
    var wantsHistogram = false
    private var captureRun = 0
    private var watching = false
    // Bewegungssensor für die Rahmenverfolgung
    fileprivate let gyroLock = NSLock()
    fileprivate var gyroAcc = CGPoint.zero
    fileprivate var gyroTotal = CGPoint.zero
    private var scanGyro = CGPoint.zero
    private let scanQ = DispatchQueue(label: "larpcam.scan", qos: .userInitiated)
    /// gelernter Faktor: Drehung (im Sichtwinkel) zu Bildverschiebung, je Achse
    private var gyroK = CGPoint(x: 1, y: 1)
    private var coastUntil: CFTimeInterval = 0
    private var lastTrackMid: CGPoint?
    private var hapticPre = false
    @Published var rgbHist: [[Float]] = []
    @Published var faceDark = false
    /// Kamerasteuerung zeigt ihr Overlay: eigene Leisten ausblenden
    @Published var controlsFullscreen = false
    // Video
    @Published var videoRecording = false
    @Published var videoTime = 0.0
    @Published var audioLevel: Float = 0
    @Published var videoTip: String?
    @Published var activeQuality = VideoQuality.from("2160p60")
    @Published var storageMinutes: Int?
    @Published var lastClip: LibraryItem?
    @Published var lastClipOpen: LibraryItem?
    @Published var cloneCount = 0
    @Published var rampSlow = false
    @Published var dollyOn = false
    @Published var scenePlan: ScenePlan?
    @Published var sceneIndex = 0
    @Published var sceneBusy = false
    @Published var sceneHint: String?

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
    // Video
    private let audioOut = AVCaptureAudioDataOutput()
    private var audioInput: AVCaptureDeviceInput?
    let fx = VideoFX()
    private var recorder: VideoRecorder?          // nur auf videoQ
    private var videoActive = false               // nur auf videoQ
    private var followActive = false              // nur auf videoQ
    private var recordFPS = 30.0                  // nur auf videoQ
    private var audioHint: CMFormatDescription?   // nur auf videoQ
    private var lastLevel = 0.0
    private var recordTimer: Timer?
    private var recordStart = Date()
    private var frameAspect: CGFloat = 3.0 / 4.0
    private var photoAspect: AspectRatio = .r3x4
    private var tipSince = 0.0
    private var lastPitch = 0.0
    private var lastSpeed = 0.0
    private var isRecordingFlag = false           // analysisQ
    private var dollyRef: CGFloat?                // analysisQ
    private var dollyFlag = false                 // analysisQ
    private var lastSubjectY: (CGFloat, Double)?  // analysisQ
    private var sceneClips: [URL] = []
    private var sceneTimer: Timer?
    private let sessionQ = DispatchQueue(label: "larpcam.session", qos: .userInitiated)
    private let videoQ = DispatchQueue(label: "larpcam.video", qos: .userInteractive)
    // Nicht .utility: das iPhone würde die Verfolgung sonst auf die langsamen Kerne legen
    private let analysisQ = DispatchQueue(label: "larpcam.analysis", qos: .userInitiated)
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
    private var lastScanFrame: CFTimeInterval = 0
    private var scanStarted: CFTimeInterval = 0
    /// Rahmen relativ zum verfolgten Motiv: Versatz und Größe in Motiv-Einheiten
    private var frameRel = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// Ziel wurde über die Führung erreicht (nicht schon beim Scan): nur dann automatisch auslösen
    private var earnedReach = false
    private var earnedMain = false
    private var guideAspect: CGFloat = 0.75
    private var trackScale: CGFloat = 1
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
    private var kind: CaptureKind = .normal
    private var bracketDatas: [Data] = []
    private var boothImages: [CGImage] = []
    private var doubleFirstCI: CIImage?
    private var cloneShots: [CIImage] = []
    private var cloneParams: EditParams?
    // Langzeit und Lichtspuren (nur auf trailQ)
    private let trailQ = DispatchQueue(label: "larpcam.trails", qos: .userInitiated)
    private var trailAccum: CIImage?
    private var trailRef: CIImage?
    private var trailCount = 0
    private var trailStart = 0.0
    private var trailActive = false
    private var trailMaxMode = true
    private var trailDuration = 4.0
    private var lastClassify = 0.0
    private var lastPet = 0.0
    private var lastPetFocus = CGPoint(x: -1, y: -1)
    private var tripodSince: Date?
    private var wasLevel = false
    private var lastHist = 0.0

    override init() {
        renderer = MTLCreateSystemDefaultDevice().flatMap { ViewfinderRenderer(device: $0) }
        super.init()
    }

    // MARK: Start

    /// Für Bildschirmfotos im Test: ohne Kamera und Sensor
    static var staged = false
    static var stagedImage: CIImage?
    func stage(held q: Int, tilted t: Bool = false) { held = q; tilted = t }

    func start() {
        if CameraModel.staged { return }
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
        motion.stopDeviceMotionUpdates()
        sessionQ.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    func resume() {
        guard !denied else { return }
        startMotion()
        sessionQ.async { if self.configured && !self.session.isRunning { self.session.startRunning() } }
    }

    func cycleTimer() {
        timer = timer == 0 ? 3 : (timer == 3 ? 10 : 0)
    }

    /// Auslöser: mit Selbstauslöser erst herunterzählen
    func trigger() {
        guard !busyCapture else { return }
        if countdown != nil { countdown = nil; boothLeft = 0; return }
        if recording != nil { stopTrails(); return }
        if mode.isVideo { videoRecording ? stopRecording() : startRecording(); return }
        switch mode {
        case .longExposure: startTrails(); return
        case .booth: startBooth(); return
        case .text: return
        default: break
        }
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

    /// Nach einem Absturz des Kameradienstes (kommt bei Hitze oder Anrufen vor) selbst wieder anlaufen
    private func watchSession() {
        guard !watching else { return }
        watching = true
        NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] n in
            guard let self else { return }
            DevLog.shared.log("kamera", "Fehler: \(n.userInfo?[AVCaptureSessionErrorKey] ?? "unbekannt"), Neustart")
            self.sessionQ.asyncAfter(deadline: .now() + 0.5) {
                if self.configured && !self.session.isRunning { self.session.startRunning() }
            }
            DispatchQueue.main.async { self.busyCapture = false }
        }
    }

    private func configure() {
        DispatchQueue.main.async { self.watchSession() }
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
            // Der Sucher bleibt hochkant, das Foto dreht mit
            let angle = c === photoOut.connection(with: .video) ? shotAngle : 90
            if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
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
        unlockMaxDimensions()
        if d.isVirtualDevice, settings.lensLock, (try? d.lockForConfiguration()) != nil {
            d.setPrimaryConstituentDeviceSwitchingBehavior(.locked, restrictedSwitchingBehaviorConditions: [])
            d.unlockForConfiguration()
        }
        installControls(d)
        let fmt = d.activeFormat
        let proraw = photoOut.isAppleProRAWSupported
        photoOut.isAppleProRAWEnabled = proraw && raw
        let isFront = d.position == .front
        DispatchQueue.main.async {
            self.rotation = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: nil)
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
            DispatchQueue.main.async { if self.mode.isVideo { self.switchCaptureMode(self.mode) } }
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
        if !mode.isVideo { photoAspect = a }
        let v = a.visible(in: frameAspect)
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
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 60
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self, let m else { return }
            let g = m.gravity
            self.flat = abs(g.z) > 0.8
            let r = atan2(g.x, -g.y) * 180 / .pi
            let p = asin(max(-1, min(1, g.z))) * 180 / .pi
            // Halterichtung: erst wechseln, wenn das iPhone deutlich gedreht ist; flach gehalten bleibt die letzte
            if !self.flat, abs(r) < 135, abs(r - Double(self.held) * 90) > 60 {
                let q = Int((r / 90).rounded())
                self.held = q
                self.roll = r - Double(q) * 90
                self.gyroLock.lock(); self.heldSensor = q; self.gyroLock.unlock()
                if !self.videoRecording { self.fx.bars = q != 0 && self.mode == .cinema }
            }
            // Neigung gegen die nächste Lage: quer gehalten ist auch gerade
            self.roll += (r - Double(self.held) * 90 - self.roll) * 0.25
            self.pitch += (p - self.pitch) * 0.25
            self.publishAttitude()
            let rate = m.rotationRate
            let speed = sqrt(rate.x * rate.x + rate.y * rate.y + rate.z * rate.z)
            // Drehung sammeln, damit der Rahmen beim Schwenken vorausläuft
            self.gyroLock.lock()
            self.gyroAcc.x += rate.y / 60
            self.gyroAcc.y += rate.x / 60
            self.gyroTotal.x += rate.y / 60
            self.gyroTotal.y += rate.x / 60
            self.gyroLock.unlock()
            if let rend = self.renderer {
                self.gyroLock.lock(); let total = self.gyroTotal; self.gyroLock.unlock()
                if self.guide == .guiding {
                    let dx = max(-0.15, min(0.15, (total.x - self.planGyro.x) * self.planGain.x))
                    let dy = max(-0.15, min(0.15, (total.y - self.planGyro.y) * self.planGain.y))
                    rend.motionOffset = SIMD2<Float>(Float(dx), Float(dy))
                } else {
                    rend.motionOffset = SIMD2<Float>(0, 0)
                }
            }
            self.motionTick(speed: speed)
            self.updateAligned()
            self.modeMotion(gravity: g, speed: speed)
        }
    }

    /// Wasserwaage direkt an den Sucher, an die Oberfläche nur Zustandswechsel
    private func publishAttitude() {
        renderer?.uniforms.roll = Float((roll * 10).rounded() / 10)
        renderer?.uniforms.turn = Float(held)
        let up = !flat && abs(pitch) < (upright ? 37 : 33)
        if up != upright { upright = up }
        let t = up && abs(roll) > (tilted ? 1.2 : 1.6)
        if t != tilted { tilted = t }
        let cue = up && abs(pitch) > (pitchCue == 0 ? 6.5 : 5.5) && abs(pitch) < 25 ? (pitch > 0 ? 1 : -1) : 0
        if cue != pitchCue { pitchCue = cue }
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

    /// Nach dem Foto: Führung beenden und zurückzoomen, damit das nächste Foto nicht sofort wieder auslöst
    private func resetAfterShot() {
        plan = nil
        guide = .idle
        aligned = false
        scanHint = nil
        earnedMain = false
        reachedSince = nil
        autoShot = 0
        analysisQ.async {
            self.guideState = .idle; self.frameRect = nil; self.tracker = nil
            self.earnedReach = false; self.filter.reset(); self.coastUntil = 0
        }
        if let z = zoomBeforeGuide {
            zoomBeforeGuide = nil
            // Erst wenn das Foto (oder die ganze Serie) im Kasten ist, sonst zoomt es mitten in der Belichtung
            zoomAfterShot = z
        }
    }

    /// Alle Bilder sind aufgenommen: zurück zur ganzen Szene
    private func restoreZoom() {
        DispatchQueue.main.async {
            guard let z = self.zoomAfterShot else { return }
            self.zoomAfterShot = nil
            self.selectLens(z)
        }
    }

    /// Vor dem Scan angetipptes Motiv merken, die KI rahmt dann genau das
    func markSubject(at p: CGPoint) {
        guard settings.tapSubject, mode.guided, !mode.isVideo, guide != .guiding, guide != .scanning else { return }
        marked = (p, Date())
    }

    /// Führung und Vorschläge beenden, zurück zur ganzen Szene
    func endCompose() {
        clearFrame()
        scanHint = nil
        picks = []
        note = nil
        variantCount = 0
        if grade.suggested { grade = .none }
        if let z = zoomBeforeGuide { zoomBeforeGuide = nil; selectLens(z) }
    }

    /// Text für ein paar Sekunden oben im Sucher
    func showNote(_ text: String?, seconds: Double = 5, then next: String? = nil) {
        noteRun += 1
        let run = noteRun
        note = text
        guard text != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            guard run == self.noteRun else { return }
            if let next { self.showNote(next, seconds: seconds) } else { self.note = nil }
        }
    }

    func choose(_ pick: LookPick) {
        grade = pick.grade
        if settings.haptics { UISelectionFeedbackGenerator().selectionChanged() }
        showNote("\(pick.title): \(pick.reason)")
    }

    /// Nächster guter Rahmen aus demselben Scan, ohne neu zu suchen
    func nextVariant() {
        analysisQ.async { [self] in
            guard guideState == .guiding, let cur = frameRect, chosenBase.width > 0, let next = alternates.first,
                  frameRel.width > 0, frameRel.height > 0 else { return }
            // Seit dem Scan hat sich das Bild bewegt: Lage relativ zum bisherigen Rahmen übertragen
            func moved(_ r: CGRect) -> CGRect {
                CGRect(x: cur.minX + (r.minX - chosenBase.minX) / chosenBase.width * cur.width,
                       y: cur.minY + (r.minY - chosenBase.minY) / chosenBase.height * cur.height,
                       width: r.width / chosenBase.width * cur.width, height: r.height / chosenBase.height * cur.height)
            }
            let f = moved(next)
            let sub = CGRect(x: cur.minX - frameRel.minX / frameRel.width * cur.width, y: cur.minY - frameRel.minY / frameRel.height * cur.height,
                             width: cur.width / frameRel.width, height: cur.height / frameRel.height)
            frameRel = CGRect(x: (f.minX - sub.minX) / sub.width, y: (f.minY - sub.minY) / sub.height,
                              width: f.width / sub.width, height: f.height / sub.height)
            alternates.removeFirst()
            alternates.append(chosenBase)
            chosenBase = next
            frameRect = f
            earnedReach = false
            filter.reset()
            DispatchQueue.main.async {
                self.variantIndex = (self.variantIndex + 1) % max(1, self.variantCount)
                self.scanFrame = next
                self.scanHint = nil
                self.plan = self.guidePlan(f)
                if self.settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            }
        }
    }

    /// Aktuelles Sucherbild (aufrecht, klein) für die Vorschau der Filter
    func snapshot(_ done: @escaping (CIImage) -> Void) {
        if let still = CameraModel.stagedImage { done(still); return }
        analysisQ.async { self.snapshotWanted = done }
    }

    /// Szene neu scannen: die KI wählt das beste Bild und legt einen festen Rahmen darauf
    func scan() {
        guard userFrame == nil else { return }
        userFrame = nil
        guide = .scanning
        weakScene = false
        if zoomBeforeGuide == nil { zoomBeforeGuide = zoom }
        // Serie: Rahmen der letzten Fotos merken, damit der nächste Scan eine neue Variante vorschlägt
        recentShots.removeAll { Date().timeIntervalSince($0.1) > 45 }
        let recent = recentShots.map { $0.0 }
        analysisQ.async { self.scanRequested = true; self.guideState = .scanning; self.scanStarted = CACurrentMediaTime(); self.avoidFrames = recent }
        DevLog.shared.log("scan", "gestartet")
        let want = marked.flatMap { Date().timeIntervalSince($0.1) < 12 ? $0.0 : nil }
        marked = nil
        analysisQ.async { self.wantedSubject = want }
        variantCount = 0
        note = nil
        ScanAdvisor.prewarm()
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
        if settings.autoScan, mode.guided, !videoRecording, userFrame == nil, now > cooldownUntil, countdown == nil,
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
        let v = aspect.visible(in: frameAspect)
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
        let steady = steadySince.map { Date().timeIntervalSince($0) > 0.4 } ?? false
        let earned = mode == .pose || earnedMain
        // Bei Menschen erst auslösen, wenn die Augen offen sind (höchstens 2 s warten)
        let eyesOK = eyesOpen || personBox == nil || (reachedSince.map { Date().timeIntervalSince($0) > 2 } ?? false)
        if settings.autoCapture && aligned && earned && steady && eyesOK && !mode.isVideo && !busyCapture && Date() > cooldownUntil {
            if reachedSince == nil { reachedSince = Date() }
            let t = Date().timeIntervalSince(reachedSince!)
            autoShot = min(1, t / 1.0)
            if t >= 0.6 && autoShot < 0.99 && !hapticPre { hapticPre = true; UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
            if t >= 1.0 {
                hapticPre = false
                reachedSince = nil
                autoShot = 0
                cooldownUntil = Date().addingTimeInterval(2.5)
                DevLog.shared.log("capture", "automatisch: Ziel erreicht und ruhig")
                autoShotNow = true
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
        // Quer gehalten entsteht ein Querformat. Streifen, Klone und Doppelbelichtung brauchen gleiche Lage: hochkant.
        let fixedUp = [.booth, .clone, .double].contains(mode)
        var angle = fixedUp ? 90 : (rotation?.videoRotationAngleForHorizonLevelCapture ?? 90)
        if angle == 270 { angle = 90 }
        let wide = angle != 90
        captureRun += 1
        let run = captureRun
        // Kommt die Kamera nie zurück (Anruf, Absturz des Kameradienstes), Auslöser wieder freigeben
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
            if self.busyCapture && self.captureRun == run { self.busyCapture = false; self.showToast("Aufnahme abgebrochen, nochmal versuchen") }
        }
        var params = EditParams()
        params.aspect = aspect
        if let name = grade.recipe, let r = LookRecipe.named(name) {
            r.scaled(grade.amount).apply(to: &params)
            params.pickedLook = name
            params.pickedAmount = grade.amount
        }
        if let id = grade.lut { params.lut = id; params.lutAmount = grade.amount }
        if !flat, !wide, abs(pitch) >= 1.5, abs(pitch) <= 20, !front { params.keystone = pitch }
        // Scan speichern: Rahmen als Zuschnitt übernehmen, wenn er kleiner als das Bild ist
        if settings.saveScan, mode.guided, !aligned, let c = plan?.crop, c.width < 0.92 || c.height < 0.92 {
            params.crop = wide ? Held.toUpright(c, held) : c
        }
        params.aiLook = aiLook
        // Geschmack lernen: Rahmen angesteuert und ausgelöst = Rahmen war gut; vorher selbst ausgelöst = lieber so
        if let sf = scanFrame, mode.guided, !mode.isVideo {
            if aligned { CropTaste.learn(chosen: sf, over: CGRect(x: 0, y: 0, width: 1, height: 1), subject: scanSubject, strength: autoShotNow ? 0.3 : 0.6) }
            else if guide == .guiding, let c = plan?.crop, c.width < 0.95 {
                CropTaste.learn(chosen: CGRect(x: 0, y: 0, width: 1, height: 1), over: sf, subject: scanSubject, strength: 0.6)
            }
            if aligned || autoShotNow { recentShots.append((sf, Date())) }
            scanFrame = nil
        }
        autoShotNow = false
        if mode.guided, !mode.isVideo, guide == .guiding || guide == .reached {
            resetAfterShot()
        }
        if let d = device {
            params.fov = Double(d.activeFormat.videoFieldOfView)
            params.zoomFactor = Double(d.videoZoomFactor)
        }
        let date = Date()
        let burst = (mode == .pose || mode == .pet) && settings.burst ? 4 : 1
        var k: CaptureKind = burst > 1 ? .burst : .normal
        switch mode {
        case .macro where stackFocus && !front: k = .stack
        case .booth: k = .booth
        case .double: k = .double
        case .clone: k = .clone
        case .disposable: k = .disposable
        default: break
        }
        if bracket > 0 && (k == .normal || k == .burst) { k = .bracket }
        if mode == .disposable {
            params = EditParams()
            params.aspect = aspect
            params.lut = LUTStore.shared.all.filter { ["Negativ", "Negativ alt", "Sofortbild"].contains($0.category) }.randomElement()?.id
            params.grain = 0.3
            params.halation = 0.15
            params.dateStamp = true
            params.auto = false
        }
        let flashMode = k == .burst || k == .stack || k == .bracket ? AVCaptureDevice.FlashMode.off : (mode == .disposable ? .on : flashSetting)
        let night = mode == .night
        let longTripod = night && tripod
        let steps = bracket
        sessionQ.async {
            self.shotAngle = angle
            self.rawData = nil
            self.processedData = nil
            self.shots = []
            self.bracketDatas = []
            self.kind = k
            self.pendingMeta = (params, date)
            if longTripod { self.setLongExposure() }
            switch k {
            case .stack:
                self.shootStack()
            case .bracket:
                self.burstTarget = 1
                self.shootBracket(steps)
            default:
                self.burstTarget = burst
                for i in 0..<burst {
                    self.sessionQ.asyncAfter(deadline: .now() + Double(i) * 0.22) {
                        // Einzelfotos in höchster Qualität (Deep Fusion, Nachtmodus), Serien schnell
                        self.shoot(raw: useRaw && burst == 1 && k == .normal, flash: flashMode, quality: night || (burst == 1 && k == .normal))
                    }
                }
            }
        }
    }

    private func shoot(raw useRaw: Bool, flash mode: AVCaptureDevice.FlashMode, quality: Bool = false) {
            var settings = AVCapturePhotoSettings()
            if useRaw, self.photoOut.isAppleProRAWEnabled,
               let fmt = self.photoOut.availableRawPhotoPixelFormatTypes.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) {
                let processed: [String: Any]? = self.photoOut.availablePhotoCodecTypes.contains(.hevc) ? [AVVideoCodecKey: AVVideoCodecType.hevc] : nil
                settings = AVCapturePhotoSettings(rawPixelFormatType: fmt, processedFormat: processed)
            } else {
                settings = self.formatSettings()
            }
            if self.photoOut.supportedFlashModes.contains(mode) { settings.flashMode = mode }
            settings.photoQualityPrioritization = quality ? .quality : .balanced
            self.applyOutputOptions(settings)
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
        defer { DevLog.shared.analysis(ms: (CACurrentMediaTime() - now) * 1000) }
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
        // Kleine Fassung einmal rechnen und für alle Erkennungen dieses Bildes verwenden
        lazy var small512 = Composer.fixed(visImage, maxSide: 512)
        gyroLock.lock(); let turn = heldSensor; gyroLock.unlock()

        if let give = snapshotWanted {
            snapshotWanted = nil
            let s = Held.upright(small512, turn)
            DispatchQueue.main.async { give(s) }
        }

        // 1 Scan: einmal das beste Bild suchen und festhalten
        if scanRequested {
            // Über gut eine Sekunde sammeln, nur ruhige Bilder zählen
            if now - lastScanFrame > 0.15 {
                lastScanFrame = now
                if scanFrames.isEmpty { scanTurn = turn; scanQ.async { self.earlySubjects = []; self.earlyFeatures = nil } }
                let f = Held.upright(small512, scanTurn)
                scanFrames.append(f)
                gyroLock.lock(); scanGyro = gyroTotal; gyroLock.unlock()
                // Schon beim Sammeln rechnen: nach dem letzten Bild bleibt nur noch die genaue Erkennung
                let nr = scanFrames.count
                if nr < 4 {
                    scanQ.async {
                        self.earlySubjects.append(SceneAnalyzer.subjects(f, precise: false))
                        if nr == 3 && ProcessInfo.processInfo.thermalState.rawValue < 2 { self.earlyFeatures = GAIC.shared.features(f) }
                    }
                }
            }
            if scanFrames.count >= 4 {
                scanRequested = false
                let frames = scanFrames
                scanFrames = []
                let near = lastLostFrame
                lastLostFrame = nil
                let g0 = scanGyro, st = scanTurn
                let want = wantedSubject.map { p -> CGPoint in
                    let r = Held.toUpright(CGRect(x: p.x, y: p.y, width: 0, height: 0), st)
                    return CGPoint(x: r.minX, y: r.minY)
                }
                wantedSubject = nil
                // Rechnen auf eigener Warteschlange: Sucher und Live-Analyse laufen weiter
                scanQ.async { self.runScan(frames, near: near.map { Held.toUpright($0, st) }, gyroAtFrame: g0, turn: st, want: want) }
            }
        }

        // 2 Rahmen verfolgen, ohne neu zu wählen
        var state = guideState
        // Bewegungssensor: Verschiebung seit dem letzten Bild vorhersagen
        gyroLock.lock(); let g = gyroAcc; gyroAcc = .zero; let gyroHere = gyroTotal; gyroLock.unlock()
        var pred = CGPoint.zero
        var unit = CGPoint.zero
        var gain = CGPoint.zero
        if let d = device {
            let f = Double(d.activeFormat.videoFieldOfView) * .pi / 180
            let z = Double(max(1, d.videoZoomFactor))
            let fovH = f / z, fovW = 2 * atan(tan(f / 2) * 0.75) / z
            unit = CGPoint(x: Double(g.x) / fovW, y: Double(g.y) / fovH)
            pred = CGPoint(x: unit.x * gyroK.x, y: unit.y * gyroK.y)
            // Zwischen zwei Analysen nur vorauslaufen, wenn der Faktor für diese Achse gelernt ist
            gain = CGPoint(x: gyroSeen.x > 4 ? gyroK.x / fovW : 0, y: gyroSeen.y > 4 ? gyroK.y / fovH : 0)
        }
        if state == .guiding, frameRect != nil {
            if let fr = frameRect, abs(pred.x) + abs(pred.y) > 0.002 {
                frameRect = fr.offsetBy(dx: pred.x, dy: pred.y)
            }
            if let tb = track(pb) {
                coastUntil = 0
                // Faktor nachlernen: was der Tracker sah gegen das, was der Sensor vorhersagte
                let mid = CGPoint(x: toVis(tb).midX, y: toVis(tb).midY)
                if let last = lastTrackMid {
                    let obs = CGPoint(x: mid.x - last.x, y: mid.y - last.y)
                    if abs(unit.x) > 0.01 { gyroK.x = max(-3, min(3, gyroK.x + 0.15 * (obs.x / unit.x - gyroK.x))); gyroSeen.x += 1 }
                    if abs(unit.y) > 0.01 { gyroK.y = max(-3, min(3, gyroK.y + 0.15 * (obs.y / unit.y - gyroK.y))); gyroSeen.y += 1 }
                }
                lastTrackMid = mid
                // Rahmen klebt am Motiv: Motivbox vom Tracker, Rahmen mit festem Versatz daran
                let sb = toVis(tb)
                let target = CGRect(x: sb.minX + frameRel.minX * sb.width, y: sb.minY + frameRel.minY * sb.height,
                                    width: frameRel.width * sb.width, height: frameRel.height * sb.height)
                if let old = frameRect {
                    // Zittern dämpfen, echte Bewegung sofort mitnehmen
                    let move = hypot(target.midX - old.midX, target.midY - old.midY)
                    let k: CGFloat = move < 0.01 ? 0.3 : (move < 0.04 ? 0.6 : 0.9)
                    frameRect = CGRect(x: old.minX + (target.minX - old.minX) * k, y: old.minY + (target.minY - old.minY) * k,
                                       width: old.width + (target.width - old.width) * k, height: old.height + (target.height - old.height) * k)
                } else {
                    frameRect = target
                }
            } else if let fr = frameRect, coastUntil == 0 || now < coastUntil {
                // Tracker kurz verloren: mit dem Bewegungssensor weiterführen und dort neu ansetzen
                if coastUntil == 0 { coastUntil = now + 1.5; DevLog.shared.log("track", "Sensor übernimmt") }
                lastTrackMid = nil
                let sub = CGRect(x: fr.minX - frameRel.minX / frameRel.width * fr.width,
                                 y: fr.minY - frameRel.minY / frameRel.height * fr.height,
                                 width: fr.width / frameRel.width, height: fr.height / frameRel.height)
                    .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                if sub.width > 0.02 && sub.height > 0.02 { startTracker(toFull(sub)) }
            } else {
                // Rahmen verloren: an der letzten Stelle neu suchen
                coastUntil = 0
                lastTrackMid = nil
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
        let every = thermal == .serious || thermal == .critical ? 1.0 : (currentPose != nil || dollyFlag || isRecordingFlag ? 0.15 : 0.4)
        if now - lastPoseScan > every {
            lastPoseScan = now
            if currentPose == nil && turn != 0 {
                // Quer gehalten: aufrecht erkennen (liegende Gesichter findet Vision schlecht), Ergebnis zurückdrehen
                scene = SceneAnalyzer.analyze(Held.upright(small512, turn), pose: false, live: true).map { s in
                    var o = s
                    o.box = Held.toFinder(s.box, turn)
                    let p = Held.toFinder(CGRect(x: s.point.x, y: s.point.y, width: 0, height: 0), turn)
                    o.point = CGPoint(x: p.minX, y: p.minY)
                    return o
                }
            } else {
                scene = SceneAnalyzer.analyze(small512, pose: currentPose != nil, live: true)
            }
        }

        var smoothed: Plan?
        if isRecordingFlag {
            state = .idle
            frameRect = nil
        } else if state == .guiding, let f = frameRect {
            let p = filter.update(CropEngine.plan(f, subject: CGPoint(x: f.midX, y: f.midY)), dt: max(0.016, dt), clampCrop: false)
            smoothed = guidePlan(p.crop)
            // Ziel erreicht: Rahmen füllt das Bild
            let c = p.crop
            if abs(c.midX - 0.5) < 0.04 && abs(c.midY - 0.5) < 0.04 && max(c.width, c.height) > 0.9 {
                state = .reached
                earnedReach = true
                frameRect = nil
                tracker = nil
                smoothed = guidePlan(Composer.full)
            }
        } else if state == .reached {
            smoothed = guidePlan(Composer.full)
        }
        guideState = state

        let adv = ExposureMeter.measure(pb, subject: scene.map { toFull($0.box) })
        modeAnalyze(visImage, small: { small512 }, now: now, faceInShadow: scene?.kind == .face && adv.backlit)
        videoAnalyze(image, now: now, subject: scene.map { toFull($0.box) }, exposure: adv)
        let personBox = scene.flatMap { $0.kind == .object ? nil : $0.box }
        // Augen prüfen, nur wenn gleich ausgelöst werden könnte
        var eyes: Bool?
        if personBox != nil, guideState == .reached || currentPose != nil, settings.autoCapture {
            eyes = CameraModel.eyesOpen(Held.upright(small512, turn))
        }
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
        let earnedNow = earnedReach
        DevLog.shared.setLive(guide: "\(state)")
        DispatchQueue.main.async {
            self.earnedMain = earnedNow
            self.planGyro = gyroHere
            self.planGain = gain
            if self.guide != .scanning || state == .weak || state == .guiding || state == .reached {
                if state != self.guide {
                    // Ziel erreicht: kurz vibrieren, Fokus und Belichtung aufs Motiv in der Mitte
                    if state == .reached && self.guide == .guiding && earnedNow {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        self.focusTap(at: CGPoint(x: 0.5, y: 0.5))
                    }
                    self.guide = state
                }
            }
            if self.plan != smoothed { self.plan = smoothed }
            if self.userFrame != nil {
                if let f = currentFrame { self.userFrame = f } else if state != .guiding { self.userFrame = nil }
            }
            if self.personBox != personBox { self.personBox = personBox }
            let open = eyes ?? (personBox == nil ? true : self.eyesOpen)
            if self.eyesOpen != open { self.eyesOpen = open }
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
                // kleinste Schwankungen der Automatik nicht jedes Mal neu zeichnen
                let i = d.iso, t = d.exposureDuration.seconds
                if abs(i - self.iso) > max(1, self.iso * 0.03) { self.iso = i }
                if abs(t - self.shutter) > self.shutter * 0.05 { self.shutter = t }
            }
            self.autoZoomIfCentered()
            self.updateAligned()
        }

        // Live-Bildwertung: drei Modelle, also nur, solange der Wert auch angezeigt wird, und bei Hitze selten
        let showsScore = state != .guiding && state != .scanning && !isRecordingFlag && currentPose == nil
        if !scoring, showsScore || DevLog.enabled, now - lastScore > (thermal == .nominal ? 1.2 : 4) {
            let small = small512
            if let cg = Composer.ctx.createCGImage(small, from: small.extent) {
                lastScore = now
                scoring = true
                Task {
                    let t0 = CACurrentMediaTime()
                    let r = await Aesthetics.evaluate(cg)
                    DevLog.shared.setLive(scoreMS: (CACurrentMediaTime() - t0) * 1000)
                    await MainActor.run { if self.liveScore != r?.score { self.liveScore = r?.score } }
                    self.analysisQ.async { self.scoring = false }
                }
            }
        }
    }

    /// Wie bei Framed: alle Motive finden, für jedes die besten Ausschnitte bilden,
    /// von der KI bewerten lassen und das beste als festen Rahmen setzen
    /// Rechnet im aufrechten Bild (`turn`: Halterichtung) und legt das Ergebnis am Ende zurück in den Sucher.
    private func runScan(_ frames: [CIImage], near: CGRect?, gyroAtFrame: CGPoint, turn: Int, want: CGPoint? = nil) {
        guard let small = frames.last else { return }
        let tScan = CACurrentMediaTime()
        // Motive: genaue Erkennung (mit Vordergrund-Masken) nur auf dem letzten Bild,
        // die Bilder davor schnell, nur um zu prüfen, ob ein Motiv stabil an seinem Platz ist
        // Drei Dinge gleichzeitig: Motive, Gesamtwertung, GAIC-Merkmale
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= 2
        final class Parts: @unchecked Sendable { var latest: [SceneInfo] = []; var score: AestheticResult?; var features: GAIC.Features? }
        let parts = Parts()
        DispatchQueue.concurrentPerform(iterations: 3) { i in
            switch i {
            case 0: parts.latest = SceneAnalyzer.subjects(small, precise: true)
            case 1:
                if let cg = Composer.ctx.createCGImage(small, from: small.extent) { parts.score = Aesthetics.evaluateSync(cg) }
            default: if GAIC.shared.available { parts.features = GAIC.shared.features(small) }
            }
        }
        let latest = parts.latest
        let earlier = earlySubjects
        let features = [earlyFeatures, parts.features].compactMap { $0 }
        earlySubjects = []
        earlyFeatures = nil
        let stable = latest.filter { s in
            earlier.filter { other in other.contains { SceneAnalyzer.iou($0.box, s.box) > 0.3 } }.count >= 2
        }
        let subjects = stable.isEmpty ? latest : stable
        let tSubjects = CACurrentMediaTime()
        let avoidNow = analysisQ.sync { avoidFrames }.map { Held.toUpright($0, turn) }
        let fullScore = parts.score

        var devCands: [DevLog.ScanCandidate] = []
        var state: Guide
        var frame: CGRect?
        var frameSubject: CGRect?
        var hint: String?
        var aiLook: String?
        let hasPerson = subjects.contains { $0.kind != .object }
        let full = fullScore?.score ?? 0
        // Ohne erkanntes Motiv entscheidet GAIC allein; schwach ist nur ein Gebrauchsfoto ohne Menschen
        let tooWeak = (fullScore?.utility == true && !hasPerson && want == nil) || (subjects.isEmpty && !GAIC.shared.available)

        var brain = subjects.map { ScanBrain.Subject(box: $0.box, kind: $0.kind, name: nil) }
        // Angetipptes Motiv: das kleinste erkannte unter dem Finger, sonst ein Feld um den Finger
        var markedIndex: Int?
        if let w = want {
            markedIndex = brain.indices.filter { brain[$0].box.insetBy(dx: -0.03, dy: -0.03).contains(w) && brain[$0].box.width * brain[$0].box.height < 0.6 }
                .min { brain[$0].box.width * brain[$0].box.height < brain[$1].box.width * brain[$1].box.height }
            if markedIndex == nil {
                let b = CGRect(x: w.x - 0.12, y: w.y - 0.09, width: 0.24, height: 0.18).intersection(Composer.full)
                brain.append(ScanBrain.Subject(box: b, kind: .object, name: nil))
                markedIndex = brain.count - 1
            }
        }
        let photographer = Photographer.named(settings.photographer)
        var alts: [CGRect] = []
        var composition: String?
        // Wärme-Schutz: heißes iPhone rechnet weniger (ein Bild, keine Tiefe)
        if GAIC.shared.available, !tooWeak, !hot, brain.count > 1 {
            ScanBrain.depth(&brain, in: small)
        }
        if hot { DevLog.shared.log("wärme", "iPhone heiß, Scan rechnet sparsam") }
        if GAIC.shared.available, !tooWeak, var ranked = ScanBrain.rank(small, features: features, subjects: brain, avoid: avoidNow, photographer: photographer) {
            if let k = markedIndex {
                let mine = ranked.cands.filter { $0.subject == k }
                if !mine.isEmpty { ranked.cands = mine }
            }
            // GAIC bewertet, Apple Intelligence wählt das Motiv und spricht, die Regeln entscheiden
            ScanBrain.name(&brain, in: small)
            let labels = AutoRecipe.classify(small).prefix(6).map { $0.0 }
            let style = HintStyle(rawValue: settings.hintStyle) ?? .reason
            let top = ranked.cands.max { $0.score < $1.score }
            let ai = ScanAdvisor.ask(subjects: brain, labels: Array(labels), best: top, full: ranked.full, style: style,
                                      timeout: ScanBrain.contested(ranked) ? 0.7 : 0) { late in
                // kam später: nur Hinweis und Stimmung nachreichen, der Rahmen bleibt
                DispatchQueue.main.async {
                    guard self.guide == .guiding else { return }
                    if let h = late.hint { self.scanHint = h }
                    if let l = late.look { self.aiLook = l }
                }
                DevLog.shared.log("ki", "Apple Intelligence nachgereicht in \(Int(late.ms)) ms: „\(late.hint ?? "")“, Look \(late.look ?? "–")")
            }
            var d = ScanBrain.decide(ranked, preferred: ai?.subject)
            if let n = near, let alt = ranked.cands.filter({ SceneAnalyzer.iou($0.rect, n) > 0.4 }).max(by: { $0.score < $1.score }),
               let f = d.frame, alt.score >= (ranked.cands.first { $0.rect == f }?.score ?? 0) - 0.3 * ranked.spread {
                d.frame = alt.rect   // nach verlorenem Rahmen den alten Ort bevorzugen
            }
            // Selbst gewähltes Motiv: rahmen, auch wenn das ganze Bild ähnlich gut wäre
            if d.frame == nil, markedIndex != nil, let b = top, b.rect.width < 0.999 { d.frame = b.rect; d.subject = b.subject }
            frame = d.frame
            if let f = d.frame { alts = ScanBrain.variants(ranked, chosen: f).map(\.rect) }
            composition = LookPicker.composition(frame: d.frame ?? Composer.full, subject: d.subject.map { brain[$0].box },
                                                 name: d.subject.flatMap { brain[$0].name })
            frameSubject = d.subject.map { brain[$0].box }
            hint = frame == nil ? nil : (ai?.hint ?? ScanBrain.fallbackHint(frame: frame, subject: d.subject.map { brain[$0] }, style: style))
            aiLook = ai?.look
            state = frame == nil ? .reached : .guiding
            // Kein guter Rahmen und das ganze Bild ist auch schwach: ehrlich sagen statt etwas vorzuschlagen
            if frame == nil, subjects.isEmpty, (fullScore?.score ?? 0) < -0.3 { state = .weak }
            if frame == nil, !avoidNow.isEmpty, state == .reached { hint = "Keine neue Variante hier, dreh dich weiter" }
            devCands = ranked.cands.sorted { $0.score > $1.score }.prefix(40).map {
                DevLog.ScanCandidate(x: $0.rect.minX, y: $0.rect.minY, w: $0.rect.width, h: $0.rect.height, rule: 0, score: Double($0.score))
            }
            DevLog.shared.log("gaic", "\(ranked.cands.count) Ausschnitte in \(Int(ranked.ms)) ms, ganzes Bild \(String(format: "%.2f", ranked.full)), bester \(String(format: "%.2f", top?.score ?? 0)), Streuung \(String(format: "%.2f", ranked.spread))")
            if let ai {
                DevLog.shared.log("ki", "Apple Intelligence in \(Int(ai.ms)) ms: Motiv \(ai.subject.map(String.init) ?? "–") (\(ai.subject.flatMap { brain[$0].name } ?? "?")), Look \(ai.look ?? "–"), Hinweis „\(ai.hint ?? "")“")
            } else {
                DevLog.shared.log("ki", "ohne Apple Intelligence")
            }
            if let n = d.aiNote { DevLog.shared.log("regel", n) }
        } else {
            var cands: [(CGRect, CGFloat, Bool)] = []
            var subjectOf: [(CGRect, CGRect)] = []
            for s in subjects {
                for c in CropEngine.ranked(s, limit: 5) where !cands.contains(where: { SceneAnalyzer.iou($0.0, c) > 0.85 }) {
                    let inter = c.intersection(s.box)
                    let inside = inter.isNull ? 0 : (inter.width * inter.height) / max(s.box.width * s.box.height, 0.0001)
                    let cx = (s.box.midX - c.minX) / c.width, cy = (s.box.midY - c.minY) / c.height
                    guard inside > 0.9, cx > 0.2, cx < 0.8, cy > 0.15, cy < 0.85 else { continue }
                    cands.append((c, CropEngine.score(c, s), s.kind != .object))
                    subjectOf.append((c, s.box))
                }
            }
            cands = Array(cands.sorted { $0.1 > $1.1 }.prefix(12))
            var best: (CGRect, Float, Bool)?
            if let top = cands.first?.1 {
                for (c, rule, person) in cands {
                    let cropped = Composer.crop(small, c)
                    guard let cg = Composer.ctx.createCGImage(cropped, from: cropped.extent),
                          let r = Aesthetics.evaluateSync(cg) else { continue }
                    var total = r.score + Float(max(-2, rule - top)) * 0.15
                    if let n = near, SceneAnalyzer.iou(n, c) > 0.3 { total += 0.15 }
                    devCands.append(DevLog.ScanCandidate(x: c.minX, y: c.minY, w: c.width, h: c.height, rule: Double(rule), score: Double(total)))
                    if best == nil || total > best!.1 { best = (c, total, person) }
                }
            }
            if subjects.isEmpty || (!hasPerson && max(full, best?.1 ?? -1) < -0.25) || (fullScore?.utility == true && !hasPerson) {
                state = .weak
            } else if let b = best, b.1 > full + 0.05 || (b.0.width * b.0.height < 0.6 && b.1 > full - 0.05) {
                state = .guiding
                frame = b.0
                frameSubject = subjectOf.first(where: { $0.0 == b.0 })?.1
                hint = ScanBrain.fallbackHint(frame: frame, subject: nil, style: HintStyle(rawValue: settings.hintStyle) ?? .reason)
            } else {
                state = .reached
            }
        }

        // Look-Vorschläge für den gewählten Ausschnitt
        let lookImage = Composer.fixed(frame.map { Composer.crop(small, $0) } ?? small, maxSide: 360)
        let suggestedLook = aiLook
        DevLog.shared.log("scan", "Motive \(Int((tSubjects - tScan) * 1000)) ms, gesamt \(Int((CACurrentMediaTime() - tScan) * 1000)) ms nach dem Sammeln")
        analysisQ.async { [self] in
        // Aus dem aufrechten Bild zurück in den Sucher
        var alts = alts.map { Held.toFinder($0, turn) }
        var frame = frame.map { Held.toFinder($0, turn) }, frameSubject = frameSubject.map { Held.toFinder($0, turn) }
        // Während gerechnet wurde, hat sich das iPhone bewegt: Rahmen und Motiv mitschieben
        gyroLock.lock(); let gNow = gyroTotal; gyroLock.unlock()
        if let d = device {
            let f = Double(d.activeFormat.videoFieldOfView) * .pi / 180
            let z = Double(max(1, d.videoZoomFactor))
            let fovH = f / z, fovW = 2 * atan(tan(f / 2) * 0.75) / z
            let dx = Double(gNow.x - gyroAtFrame.x) / fovW * gyroK.x, dy = Double(gNow.y - gyroAtFrame.y) / fovH * gyroK.y
            if abs(dx) + abs(dy) > 0.003 {
                frame = frame?.offsetBy(dx: dx, dy: dy)
                frameSubject = frameSubject?.offsetBy(dx: dx, dy: dy)
                alts = alts.map { $0.offsetBy(dx: dx, dy: dy) }
                DevLog.shared.log("scan", "Rahmen um \(String(format: "%.3f / %.3f", dx, dy)) nachgeführt")
            }
        }
        if DevLog.enabled {
            var rec = DevLog.ScanRecord()
            rec.ms = (CACurrentMediaTime() - scanStarted) * 1000
            rec.frames = frames.count
            rec.subjects = subjects.map { [$0.box.minX, $0.box.minY, $0.box.width, $0.box.height, $0.kind == .object ? 0 : ($0.kind == .person ? 1 : 2)].map { Double($0) } }
            rec.candidates = devCands
            rec.fullScore = fullScore.map { Double($0.score) }
            rec.chosen = frame.map { [$0.minX, $0.minY, $0.width, $0.height].map { Double($0) } }
            rec.state = "\(state)"
            DevLog.shared.scan(rec, image: small)
        }

        guideState = state
        frameRect = frame
        filter.reset()
        earnedReach = false
        alternates = alts
        chosenBase = frame ?? .zero
        if let f = frame {
            guideAspect = max(0.2, f.width / max(f.height, 0.01))
            // Verfolgt wird das Motiv selbst (hat Kontur und Textur), nicht der Ausschnitt mit leerem Rand.
            // Der Rahmen hängt mit festem Versatz und Maßstab am Motiv.
            let sub = frameSubject ?? f.insetBy(dx: f.width * 0.2, dy: f.height * 0.2)
            frameRel = CGRect(x: (f.minX - sub.minX) / sub.width, y: (f.minY - sub.minY) / sub.height,
                              width: f.width / sub.width, height: f.height / sub.height)
            startTracker(toFull(sub))
        } else { tracker = nil }
        let altCount = alts.count, compositionCopy = composition
        let hintCopy = hint, lookCopy = aiLook, frameCopy = frame, subjCopy = frameSubject
        DispatchQueue.main.async {
            self.scanHint = hintCopy
            self.aiLook = lookCopy
            self.scanFrame = frameCopy
            self.scanSubject = subjCopy
            self.guide = state
            self.weakScene = state == .weak
            self.variantCount = frameCopy == nil ? 0 : altCount + 1
            self.variantIndex = 0
            self.compositionNote = compositionCopy
            self.plan = frame.map { self.guidePlan($0) } ?? (state == .reached ? self.guidePlan(Composer.full) : nil)
            if state == .reached && self.settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
        }
        // Danach, damit der Rahmen nicht darauf wartet
        guard settings.lookPicks, state != .weak else {
            DispatchQueue.main.async { self.picks = [] }
            return
        }
        let found = LookPicker.picks(for: lookImage, ai: suggestedLook, photographer: photographer, style: settings.editStyle)
        DispatchQueue.main.async {
            guard self.guide == .guiding || self.guide == .reached else { return }
            self.picks = found
            // Ersten Vorschlag gleich zeigen, außer der Filter ist selbst gewählt
            if let first = found.first, self.grade.isNone || self.grade.suggested {
                var g = first.grade
                g.suggested = true
                self.grade = g
                self.showNote("\(first.title): \(first.reason)", then: self.compositionNote)
            } else {
                self.showNote(self.compositionNote)
            }
        }
    }

    /// Steht der Rahmen mittig, zoomt die Kamera selbst hinein
    private func autoZoomIfCentered() {
        guard settings.autoZoom, guide == .guiding, let p = plan, Date() > zoomingUntil, let d = device else { return }
        let c = p.crop
        guard abs(c.midX - 0.5) < 0.06, abs(c.midY - 0.5) < 0.06, max(c.width, c.height) < 0.88 else { return }
        zoomingUntil = Date().addingTimeInterval(1.5)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            let maxZoom = min(d.maxAvailableVideoZoomFactor, self.baseZoom * 10)
            let target = min(max(d.videoZoomFactor / max(0.1, max(c.width, c.height)), d.minAvailableVideoZoomFactor), maxZoom)
            d.ramp(toVideoZoomFactor: target, withRate: 3)
            d.unlockForConfiguration()
            DispatchQueue.main.async { self.zoom = target / self.baseZoom }
        }
    }

    /// Augen offen? Verhältnis Höhe zu Breite der Augenpunkte, je Gesicht; ein geschlossenes Auge reicht für „nein“
    static func eyesOpen(_ image: CIImage) -> Bool {
        let req = VNDetectFaceLandmarksRequest()
        try? VNImageRequestHandler(ciImage: image, options: [:]).perform([req])
        for f in req.results ?? [] {
            for eye in [f.landmarks?.leftEye, f.landmarks?.rightEye].compactMap({ $0 }) where eye.pointCount >= 6 {
                let p = eye.normalizedPoints
                let xs = p.map(\.x), ys = p.map(\.y)
                let w = (xs.max() ?? 0) - (xs.min() ?? 0), h = (ys.max() ?? 0) - (ys.min() ?? 0)
                if w > 0, h / w < 0.14 { return false }
            }
        }
        return true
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
        DevLog.shared.setLive(tracker: .some((req.results?.first as? VNDetectedObjectObservation).map { Double($0.confidence) }))
        guard let obs = req.results?.first as? VNDetectedObjectObservation, obs.confidence > 0.25 else {
            DevLog.shared.log("track", "Motiv verloren")
            tracker = nil
            return nil
        }
        req.inputObservation = obs
        let b = obs.boundingBox
        return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
    }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOut {
            audioHint = CMSampleBufferGetFormatDescription(sampleBuffer)
            recorder?.append(audio: sampleBuffer)
            let now = CACurrentMediaTime()
            if now - lastLevel > 0.1 {
                lastLevel = now
                let l = AudioMeter.level(sampleBuffer)
                DispatchQueue.main.async { self.audioLevel = l }
            }
            return
        }
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        DevLog.shared.previewFrame()
        // Der Sucher bekommt jeden Frame, die KI höchstens 12 pro Sekunde
        let frameImage = CIImage(cvPixelBuffer: pb)
        if videoActive {
            let following = recorder != nil && followActive
            if following { fx.stepFollow(fps: recordFPS) }
            let base = fx.process(frameImage, look: false, following: following)
            renderer?.push(base)
            if let rec = recorder {
                rec.append(fx.process(frameImage, look: true, following: following), at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            }
        } else {
            renderer?.push(frameImage)
        }
        if trailActive { feedTrails(frameImage) }
        let now = CACurrentMediaTime()
        let rate = recorder != nil ? 6.0 : 12.0
        guard !inFlight, now - lastSubmit >= 1.0 / rate else { return }
        inFlight = true
        lastSubmit = now
        analysisQ.async {
            self.analyze(pb)
            self.videoQ.async { self.inFlight = false }
        }
    }
}

extension CameraModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        let name = settings.shutterSound
        DispatchQueue.main.async { SoundKit.shared.shutter(name) }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let data = photo.fileDataRepresentation() else { return }
        if kind == .bracket { bracketDatas.append(data); return }
        if photo.isRawPhoto { rawData = data } else { processedData = data }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        let k = kind
        if k == .bracket || shots.count + 1 >= burstTarget { restoreZoom() }
        if k == .bracket {
            let datas = bracketDatas
            bracketDatas = []
            finishMerged(datas.compactMap(Merge.image), label: "aus \(datas.count) Belichtungen") { Merge.exposureFuse($0) }
            return
        }
        shots.append((raw: rawData, processed: processedData))
        rawData = nil
        processedData = nil
        guard shots.count >= burstTarget else { return }
        let all = shots
        shots = []
        if k == .stack {
            finishMerged(all.compactMap { $0.processed }.compactMap(Merge.image), label: "aus \(all.count) Fokusebenen") { Merge.focusStack($0) }
            sessionQ.async { self.restoreFocus() }
            return
        }
        guard let meta = pendingMeta else {
            DispatchQueue.main.async { self.busyCapture = false }
            return
        }
        if mode == .night && tripod { sessionQ.async { self.restoreExposure() } }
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
            switch k {
            case .booth:
                if let img = Merge.image(original), let cg = Composer.ctx.createCGImage(img, from: img.extent) {
                    DispatchQueue.main.async { self.boothShot(cg) }
                } else {
                    DispatchQueue.main.async { self.busyCapture = false }
                }
                return
            case .clone:
                if let img = Merge.image(original) {
                    DispatchQueue.main.async { self.cloneShot(img, params: params) }
                } else {
                    DispatchQueue.main.async { self.busyCapture = false }
                }
                return
            case .double:
                if let img = Merge.image(original) {
                    DispatchQueue.main.async { self.doubleShot(img, params: params) }
                } else {
                    DispatchQueue.main.async { self.busyCapture = false }
                }
                return
            default:
                break
            }
            // RAW nur behalten, wenn gewünscht und ein entwickeltes Bild dabei ist
            let keepRaw = shot.raw != nil && (self.settings.keepRAW || shot.processed == nil)
            let stored = keepRaw ? original : (shot.processed ?? original)
            let ext = keepRaw ? "dng" : self.fileExtension
            if self.settings.alsoPhotos && k != .disposable, let photo = shot.processed ?? (shot.raw == nil ? original : nil) {
                AutoEdit.saveToPhotos(photo, name: FileNamer.next(mode: self.mode.rawValue)) { _ in }
            }
            let modeName = DispatchQueue.main.sync { self.mode.rawValue }
            let item = self.library.add(original: stored, raw: keepRaw, processed: keepRaw ? shot.processed : nil, params: params, ext: ext,
                                        mode: modeName, burstOf: all.count > 1 ? all.count : nil,
                                        developAt: k == .disposable ? CameraModel.nextMorning() : nil)
            DispatchQueue.main.async {
                if k == .disposable {
                    self.settings.disposableUsed += 1
                    let left = max(0, 27 - self.settings.disposableUsed)
                    self.toast = left > 0 ? "Noch \(left) Bilder. Entwicklung morgen ab 8 Uhr" : "Film voll. Entwicklung morgen ab 8 Uhr"
                }
                self.busyCapture = false
                if k != .disposable { self.finished(item) }
            }
        }
    }

    /// Mehrere Aufnahmen zusammenführen und als ein Foto ablegen
    private func finishMerged(_ images: [CIImage], label: String, merge: @escaping ([CIImage]) -> CIImage?) {
        guard let meta = pendingMeta else { DispatchQueue.main.async { self.busyCapture = false }; return }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let out = merge(images), let data = Merge.jpeg(out) else {
                DispatchQueue.main.async { self.busyCapture = false }
                return
            }
            var params = meta.0
            params.info.date = meta.1
            let modeName = DispatchQueue.main.sync { self.mode.rawValue }
            let item = self.library.add(original: data, raw: false, processed: nil, params: params, ext: "jpg", note: label, mode: modeName)
            DispatchQueue.main.async {
                self.busyCapture = false
                self.finished(item)
            }
        }
    }

    /// Nach dem Foto: Editor öffnen, oder in der Kamera bleiben und im Hintergrund entwickeln
    func finished(_ item: LibraryItem) {
        songOffer = nil
        guard settings.afterShot == "Kamera" else { job = item; return }
        picks = []
        showToast("Gesichert, wird entwickelt")
        Task.detached(priority: .userInitiated) {
            await LibraryStore.shared.develop(item)
            await self.offerSong(for: item)
        }
    }

    /// Songvorschlag zum letzten Foto, wenn die Kamera offen bleibt
    struct SongOffer: Identifiable { let item: LibraryItem; let songs: SongSuggester; var id: UUID { item.id } }

    @MainActor
    private func offerSong(for item: LibraryItem) async {
        guard settings.songSuggest, let now = LibraryStore.shared.items.first(where: { $0.id == item.id }),
              let img = LibraryStore.shared.thumbs[item.id].flatMap({ CIImage(image: $0) }) else { return }
        let s = SongSuggester()
        await s.load(img, date: item.created)
        guard s.chosen != nil, storyItem == nil else { return }
        songOffer = SongOffer(item: now, songs: s)
        try? await Task.sleep(for: .seconds(8))
        if songOffer?.id == item.id { songOffer = nil }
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

// MARK: - Motiv-Modi, Profi-Werkzeuge und Mehrfachaufnahmen

extension CameraModel {
    // Format und Metadaten

    var fileExtension: String {
        switch settings.photoFormat {
        case "JPEG": return "jpg"
        case "TIFF": return "tif"
        default: return "heic"
        }
    }

    func formatSettings() -> AVCapturePhotoSettings {
        switch settings.photoFormat {
        case "JPEG" where photoOut.availablePhotoCodecTypes.contains(.jpeg):
            return AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        case "TIFF" where photoOut.availablePhotoPixelFormatTypes.contains(kCVPixelFormatType_32BGRA):
            return AVCapturePhotoSettings(format: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        default:
            if photoOut.availablePhotoCodecTypes.contains(.hevc) {
                return AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            }
            return AVCapturePhotoSettings()
        }
    }

    /// Auflösung, Auslöseton und Metadaten (Ort, Richtung, Urheber)
    func applyOutputOptions(_ s: AVCapturePhotoSettings) {
        if let d = device {
            let wanted = settings.resolution * 1_000_000
            let dims = d.activeFormat.supportedMaxPhotoDimensions
            if let pick = dims.min(by: { abs(Int($0.width) * Int($0.height) - wanted) < abs(Int($1.width) * Int($1.height) - wanted) }),
               Int(pick.width) * Int(pick.height) <= Int(photoOut.maxPhotoDimensions.width) * Int(photoOut.maxPhotoDimensions.height) {
                s.maxPhotoDimensions = pick
            }
        }
        if #available(iOS 18.0, *), settings.shutterSound != "System", photoOut.isShutterSoundSuppressionSupported {
            s.isShutterSoundSuppressionEnabled = true
        }
        var meta = s.metadata
        let artist = settings.artist.trimmingCharacters(in: .whitespaces)
        if !artist.isEmpty {
            let year = Calendar.current.component(.year, from: Date())
            meta[kCGImagePropertyTIFFDictionary as String] = [
                kCGImagePropertyTIFFArtist as String: artist,
                kCGImagePropertyTIFFCopyright as String: "© \(year) \(artist)"
            ]
            meta[kCGImagePropertyIPTCDictionary as String] = [
                kCGImagePropertyIPTCByline as String: [artist],
                kCGImagePropertyIPTCCopyrightNotice as String: "© \(year) \(artist)"
            ]
        }
        if settings.gps, let gps = LocationService.shared.gpsMetadata() {
            meta[kCGImagePropertyGPSDictionary as String] = gps
        }
        s.metadata = meta
    }

    /// Höchste Auflösung freischalten (48 MP auf Pro-Modellen)
    func unlockMaxDimensions() {
        guard let d = device, let best = d.activeFormat.supportedMaxPhotoDimensions.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return }
        photoOut.maxPhotoDimensions = best
    }

    // Modus wechseln

    func setMode(_ m: Mode) {
        guard m != mode else { return }
        if recording != nil { stopTrails() }
        if videoRecording { stopRecording() }
        let old = mode
        mode = m
        if m.isVideo || old.isVideo { switchCaptureMode(m) }
        suggested = nil
        picks = []
        note = nil
        clearFrame()
        doubleFirst = nil
        doubleFirstCI = nil
        cloneShots = []
        cloneCount = 0
        boothLeft = 0
        if m != .pose { setPose(nil) } else if pose == nil { setPose(PoseLibrary.all.first) }
        tripod = false
        guard let d = device else { return }
        let macro = m == .macro
        let locked = settings.lensLock
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            if d.isAutoFocusRangeRestrictionSupported { d.autoFocusRangeRestriction = macro ? .near : .none }
            if d.isVirtualDevice {
                let behavior: AVCaptureDevice.PrimaryConstituentDeviceSwitchingBehavior = locked && !macro ? .locked : .auto
                d.setPrimaryConstituentDeviceSwitchingBehavior(behavior, restrictedSwitchingBehaviorConditions: [])
            }
            if d.isLowLightBoostSupported { d.automaticallyEnablesLowLightBoostWhenAvailable = m == .night }
            d.unlockForConfiguration()
        }
        if m == .disposable { resetDisposableDayIfNeeded() }
    }

    func resetDisposableDayIfNeeded() {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let today = df.string(from: Date())
        if settings.disposableDay != today {
            settings.disposableDay = today
            settings.disposableUsed = 0
        }
    }

    static func nextMorning() -> Date {
        let cal = Calendar.current
        let now = Date()
        let today8 = cal.date(bySettingHour: 8, minute: 0, second: 0, of: now) ?? now
        if cal.component(.hour, from: now) < 4 { return today8 }
        return cal.date(byAdding: .day, value: 1, to: today8) ?? today8
    }

    // Bewegungssensor pro Modus

    func modeMotion(gravity g: CMAcceleration, speed: Double) {
        lastSpeed = speed
        // Neigung: positiv = Kamera schaut nach oben
        lastPitch = asin(max(-1, min(1, g.z))) * 180 / .pi
        // Wasserwaage rastet mit leichtem Klick ein
        let level = abs(roll) < 0.6 && !flat
        if level && !wasLevel && settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6) }
        wasLevel = level
        switch mode {
        case .food:
            let a = asin(min(1, max(-1, -g.z))) * 180 / .pi
            let wasOn = abs(downSmooth - foodTarget) < 3
            downSmooth += (a - downSmooth) * 0.3
            let isOn = abs(downSmooth - foodTarget) < 3
            if abs(downSmooth - downAngle) >= 0.5 { downAngle = downSmooth }
            if isOn && !wasOn && settings.haptics { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        case .night, .longExposure:
            // Stativ: kaum Drehung über anderthalb Sekunden
            if speed < 0.02 {
                if tripodSince == nil { tripodSince = Date() }
                if let t = tripodSince, Date().timeIntervalSince(t) > 1.5, !tripod { tripod = true }
            } else if speed > 0.08 {
                tripodSince = nil
                if tripod { tripod = false }
            }
        default:
            break
        }
        if mode == .macro, speed > 0.35, toast == nil, !busyCapture {
            showToast("Ruhig halten, Makro verzeiht nichts")
        }
    }

    func showToast(_ text: String, seconds: Double = 2) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { if self.toast == text { self.toast = nil } }
    }

    // Bildanalyse pro Modus (läuft auf analysisQ)

    func modeAnalyze(_ vis: CIImage, small smallImage: () -> CIImage, now: Double, faceInShadow: Bool) {
        let m = DispatchQueue.main.sync { self.mode }
        DispatchQueue.main.async { if self.faceDark != faceInShadow { self.faceDark = faceInShadow } }

        // Tier: Körper und Augen erkennen, Fokus auf die Augen
        if m == .pet, now - lastPet > 0.25 {
            lastPet = now
            let handler = VNImageRequestHandler(ciImage: smallImage(), orientation: .up)
            let animals = VNRecognizeAnimalsRequest()
            let body = VNDetectAnimalBodyPoseRequest()
            try? handler.perform([animals, body])
            let box = animals.results?.first.map { b -> CGRect in
                let r = b.boundingBox
                return CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
            }
            var eyes: [CGPoint] = []
            if let obs = body.results?.first {
                for j in [VNAnimalBodyPoseObservation.JointName.leftEye, .rightEye] {
                    if let p = try? obs.recognizedPoint(j), p.confidence > 0.3 {
                        eyes.append(CGPoint(x: p.location.x, y: 1 - p.location.y))
                    }
                }
            }
            let focusAt: CGPoint? = eyes.isEmpty ? box.map { CGPoint(x: $0.midX, y: $0.minY + $0.height * 0.3) }
                : CGPoint(x: eyes.map(\.x).reduce(0, +) / CGFloat(eyes.count), y: eyes.map(\.y).reduce(0, +) / CGFloat(eyes.count))
            if let f = focusAt, hypot(f.x - lastPetFocus.x, f.y - lastPetFocus.y) > 0.04 {
                lastPetFocus = f
                DispatchQueue.main.async { self.focusTap(at: f) }
            }
            DispatchQueue.main.async {
                self.petBox = box
                self.petEyes = eyes
            }
        }

        // Szene erkennen: Modus vorschlagen, passende Rollen
        if m.guided && !m.isVideo, now - lastClassify > (ProcessInfo.processInfo.thermalState.rawValue >= 2 ? 4 : 1.5) {
            lastClassify = now
            // Motiv benennen: Ausschnitt im Rahmen, sonst das ganze Bild
            var region = vis
            if let c = DispatchQueue.main.sync(execute: { self.plan?.crop }) {
                let e = vis.extent
                let r = CGRect(x: e.minX + c.minX * e.width, y: e.minY + (1 - c.maxY) * e.height,
                               width: c.width * e.width, height: c.height * e.height).intersection(e)
                if r.width > 32 && r.height > 32 { region = vis.cropped(to: r) }
            }
            let crop = Composer.fixed(region, maxSide: 360)
            let sreq = VNClassifyImageRequest()
            try? VNImageRequestHandler(ciImage: crop, orientation: .up).perform([sreq])
            let name = SubjectNames.best(sreq.results ?? [])
            DevLog.shared.setLive(labels: (sreq.results ?? []).prefix(3).map { "\($0.identifier) \(String(format: "%.2f", $0.confidence))" }.joined(separator: ", "))
            DispatchQueue.main.async { if name != nil || self.plan == nil { self.subject = name } }
        }
        if (m == .auto || m == .pose), now - lastClassify < 0.01 {
            let small = smallImage()
            let req = VNClassifyImageRequest()
            try? VNImageRequestHandler(ciImage: small, orientation: .up).perform([req])
            let labels = (req.results ?? []).filter { $0.confidence > 0.3 }.map(\.identifier)
            let dark = Merge.meanLuma(small) < 0.12
            func has(_ keys: [String]) -> Bool { labels.contains { l in keys.contains { l.contains($0) } } }
            var s: Mode?
            if dark { s = .night }
            else if has(["food", "dish", "meal", "dessert", "pizza", "salad", "cake", "drink", "coffee"]) { s = .food }
            else if has(["dog", "cat", "pet", "puppy", "kitten", "animal"]) { s = .pet }
            else if has(["flower", "blossom", "insect", "butterfly", "leaf", "plant"]) { s = .macro }
            else if has(["document", "text", "screenshot", "receipt", "menu"]) { s = .text }
            var roles: [String] = []
            if has(["beach", "pool", "sand", "lake", "ocean", "sea"]) { roles += ["Chill", "Model"] }
            if has(["street", "city", "building", "urban", "graffiti", "alley"]) { roles += ["Model", "Detektiv", "Influencer"] }
            if has(["gym", "sport", "field", "court", "park", "trail"]) { roles += ["Sport", "Superheld"] }
            if has(["concert", "stage", "night", "club", "light"]) { roles += ["Rockstar", "Tanz"] }
            if has(["restaurant", "cafe", "interior", "room", "sofa"]) { roles += ["Sitzen", "Influencer"] }
            if has(["mountain", "rooftop", "sky", "cliff"]) { roles += ["Superheld"] }
            var seen = Set<String>()
            roles = roles.filter { seen.insert($0).inserted }
            DispatchQueue.main.async {
                if m == .auto { self.suggested = s == .night && !dark ? nil : s }
                self.sceneRoles = roles
            }
        }

        // RGB-Histogramm für die Profi-Anzeige
        if wantsHistogram || settings.videoHUD == "Profi", now - lastHist > 0.3 {
            lastHist = now
            let small = smallImage()
            if let h = CIFilter(name: "CIAreaHistogram", parameters: [kCIInputImageKey: small, kCIInputExtentKey: CIVector(cgRect: small.extent),
                                                                    "inputCount": 64, "inputScale": 1]),
               let out = h.outputImage {
                var px = [Float](repeating: 0, count: 64 * 4)
                Composer.ctx.render(out, toBitmap: &px, rowBytes: 64 * 16, bounds: CGRect(x: 0, y: 0, width: 64, height: 1), format: .RGBAf, colorSpace: nil)
                var ch: [[Float]] = [[], [], []]
                for i in 0..<64 { for c in 0..<3 { ch[c].append(px[i * 4 + c]) } }
                let peak = max(ch.flatMap { $0 }.max() ?? 1, 1e-6)
                let norm = ch.map { $0.map { min(1, $0 / peak) } }
                DispatchQueue.main.async { self.rgbHist = norm }
            }
        }
    }

    // Fokus-Stacking

    func shootStack() {
        guard let d = device, d.isLockingFocusWithCustomLensPositionSupported else {
            burstTarget = 1
            kind = .normal
            shoot(raw: false, flash: .off)
            return
        }
        let start = d.lensPosition
        let offsets: [Float] = [-0.1, -0.05, 0, 0.05, 0.1]
        let positions = offsets.map { min(1, max(0, start + $0)) }
        burstTarget = positions.count
        func step(_ i: Int) {
            guard i < positions.count else { return }
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.setFocusModeLocked(lensPosition: positions[i]) { _ in
                self.sessionQ.asyncAfter(deadline: .now() + 0.06) {
                    self.shoot(raw: false, flash: .off)
                    self.sessionQ.asyncAfter(deadline: .now() + 0.3) { step(i + 1) }
                }
            }
            d.unlockForConfiguration()
        }
        step(0)
        DispatchQueue.main.async { self.showToast("Fokusreihe: \(positions.count) Ebenen", seconds: 1.6) }
    }

    func restoreFocus() {
        guard let d = device, !manual, (try? d.lockForConfiguration()) != nil else { return }
        if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
        d.unlockForConfiguration()
    }

    // Belichtungsreihe

    func shootBracket(_ steps: Int) {
        guard let d = device else { return }
        let biases: [Float]
        switch steps {
        case 7: biases = [-3, -2, -1, 0, 1, 2, 3]
        case 5: biases = [-2, -1, 0, 1, 2]
        default: biases = [-2, 0, 2]
        }
        let n = min(biases.count, photoOut.maxBracketedCapturePhotoCount)
        let list = biases.prefix(n).map {
            AVCaptureAutoExposureBracketedStillImageSettings.autoExposureSettings(exposureTargetBias: min(max($0, d.minExposureTargetBias), d.maxExposureTargetBias))
        }
        let fmt: [String: Any] = photoOut.availablePhotoCodecTypes.contains(.hevc) ? [AVVideoCodecKey: AVVideoCodecType.hevc] : [:]
        let s = AVCapturePhotoBracketSettings(rawPixelFormatType: 0, processedFormat: fmt, bracketedSettings: Array(list))
        s.isLensStabilizationEnabled = photoOut.isLensStabilizationDuringBracketedCaptureSupported
        orientConnections()
        photoOut.capturePhoto(with: s, delegate: self)
    }

    // Nacht mit Stativ: lange Belichtung

    func setLongExposure() {
        guard let d = device, d.isExposureModeSupported(.custom), (try? d.lockForConfiguration()) != nil else { return }
        let maxDur = min(d.activeFormat.maxExposureDuration.seconds, 1.0)
        let cur = d.exposureDuration.seconds * Double(d.iso)
        let iso = Float(min(max(cur / maxDur, Double(d.activeFormat.minISO)), Double(d.activeFormat.maxISO)))
        d.setExposureModeCustom(duration: CMTime(seconds: maxDur, preferredTimescale: 1_000_000), iso: iso, completionHandler: nil)
        d.unlockForConfiguration()
        Thread.sleep(forTimeInterval: 0.25)
    }

    func restoreExposure() {
        guard let d = device, !manual, (try? d.lockForConfiguration()) != nil else { return }
        if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
        d.unlockForConfiguration()
    }

    // Langzeit aus dem Sucher: Lichtspuren (Maximum) oder seidiges Wasser (Mittelwert)

    func startTrails() {
        let maxMode = trailsMax
        let dur = exposureSeconds
        recording = 0
        trailQ.async {
            self.trailAccum = nil
            self.trailRef = nil
            self.trailCount = 0
            self.trailMaxMode = maxMode
            self.trailDuration = dur
            self.trailStart = CACurrentMediaTime()
            self.videoQ.async { self.trailActive = true }
        }
    }

    func feedTrails(_ frame: CIImage) {
        let img = Composer.origin(frame)
        trailQ.async {
            let elapsed = CACurrentMediaTime() - self.trailStart
            if elapsed > self.trailDuration {
                self.videoQ.async {
                    guard self.trailActive else { return }
                    self.trailActive = false
                    self.trailQ.async { self.finishTrails() }
                }
                return
            }
            var f = img
            if let ref = self.trailRef {
                if !self.trailMaxMode { f = Merge.align(f, to: ref) }
            } else {
                self.trailRef = img
            }
            self.trailCount += 1
            let n = Double(self.trailCount)
            if let acc = self.trailAccum {
                let next: CIImage
                if self.trailMaxMode {
                    next = f.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: acc])
                } else {
                    next = f.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: f, kCIInputImageKey: acc, kCIInputTimeKey: 1.0 / n])
                }
                // fest rendern, sonst wächst der Filtergraph mit jedem Bild
                if let cg = Composer.ctx.createCGImage(next, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) {
                    self.trailAccum = CIImage(cgImage: cg)
                }
            } else {
                self.trailAccum = f
            }
            let preview = self.trailAccum
            let progress = min(1, elapsed / self.trailDuration)
            self.renderer?.overrideImage = preview
            DispatchQueue.main.async { self.recording = progress }
        }
    }

    func stopTrails() {
        videoQ.async {
            guard self.trailActive else { return }
            self.trailActive = false
            self.trailQ.async { self.finishTrails() }
        }
    }

    private func finishTrails() {
        let acc = trailAccum
        let label = trailMaxMode ? "Lichtspuren, \(trailCount) Bilder" : "Langzeit, \(trailCount) Bilder"
        trailAccum = nil
        renderer?.overrideImage = nil
        DispatchQueue.main.async { self.recording = nil }
        guard let acc, let data = Merge.jpeg(acc) else { return }
        var params = EditParams()
        params.aspect = DispatchQueue.main.sync { self.aspect }
        params.info.date = Date()
        let item = library.add(original: data, raw: false, processed: nil, params: params, ext: "jpg", note: label, mode: Mode.longExposure.rawValue)
        DispatchQueue.main.async { self.job = item }
    }

    // Fotoautomat: vier Bilder mit Countdown, danach ein Streifen

    func startBooth() {
        guard boothLeft == 0 else { return }
        boothImages = []
        boothLeft = 4
        boothCountdown()
    }

    private func boothCountdown() {
        countdown = 3
        func tick() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard let c = self.countdown, self.boothLeft > 0 else { return }
                if c > 1 {
                    self.countdown = c - 1
                    if self.settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                    tick()
                } else {
                    self.countdown = nil
                    self.capture()
                }
            }
        }
        tick()
    }

    func boothShot(_ cg: CGImage) {
        boothImages.append(cg)
        busyCapture = false
        boothLeft = max(0, 4 - boothImages.count)
        if boothLeft > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.boothCountdown() }
            return
        }
        let imgs = boothImages
        boothImages = []
        DispatchQueue.global(qos: .userInitiated).async {
            guard let strip = Merge.strip(imgs), let data = Merge.jpeg(CIImage(cgImage: strip)) else { return }
            var params = EditParams()
            params.freeAspect = true
            params.auto = false
            params.info.date = Date()
            let item = self.library.add(original: data, raw: false, processed: nil, params: params, ext: "jpg", note: "Fotostreifen", mode: Mode.booth.rawValue)
            DispatchQueue.main.async { self.job = item }
        }
    }

    // Mehrfachbelichtung: erstes Bild bleibt als Geist im Sucher

    func doubleShot(_ img: CIImage, params: EditParams) {
        busyCapture = false
        guard let first = doubleFirstCI else {
            doubleFirstCI = img
            let small = Composer.downscaled(img, maxSide: 900)
            doubleFirst = Composer.ctx.createCGImage(small, from: small.extent).map { UIImage(cgImage: $0) }
            showToast("Jetzt das zweite Motiv")
            return
        }
        doubleFirstCI = nil
        doubleFirst = nil
        let b = blend
        DispatchQueue.global(qos: .userInitiated).async {
            let merged = Merge.double(first, img, mode: b)
            guard let data = Merge.jpeg(merged) else { return }
            let item = self.library.add(original: data, raw: false, processed: nil, params: params, ext: "jpg",
                                        note: "Doppelbelichtung, \(b.rawValue)", mode: Mode.double.rawValue)
            DispatchQueue.main.async { self.job = item }
        }
    }

    // AE/AF-Sperre (langes Drücken im Sucher, halber Druck auf die Kamerasteuerung)

    func toggleAELock(at p: CGPoint? = nil) {
        if let p { focusTap(at: p) }
        let lock = !aeLocked
        aeLocked = lock
        if settings.haptics { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
        guard let d = device else { return }
        sessionQ.asyncAfter(deadline: .now() + (p == nil ? 0 : 0.4)) {
            guard (try? d.lockForConfiguration()) != nil else { return }
            if lock {
                if d.isExposureModeSupported(.locked) { d.exposureMode = .locked }
                if d.isFocusModeSupported(.locked) { d.focusMode = .locked }
            } else {
                if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            }
            d.unlockForConfiguration()
        }
    }

    // Weißabgleich in Kelvin und Tönung, Graukarte

    func setWhiteBalance(kelvin: Float? = nil, tint: Float? = nil) {
        guard let d = device, d.isWhiteBalanceModeSupported(.locked) else { return }
        if let kelvin { wbKelvin = kelvin }
        if let tint { wbTint = tint }
        wbManual = true
        let k = wbKelvin, t = wbTint
        sessionQ.async {
            var g = d.deviceWhiteBalanceGains(for: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: k, tint: t))
            g = CameraModel.clampGains(g, max: d.maxWhiteBalanceGain)
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
            d.unlockForConfiguration()
        }
    }

    /// Graukarte: aktuelles Bild als neutral annehmen
    func grayCard() {
        guard let d = device, d.isWhiteBalanceModeSupported(.locked) else { return }
        sessionQ.async {
            let g = CameraModel.clampGains(d.grayWorldDeviceWhiteBalanceGains, max: d.maxWhiteBalanceGain)
            let tt = d.temperatureAndTintValues(for: g)
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
            d.unlockForConfiguration()
            DispatchQueue.main.async {
                self.wbManual = true
                self.wbKelvin = tt.temperature
                self.wbTint = tt.tint
                self.showToast("Weiß gesetzt: \(Int(tt.temperature)) K")
            }
        }
    }

    func autoWhiteBalance() {
        guard let d = device, d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) else { return }
        wbManual = false
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.whiteBalanceMode = .continuousAutoWhiteBalance
            d.unlockForConfiguration()
        }
    }

    static func clampGains(_ g: AVCaptureDevice.WhiteBalanceGains, max m: Float) -> AVCaptureDevice.WhiteBalanceGains {
        var o = g
        o.redGain = min(max(1, g.redGain), m)
        o.greenGain = min(max(1, g.greenGain), m)
        o.blueGain = min(max(1, g.blueGain), m)
        return o
    }

    func setLensLock(_ on: Bool) {
        settings.lensLock = on
        guard let d = device, d.isVirtualDevice else { return }
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.setPrimaryConstituentDeviceSwitchingBehavior(on ? .locked : .auto, restrictedSwitchingBehaviorConditions: [])
            d.unlockForConfiguration()
        }
    }

    /// Ein Geräusch, damit das Tier in die Kamera schaut
    func petSound(_ s: SoundKit.Call) {
        SoundKit.shared.play(s)
    }
}

// MARK: - Kamerasteuerung (iPhone 16 und neuer)

extension CameraModel: AVCaptureSessionControlsDelegate {
    /// Zoom, Belichtung und Modus auf der Kamerasteuerungs-Taste
    func installControls(_ d: AVCaptureDevice) {
        guard session.supportsControls else { return }
        session.beginConfiguration()
        for c in session.controls { session.removeControl(c) }
        session.setControlsDelegate(self, queue: sessionQ)
        let zoomCtl = AVCaptureSystemZoomSlider(device: d) { [weak self] factor in
            guard let self else { return }
            DispatchQueue.main.async { self.zoom = factor / self.baseZoom }
        }
        let bias = AVCaptureSystemExposureBiasSlider(device: d)
        let titles = Mode.allCases.map(\.rawValue)
        let picker = AVCaptureIndexPicker("Modus", symbolName: "camera.aperture", localizedIndexTitles: titles)
        picker.selectedIndex = Mode.allCases.firstIndex(of: .auto) ?? 0
        picker.setActionQueue(.main) { [weak self] i in
            guard let self, Mode.allCases.indices.contains(i) else { return }
            self.setMode(Mode.allCases[i])
        }
        for c in [zoomCtl, bias, picker] as [AVCaptureControl] where session.canAddControl(c) {
            session.addControl(c)
        }
        session.commitConfiguration()
    }

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {
        DispatchQueue.main.async { self.controlsFullscreen = true }
    }
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {
        DispatchQueue.main.async { self.controlsFullscreen = false }
    }
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}

// MARK: - Video

extension CameraModel {
    /// Wechsel zwischen Foto- und Video-Aufbau der Session
    func switchCaptureMode(_ m: Mode) {
        let q: VideoQuality
        switch m {
        case .slowmo: q = VideoQuality(width: 1920, height: 1080, fps: 240)
        case .timelapse: q = VideoQuality(width: 3840, height: 2160, fps: 30)
        case .cinema: q = VideoQuality(width: 3840, height: 2160, fps: 24)
        default: q = settings.speedRamp ? VideoQuality(width: 1920, height: 1080, fps: 120) : VideoQuality.from(settings.videoQuality)
        }
        let video = m.isVideo
        let audio = video && settings.videoAudio && (m == .cinema || (m == .video && !settings.speedRamp))
        let stab = settings.videoStab && m != .timelapse
        let follow = settings.videoFollow && (m == .video || m == .slowmo)
        fx.bars = m == .cinema && held != 0
        fx.setGrade(grade)
        if audio { AVCaptureDevice.requestAccess(for: .audio) { _ in } }
        let target: AspectRatio = video ? .r9x16 : photoAspect
        frameAspect = video ? 9.0 / 16.0 : 3.0 / 4.0
        setAspect(target)
        sessionQ.async {
            guard let d = self.device else { return }
            self.session.beginConfiguration()
            var real = q
            if video {
                self.session.sessionPreset = .inputPriority
                if let f = CameraModel.bestFormat(d, q) {
                    let maxFPS = f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? Double(q.fps)
                    real.fps = Int(min(Double(q.fps), maxFPS).rounded())
                    if (try? d.lockForConfiguration()) != nil {
                        d.activeFormat = f
                        let dur = CMTime(value: 1, timescale: CMTimeScale(real.fps))
                        d.activeVideoMinFrameDuration = dur
                        d.activeVideoMaxFrameDuration = dur
                        d.unlockForConfiguration()
                    }
                }
            } else if self.session.canSetSessionPreset(.photo) {
                self.session.sessionPreset = .photo
            }
            // Ton nur für Video und Kino
            if audio, self.audioInput == nil, let mic = AVCaptureDevice.default(for: .audio),
               let ai = try? AVCaptureDeviceInput(device: mic), self.session.canAddInput(ai) {
                self.session.addInput(ai)
                self.audioInput = ai
                if self.session.canAddOutput(self.audioOut) {
                    self.session.addOutput(self.audioOut)
                    self.audioOut.setSampleBufferDelegate(self, queue: self.videoQ)
                }
            } else if !audio, let ai = self.audioInput {
                self.session.removeInput(ai)
                self.session.removeOutput(self.audioOut)
                self.audioInput = nil
            }
            if let c = self.videoOut.connection(with: .video), c.isVideoStabilizationSupported {
                c.preferredVideoStabilizationMode = video && stab ? .cinematicExtendedEnhanced : .off
            }
            self.orientConnections()
            self.session.commitConfiguration()
            self.unlockMaxDimensions()
            let fps = Double(real.fps)
            self.videoQ.async {
                self.videoActive = video
                self.followActive = follow
                self.recordFPS = fps
            }
            DispatchQueue.main.async {
                self.activeQuality = real
                self.updateStorage()
            }
        }
    }

    static func bestFormat(_ d: AVCaptureDevice, _ q: VideoQuality) -> AVCaptureDevice.Format? {
        let sized = d.formats.filter { f in
            let dim = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return Int(dim.width) == q.width && Int(dim.height) == q.height
        }
        func maxFPS(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        let full = sized.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange }
        let pool = full.isEmpty ? sized : full
        // gewünschte Bildrate oder die höchste, die es gibt
        if let exact = pool.last(where: { maxFPS($0) >= Double(q.fps) - 0.5 }) { return exact }
        return pool.max { maxFPS($0) < maxFPS($1) }
    }

    func updateStorage() {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let free = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage else { return }
        let bytesPerMinute = Double(activeQuality.bitrate) / 8 * 60
        storageMinutes = Int(Double(free) / max(1, bytesPerMinute))
    }

    func startRecording() {
        let q = activeQuality, m = mode
        let audio = audioInput != nil
        let ramp = m == .video && settings.speedRamp
        let rec = VideoRecorder(quality: q, timeScale: m == .slowmo ? Double(q.fps) / 30 : 1,
                                keepEvery: m == .timelapse ? max(2, settings.timelapseEvery) : 1, audio: audio && !ramp, ramp: ramp)
        rec.slowFactor = max(2, Double(q.fps) / 30)
        rec.turn = held
        fx.bars = m == .cinema && held != 0
        let dolly = dollyOn && m == .video
        if dolly { showToast("Langsam rückwärts gehen, Motiv bleibt gleich groß", seconds: 3) }
        analysisQ.async { self.dollyFlag = dolly; self.dollyRef = nil }
        rampSlow = false
        fx.setGrade(grade)
        clearFrame()
        videoTip = nil
        videoQ.async {
            rec.audioHint = self.audioHint
            self.fx.resetFollow()
            self.recorder = rec
        }
        analysisQ.async { self.isRecordingFlag = true }
        videoRecording = true
        videoTime = 0
        recordStart = Date()
        if settings.haptics { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        recordTimer?.invalidate()
        let limit = scenePlan.flatMap { $0.shots.indices.contains(sceneIndex) ? $0.shots[sceneIndex].seconds : nil }
        recordTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.videoTime = Date().timeIntervalSince(self.recordStart)
            if let limit, self.videoTime >= limit + 0.2 { self.stopRecording() }
        }
    }

    func stopRecording() {
        guard videoRecording else { return }
        videoRecording = false
        recordTimer?.invalidate()
        recordTimer = nil
        videoTip = nil
        analysisQ.async { self.isRecordingFlag = false; self.dollyFlag = false; self.dollyRef = nil }
        rampSlow = false
        if settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        let m = mode
        let inScene = scenePlan != nil
        videoQ.async {
            guard let rec = self.recorder else { return }
            self.recorder = nil
            let dur = rec.duration
            rec.finish { url in
                DispatchQueue.main.async {
                    guard let url else { self.showToast("Clip konnte nicht gespeichert werden"); return }
                    if inScene { self.sceneShotDone(url); return }
                    let item = self.library.addVideo(url, mode: m.rawValue, duration: dur)
                    self.lastClip = item
                    self.showToast("Clip in der Bibliothek  ·  " + VideoScreen.time(dur))
                    self.updateStorage()
                }
            }
        }
    }

    func setFollow(_ on: Bool) {
        settings.videoFollow = on
        let active = on && (mode == .video || mode == .slowmo)
        videoQ.async { self.followActive = active; self.fx.resetFollow() }
    }

    /// Läuft auf analysisQ: Motiv für Mitziehen, Live-Tipps
    func videoAnalyze(_ full: CIImage, now: Double, subject: CGRect?, exposure: ExposureAdvice) {
        let m = DispatchQueue.main.sync { self.mode }
        guard m.isVideo else { return }
        fx.setSubject(subject)
        if !isRecordingFlag {
            let shot: SceneShot? = DispatchQueue.main.sync {
                guard let p = self.scenePlan, p.shots.indices.contains(self.sceneIndex) else { return nil }
                return p.shots[self.sceneIndex]
            }
            if let shot {
                let hint = CameraModel.framingHint(shot, subject: subject, pitch: lastPitch)
                DispatchQueue.main.async { if self.sceneHint != hint { self.sceneHint = hint } }
            }
        }
        if isRecordingFlag, dollyFlag, let s = subject, s.height > 0.05 {
            dollyStep(height: s.height)
        }
        // Speed-Ramp automatisch bei einem Sprung: Motiv schnell nach oben
        if isRecordingFlag, settings.speedRamp, m == .video, let s = subject {
            if let (y, t) = lastSubjectY, now - t > 0.05 {
                let v = (y - s.midY) / CGFloat(now - t)
                if v > 0.9 { DispatchQueue.main.async { self.pulseSlow() } }
            }
            lastSubjectY = (s.midY, now)
        }
        guard isRecordingFlag, settings.videoTips else { return }
        var tip: String?
        if lastSpeed > 0.6 { tip = "Ruhiger halten" }
        else if exposure.mean < 0.12 { tip = "Mehr Licht, das Bild rauscht" }
        else if let s = subject {
            if s.width * s.height < 0.015 { tip = "Näher ran" }
            else if !settings.videoFollow && (s.midX < 0.12 || s.midX > 0.88) { tip = "Motiv läuft aus dem Bild" }
        }
        // Tipps stehen mindestens anderthalb Sekunden, sonst flackern sie
        DispatchQueue.main.async {
            if tip != self.videoTip, now - self.tipSince > 1.5 || self.videoTip == nil {
                self.videoTip = tip
                self.tipSince = now
            }
        }
    }
}

// MARK: - Doppelgänger

extension CameraModel {
    /// Jede Aufnahme kommt dazu, das letzte Ergebnis bleibt als Geist im Sucher
    func cloneShot(_ img: CIImage, params: EditParams) {
        busyCapture = false
        cloneShots.append(img)
        cloneParams = params
        cloneCount = cloneShots.count
        let small = Composer.downscaled(img, maxSide: 900)
        doubleFirst = Composer.ctx.createCGImage(small, from: small.extent).map { UIImage(cgImage: $0) }
        if cloneShots.count >= 4 { finishClone() } else {
            showToast(cloneShots.count == 1 ? "Jetzt woanders hinstellen und nochmal" : "Noch eine Kopie oder Fertig")
        }
    }

    func cancelClone() {
        cloneShots = []
        cloneCount = 0
        doubleFirst = nil
    }

    func finishClone() {
        let shots = cloneShots
        guard shots.count >= 2, let params = cloneParams else { return }
        cloneShots = []
        cloneCount = 0
        doubleFirst = nil
        showToast("Klone werden zusammengesetzt", seconds: 3)
        DispatchQueue.global(qos: .userInitiated).async {
            guard let merged = Merge.clones(shots), let data = Merge.jpeg(merged) else {
                DispatchQueue.main.async { self.showToast("Zusammensetzen fehlgeschlagen") }
                return
            }
            let item = self.library.add(original: data, raw: false, processed: nil, params: params, ext: "jpg",
                                        note: "Doppelgänger, \(shots.count) Mal", mode: Mode.clone.rawValue)
            DispatchQueue.main.async { self.job = item }
        }
    }
}

// MARK: - Speed-Ramp, Dolly-Zoom

extension CameraModel {
    func setRampSlow(_ on: Bool) {
        guard rampSlow != on else { return }
        rampSlow = on
        if on && settings.haptics { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
        videoQ.async { self.recorder?.slow = on }
    }

    /// Kurze Zeitlupe, z. B. beim Sprung
    func pulseSlow() {
        guard videoRecording, !rampSlow else { return }
        setRampSlow(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { self.setRampSlow(false) }
    }

    func setSpeedRamp(_ on: Bool) {
        settings.speedRamp = on
        if on { dollyOn = false }
        if mode == .video { switchCaptureMode(.video) }
    }

    func setDolly(_ on: Bool) {
        dollyOn = on
        if on, settings.speedRamp { setSpeedRamp(false) }
        if on, settings.videoFollow { setFollow(false) }
    }

    /// analysisQ: Zoom so nachführen, dass das Motiv gleich groß bleibt
    private func dollyStep(height h: CGFloat) {
        guard let d = device else { return }
        guard let ref = dollyRef else { dollyRef = h; return }
        let cur = d.videoZoomFactor
        let ratio = pow(ref / h, 0.6)
        let target = min(max(cur * ratio, d.minAvailableVideoZoomFactor), min(d.maxAvailableVideoZoomFactor, 15))
        guard abs(target - cur) / cur > 0.01 else { return }
        sessionQ.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.ramp(toVideoZoomFactor: target, withRate: 6)
            d.unlockForConfiguration()
            DispatchQueue.main.async { self.zoom = target / self.baseZoom }
        }
    }
}

// MARK: - Szenen-Generator

extension CameraModel {
    func startScene(_ plan: ScenePlan) {
        if !mode.isVideo || mode == .timelapse || mode == .slowmo { setMode(.video) }
        sceneClips = []
        sceneIndex = 0
        scenePlan = plan
        sceneHint = nil
        showToast("\(plan.shots.count) Shots. Jeder stoppt von selbst", seconds: 2.5)
    }

    func cancelScene() {
        if videoRecording { stopRecording() }
        sceneClips.forEach { try? FileManager.default.removeItem(at: $0) }
        sceneClips = []
        scenePlan = nil
        sceneHint = nil
    }

    func skipShot() {
        guard let p = scenePlan else { return }
        if sceneIndex + 1 < p.shots.count { sceneIndex += 1 } else { finishScene() }
    }

    /// Ein Shot ist fertig: weiter zum nächsten oder alles zusammensetzen
    func sceneShotDone(_ url: URL) {
        sceneClips.append(url)
        guard let p = scenePlan else { return }
        if sceneIndex + 1 < p.shots.count {
            sceneIndex += 1
            if settings.haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        } else {
            finishScene()
        }
    }

    func finishScene() {
        let clips = sceneClips
        let title = scenePlan?.genre ?? "Szene"
        scenePlan = nil
        sceneHint = nil
        sceneClips = []
        guard !clips.isEmpty else { return }
        sceneBusy = true
        showToast("Szene wird geschnitten", seconds: 4)
        Task {
            let out = await ClipEditor.concat(clips)
            clips.forEach { try? FileManager.default.removeItem(at: $0) }
            await MainActor.run {
                self.sceneBusy = false
                guard let out else { self.showToast("Schneiden fehlgeschlagen"); return }
                let d = (try? AVURLAsset(url: out).duration.seconds) ?? 0
                var item = self.library.addVideo(out, mode: "Szene", duration: d)
                item.note = title
                self.library.save(item)
                self.lastClip = item
                self.lastClipOpen = item
            }
        }
    }

    /// Hinweis, bis Größe und Winkel zum Shot passen
    static func framingHint(_ shot: SceneShot, subject: CGRect?, pitch: Double) -> String? {
        switch shot.angle {
        case .low where pitch < 8: return "Tiefer gehen, nach oben filmen"
        case .high where pitch > -8: return "Höher halten, nach unten filmen"
        default: break
        }
        guard shot.framing != .detail else { return nil }
        guard let s = subject else { return "Motiv ins Bild holen" }
        let r = shot.targetHeight
        if s.height < r.lowerBound { return "Näher ran" }
        if s.height > r.upperBound { return "Weiter weg" }
        return nil
    }
}
