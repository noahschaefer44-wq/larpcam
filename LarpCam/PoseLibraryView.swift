import SwiftUI
import PhotosUI
import Vision

/// Eigene Posen aus Fotos („Pose kopieren“), gespeichert in den Einstellungen
enum CustomPoses {
    private static let key = "customPoses"
    private struct Stored: Codable { var id: Int; var name: String; var joints: [String: [Double]]; var group: String }

    static func load() -> [Pose] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([Stored].self, from: d) else { return [] }
        return list.map { s in
            Pose(id: s.id, name: s.name, role: "Eigene", joints: s.joints.mapValues { CGPoint(x: $0[0], y: $0[1]) },
                 group: s.group, audience: ["Sie", "Er"], postures: ["Stehend"])
        }
    }

    static func save(_ p: Pose) {
        var list = (try? JSONDecoder().decode([Stored].self, from: UserDefaults.standard.data(forKey: key) ?? Data())) ?? []
        list.insert(Stored(id: p.id, name: p.name, joints: p.joints.mapValues { [Double($0.x), Double($0.y)] }, group: p.group), at: 0)
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(list.prefix(30))), forKey: key)
    }

    static func delete(_ id: Int) {
        var list = (try? JSONDecoder().decode([Stored].self, from: UserDefaults.standard.data(forKey: key) ?? Data())) ?? []
        list.removeAll { $0.id == id }
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }

    /// Körperhaltung aus einem Foto lesen und als Pose ablegen
    static func fromPhoto(_ cg: CGImage) -> Pose? {
        let req = VNDetectHumanBodyPoseRequest()
        try? VNImageRequestHandler(cgImage: cg).perform([req])
        guard let obs = req.results?.max(by: { ($0.confidence) < ($1.confidence) }),
              let pts = try? obs.recognizedPoints(.all) else { return nil }
        let aspect = CGFloat(cg.width) / CGFloat(cg.height)
        func p(_ n: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            guard let v = pts[n], v.confidence > 0.2 else { return nil }
            return CGPoint(x: v.location.x * aspect, y: 1 - v.location.y)
        }
        guard let ls = p(.leftShoulder), let rs = p(.rightShoulder) else { return nil }
        // l = links im Bild
        let personLeftIsImageLeft = ls.x < rs.x
        func side(_ imgLeft: Bool, _ left: VNHumanBodyPoseObservation.JointName, _ right: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            imgLeft == personLeftIsImageLeft ? p(left) : p(right)
        }
        var j: [String: CGPoint] = [:]
        j["lS"] = side(true, .leftShoulder, .rightShoulder); j["rS"] = side(false, .leftShoulder, .rightShoulder)
        j["lE"] = side(true, .leftElbow, .rightElbow); j["rE"] = side(false, .leftElbow, .rightElbow)
        j["lW"] = side(true, .leftWrist, .rightWrist); j["rW"] = side(false, .leftWrist, .rightWrist)
        j["lH"] = side(true, .leftHip, .rightHip); j["rH"] = side(false, .leftHip, .rightHip)
        j["lK"] = side(true, .leftKnee, .rightKnee); j["rK"] = side(false, .leftKnee, .rightKnee)
        j["lA"] = side(true, .leftAnkle, .rightAnkle); j["rA"] = side(false, .leftAnkle, .rightAnkle)
        j["neck"] = p(.neck) ?? CGPoint(x: (ls.x + rs.x) / 2, y: (ls.y + rs.y) / 2)
        j["head"] = p(.nose).map { CGPoint(x: $0.x, y: $0.y - 0.01) } ?? j["neck"].map { CGPoint(x: $0.x, y: $0.y - 0.08) }
        let ys = j.values.map(\.y), xs = j.values.map(\.x)
        let minY = (ys.min() ?? 0) - 0.07, maxY = (ys.max() ?? 1) + 0.02
        let cx = ((xs.min() ?? 0) + (xs.max() ?? 1)) / 2
        let h = max(0.1, maxY - minY)
        let joints = j.mapValues { CGPoint(x: 0.5 + ($0.x - cx) / h, y: ($0.y - minY) / h) }
        let df = DateFormatter()
        df.dateFormat = "d. MMM"
        return Pose(id: 100_000 + Int(Date().timeIntervalSince1970) % 100_000, name: "Eigene Pose, " + df.string(from: Date()),
                    role: "Eigene", joints: joints, group: "Einzeln", audience: ["Sie", "Er"], postures: ["Stehend"])
    }
}

