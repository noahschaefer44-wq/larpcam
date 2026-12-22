import Foundation
import CoreLocation
import AVFoundation
import AVKit
import Speech
import SwiftUI
import ImageIO

/// Ort und Himmelsrichtung für die Foto-Metadaten, nur wenn eingeschaltet
final class LocationService: NSObject, CLLocationManagerDelegate {
    static let shared = LocationService()
    private let manager = CLLocationManager()
    private let lock = NSLock()
    private var location: CLLocation?
    private var heading: CLHeading?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    func start() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        lock.lock(); location = locations.last; lock.unlock()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        lock.lock(); heading = newHeading; lock.unlock()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }

    func gpsMetadata() -> [String: Any]? {
        lock.lock()
        let loc = location, head = heading
        lock.unlock()
        guard let loc, Date().timeIntervalSince(loc.timestamp) < 300 else { return nil }
        let c = loc.coordinate
        var d: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: abs(c.latitude),
            kCGImagePropertyGPSLatitudeRef as String: c.latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude as String: abs(c.longitude),
            kCGImagePropertyGPSLongitudeRef as String: c.longitude >= 0 ? "E" : "W",
            kCGImagePropertyGPSAltitude as String: abs(loc.altitude),
            kCGImagePropertyGPSAltitudeRef as String: loc.altitude >= 0 ? 0 : 1,
            kCGImagePropertyGPSHPositioningError as String: loc.horizontalAccuracy
        ]
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy:MM:dd"
        d[kCGImagePropertyGPSDateStamp as String] = f.string(from: loc.timestamp)
        f.dateFormat = "HH:mm:ss.SS"
        d[kCGImagePropertyGPSTimeStamp as String] = f.string(from: loc.timestamp)
        if let h = head, h.headingAccuracy >= 0 {
            d[kCGImagePropertyGPSImgDirection as String] = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
            d[kCGImagePropertyGPSImgDirectionRef as String] = h.trueHeading >= 0 ? "T" : "M"
        }
        return d
    }
}

/// Selbst erzeugte Töne: Auslöser und Lockrufe für Tiere. Keine Aufnahmen fremder Kameras.
final class SoundKit {
    static let shared = SoundKit()
    enum Call: String, CaseIterable, Identifiable {
        case squeak = "Quietschen", whistle = "Pfeifen", rustle = "Rascheln"
        var id: String { rawValue }
    }
    static let shutters = ["System", "Mechanisch", "Leise", "Film"]

    private var players: [String: AVAudioPlayer] = [:]
    private let rate = 44_100.0

    func play(_ c: Call) { play(key: c.rawValue) { self.call(c) } }

    func shutter(_ name: String) {
        guard name != "System" else { return }
        play(key: "shutter-" + name) { self.shutterSamples(name) }
    }

    private func play(key: String, make: () -> [Float]) {
        let p: AVAudioPlayer
        if let cached = players[key] {
            p = cached
        } else {
            guard let made = try? AVAudioPlayer(data: wav(make())) else { return }
            players[key] = made
            p = made
        }
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        p.currentTime = 0
        p.play()
    }

    private func call(_ c: Call) -> [Float] {
        switch c {
        case .squeak:
            // zwei schnelle, steigende Pieptöne wie ein Quietschspielzeug
            return (0..<2).flatMap { k -> [Float] in
                tone(seconds: 0.12) { t in 1800 + 2600 * t / 0.12 + Double(k) * 300 } + silence(0.05)
            }
        case .whistle:
            return tone(seconds: 0.45) { t in 2200 + 500 * sin(t * 2 * .pi * 6) }
        case .rustle:
            var out: [Float] = []
            var last: Float = 0
            for i in 0..<Int(rate * 0.6) {
                let env = Float(0.5 + 0.5 * sin(Double(i) / rate * 2 * .pi * 9))
                let n = Float.random(in: -1...1)
                last = last * 0.6 + n * 0.4
                out.append((n - last) * env * 0.5)
            }
            return out
        }
    }