/// Rollen-Bibliothek auf hellem Papier: Sie, Er, Paare, Freunde, dazu Haltung und Rolle
struct PoseLibrarySheet: View {
    let current: Pose?
    let pick: (Pose) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var audience = "Sie"
    @State private var posture = "Alle"
    @State private var role: String?
    @State private var photo: PhotosPickerItem?
    @State private var failed = false
    @State private var refresh = 0

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                VStack(spacing: 2) {
                    Text("LarpCam")
                        .font(Typo.display(36))
                        .foregroundStyle(Paper.ink)
                    Typo.kicker("Rollen")
                        .foregroundStyle(Paper.mut)
                }
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Paper.ink)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Schließen")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)

            // Wer ist im Bild
            HStack(spacing: 0) {
                ForEach(PoseLibrary.audiences, id: \.self) { a in
                    Button { withAnimation(.easeOut(duration: 0.2)) { audience = a } } label: {
                        Text(a)
                            .font(.system(size: 17, weight: audience == a ? .semibold : .medium))
                            .foregroundStyle(audience == a ? Paper.ink : Paper.mut)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(audience == a ? Color.white : .clear, in: Capsule())
                            .shadow(color: .black.opacity(audience == a ? 0.08 : 0), radius: 4, y: 1)
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(4)
            .background(Color.black.opacity(0.05), in: Capsule())
            .padding(.horizontal, 48)
            .padding(.top, 16)

            // Haltung und Rolle
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PoseLibrary.postures, id: \.self) { p in
                        chip(p, on: posture == p && role == nil) { posture = p; role = nil }
                    }
                    if audience == "Sie" || audience == "Er" {
                        Rectangle().fill(Paper.line).frame(width: 1, height: 24)
                        ForEach(PoseLibrary.roles, id: \.self) { r in
                            chip(r, on: role == r) { role = role == r ? nil : r; posture = "Alle" }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 12)

            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    PhotosPicker(selection: $photo, matching: .images) {
                        VStack(spacing: 10) {
                            Image(systemName: "photo")
                                .font(.system(size: 26, weight: .regular))
                            Text("Pose kopieren")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundStyle(Paper.sec)
                        .frame(maxWidth: .infinity)
                        .frame(height: 176)
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Paper.mut.opacity(0.6), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
                    }
                    ForEach(PoseLibrary.filtered(audience: audience, posture: posture, role: role)) { p in
                        Button { pick(p); dismiss() } label: { card(p) }
                            .buttonStyle(PressStyle())
                            .contextMenu {
                                if p.role == "Eigene" {
                                    Button("Löschen", role: .destructive) { CustomPoses.delete(p.id); refresh += 1 }
                                }
                            }
                    }
                }
                .id(refresh)
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
                if failed {
                    Text("Auf dem Foto war keine Person zu erkennen")
                        .font(.system(size: 14))
                        .foregroundStyle(Paper.sec)
                        .padding(.bottom, 24)
                }
            }
        }
        .background(Paper.sheet.ignoresSafeArea())
        .preferredColorScheme(.light)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let cg = UIImage(data: data)?.cgImage else { return }
                let p = CustomPoses.fromPhoto(cg)
                await MainActor.run {
                    photo = nil
                    if let p {
                        CustomPoses.save(p)
                        pick(p)
                        dismiss()
                    } else {
                        failed = true
                    }
                }
            }
        }
    }

    private func chip(_ t: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(on ? .white : Paper.sec)
                .padding(.horizontal, 18)
                .frame(height: 40)
                .background(on ? Paper.ink : .clear, in: Capsule())
                .overlay(Capsule().stroke(on ? .clear : Paper.line.opacity(2), lineWidth: 1))
        }
        .buttonStyle(PressStyle())
    }

    private func card(_ p: Pose) -> some View {
        VStack(spacing: 6) {
            PoseThumb(pose: p, color: Paper.figure, shade: Paper.figureShade)
                .frame(height: 136)
            Text(p.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Paper.sec)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 6)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 176)
        .background(Paper.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(current?.id == p.id ? Palette.acc : Paper.line, lineWidth: current?.id == p.id ? 2 : 1))
    }
}