    private func shutterSamples(_ name: String) -> [Float] {
        switch name {
        case "Leise":
            return click(decay: 0.004, level: 0.25)
        case "Film":
            // Verschluss, kurze Pause, Filmtransport
            var out = click(decay: 0.008, level: 0.7) + silence(0.06) + click(decay: 0.006, level: 0.5)
            for i in 0..<Int(rate * 0.18) {
                let t = Double(i) / rate
                let ratchet = sin(t * 2 * .pi * 55) > 0.9 ? Float.random(in: -0.4...0.4) : 0
                out.append(ratchet * Float(1 - t / 0.18))
            }
            return out
        default:
            return click(decay: 0.01, level: 0.8) + silence(0.045) + click(decay: 0.012, level: 0.6)
        }
    }

    private func click(decay: Double, level: Float) -> [Float] {
        (0..<Int(rate * decay * 6)).map { i in
            let t = Double(i) / rate
            let body = sin(t * 2 * .pi * 900) * 0.4 + Double.random(in: -1...1) * 0.6
            return Float(body * exp(-t / decay)) * level
        }
    }

    private func tone(seconds: Double, freq: (Double) -> Double) -> [Float] {
        var phase = 0.0
        return (0..<Int(rate * seconds)).map { i in
            let t = Double(i) / rate
            phase += 2 * .pi * freq(t) / rate
            let env = min(1, t / 0.01) * min(1, (seconds - t) / 0.03)
            return Float(sin(phase) * env * 0.6)
        }
    }

    private func silence(_ s: Double) -> [Float] { [Float](repeating: 0, count: Int(rate * s)) }

    private func wav(_ samples: [Float]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let bytes = UInt32(samples.count * 2)
        d.append("RIFF".data(using: .ascii)!); u32(36 + bytes)
        d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1)
        u32(UInt32(rate)); u32(UInt32(rate) * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(bytes)
        for s in samples { u16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32_000))) }
        return d
    }
}

/// Auslösen per Stimme: „Cheese“, „Foto“, „Bitte lächeln“, „Auslösen“
final class VoiceTrigger: ObservableObject {
    @Published var listening = false
    @Published var denied = false
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "de-DE"))
    private var lastFire = Date.distantPast
    var onTrigger: (() -> Void)?
    static let words = ["cheese", "chees", "foto", "photo", "auslösen", "lächeln", "larp"]

    func start() {
        guard !listening else { return }
        SFSpeechRecognizer.requestAuthorization { status in
            AVAudioApplication.requestRecordPermission { ok in
                DispatchQueue.main.async {
                    guard status == .authorized, ok else { self.denied = true; return }
                    self.begin()
                }
            }
        }
    }

    private func begin() {
        guard let recognizer, recognizer.isAvailable else { denied = true; return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
        try? session.setActive(true, options: [])
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buf, _ in req.append(buf) }
        engine.prepare()
        guard (try? engine.start()) != nil else { return }
        listening = true
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            if let text = result?.bestTranscription.segments.last?.substring.lowercased(),
               VoiceTrigger.words.contains(where: { text.contains($0) }),
               Date().timeIntervalSince(self.lastFire) > 2 {
                self.lastFire = Date()
                DispatchQueue.main.async { self.onTrigger?() }
            }
            // Erkennung läuft höchstens etwa eine Minute, danach neu starten
            if error != nil || result?.isFinal == true {
                DispatchQueue.main.async {
                    guard self.listening else { return }
                    self.halt()
                    // kurze Pause: bei einem dauerhaften Fehler sonst eine Endlosschleife auf voller Last
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if self.listening { self.begin() } }
                }
            }
        }
    }

    private func halt() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
    }

    func stop() {
        guard listening else { return }
        listening = false
        halt()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}

/// Lautstärketasten und Kamerasteuerung lösen aus
struct HardwareShutter: UIViewRepresentable {
    let fire: () -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = true
        v.backgroundColor = .clear
        let i = AVCaptureEventInteraction { event in
            if event.phase == .ended { context.coordinator.fire() }
        }
        v.addInteraction(i)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.fire = fire }

    func makeCoordinator() -> Coordinator { Coordinator(fire: fire) }
    final class Coordinator { var fire: () -> Void; init(fire: @escaping () -> Void) { self.fire = fire } }
}
