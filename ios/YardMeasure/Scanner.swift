import SwiftUI
import ARKit
import AVFoundation

@main
struct YardMeasure: App {
    var body: some Scene { WindowGroup { ScannerScreen() } }
}

private struct CameraView: UIViewRepresentable {
    let view: ARSCNView
    func makeUIView(context: Context) -> ARSCNView { view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

private struct ScannerScreen: View {
    @State private var guide = SCNNode()
    @State private var dim = false
    @State private var brightness: CGFloat?
    @State private var sideLabel = ""
    @State private var showTools = false
    @State private var showTip = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var camera = ARSCNView()
    @State private var markers: [SCNNode] = []
    @State private var message = "Move slowly to find the ground. Tap the ground at each corner."
    @State private var ready = false
    @State private var torch = false
    @State private var returning = false
    @State private var holdStart: TimeInterval = 0
    @State private var holdPoint: SIMD3<Float>?
    @State private var blockedPoint: SIMD3<Float>?
    @State private var holdProgress: CGFloat = 0
    @State private var tapped: CGPoint?
    @State private var deadline: CFTimeInterval = 0
    @State private var stable = false
    @State private var samples: [SIMD3<Float>] = []
    @State private var lastFrame: TimeInterval = 0
    @Environment(\.scenePhase) var phase
    @Environment(\.openURL) var openURL

    @State private var expanded = false
    @State private var confirmClose = false
    @State private var resetting = false
    @State private var leaving = false
    @State private var warning = ""
    private let lime = Color(red: 0.79, green: 0.9, blue: 0.66)
    private let forest = Color(red: 0.075, green: 0.165, blue: 0.12)
    private var points: [CGPoint] {
        markers.map { CGPoint(x: CGFloat($0.position.x), y: CGFloat($0.position.z)) }
    }

    private func control(_ title: String, enabled: Bool, primary: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundColor(enabled ? (primary ? forest : .white) : .white.opacity(0.62))
                .background(enabled && primary ? lime : Color.white.opacity(0.11),
                            in: RoundedRectangle(cornerRadius: 13))
        }.buttonStyle(.plain).disabled(!enabled)
    }

    private var guidance: some View {
        HStack(spacing: 12) {
            Label(stable ? "Ready" : "Finding ground", systemImage: stable ? "checkmark.circle.fill" : "viewfinder")
                .foregroundColor(stable ? lime : .white)
            Text("\(markers.count) points")
            if !ready { Text(message).font(.caption) }
                if AVCaptureDevice.default(for: .video)?.hasTorch == true {
                    Button { light(!torch) } label: {
                        Image(systemName: torch ? "flashlight.on.fill" : "flashlight.off.fill")
                            .frame(width: 44, height: 44)
                            .foregroundColor(dim && !torch ? .yellow : lime)
                            .background(dim && !torch ? Color.yellow.opacity(0.18) : Color.clear, in: Circle())
                    }.disabled(!ready).accessibilityLabel(torch ? "Turn light off" : "Turn light on")
                }
        }.font(.caption.weight(.semibold))
         .padding(.horizontal, 16).frame(minHeight: 44).background(forest.opacity(0.9), in: Capsule())
    }

    private func controls(_ outline: Outline) -> some View {
        VStack(spacing: 9) {
            if dim && !showTip {
                Text(!torch && AVCaptureDevice.default(for: .video)?.hasTorch == true
                    ? "Low light. Tap the flashlight and move closer."
                    : "Low light. Aim at a well-lit edge and hold still.")
                    .font(.caption).foregroundColor(.yellow).multilineTextAlignment(.center)
            }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("AREA").font(.caption2)
                    Text(outline.valid ? String(format: "%.1f sq ft", outline.area) : "— sq ft").bold()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("PERIMETER").font(.caption2)
                    Text(outline.valid ? String(format: "%.1f ft", outline.perimeter) : "— ft").bold()
                }
            }.monospacedDigit().foregroundColor(lime)
            if showTools {
            DisclosureGroup("Your outline · top view", isExpanded: $expanded) {
                Canvas { context, size in
                    let p = outline.fit(size)
                    guard let first = p.first else { return }
                    var line = Path()
                    line.move(to: first)
                    for point in p.dropFirst() { line.addLine(to: point) }
                    context.stroke(line, with: .color(forest), lineWidth: 1.5)
                    if let last = p.last, p.count >= 3 {
                        var close = Path()
                        close.move(to: last)
                        close.addLine(to: first)
                        context.stroke(close, with: .color(forest), style: StrokeStyle(lineWidth: 1, dash: [5,4]))
                    }
                    for point in p {
                        context.fill(Path(ellipseIn: CGRect(x: point.x-4, y: point.y-4, width: 8, height: 8)), with: .color(forest))
                    }
                }.frame(height: 96).background(lime, in: RoundedRectangle(cornerRadius: 12))
                Text("Mark each corner once. Finish connects the last to the first.").font(.caption)
            }.tint(lime).font(.subheadline)
            }
            if !warning.isEmpty || !outline.error.isEmpty {
                Text(warning.isEmpty ? outline.error : warning).foregroundColor(.yellow).font(.caption)
            }
            if showTools {
            HStack {
                control("Undo", enabled: !markers.isEmpty) {
                    showTools = false; expanded = false; pauseHold(); tapped = nil
                    if let last = markers.popLast() { last.removeFromParentNode(); guide.isHidden = true }
                    warning = ""
                }
                control("Reset", enabled: !markers.isEmpty) {
                    showTools = false; expanded = false; pauseHold(); tapped = nil; resetting = true
                }
            }
                if let url = URL(string: "https://www.alwaysgreenturfaz.com/prototypes/yard-measurement/privacy") {
                    Link("Privacy policy", destination: url)
                }

            }
            HStack(spacing: 8) {
                Button {
                    pauseHold(); tapped = nil; showTip = false
                    expanded = false
                    showTools.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                        .background(Color.white.opacity(showTools ? 0.24 : 0.1), in: Circle())
                }.accessibilityLabel(showTools ? "Close scan settings" : "Scan settings")
                control("Finish and Review", enabled: markers.count >= 3, primary: true, action: askToClose)
                Button("Exit") { pauseHold(); tapped = nil; if markers.isEmpty { leave() } else { leaving = true } }
            }.font(.subheadline).frame(minHeight: 44).tint(lime)
        }.padding(14).background(forest.opacity(0.96), in: RoundedRectangle(cornerRadius: 18))
    }

    private func leave() {
        if let url = URL(string: "https://www.alwaysgreenturfaz.com/prototypes/yard-measurement/") {
            openURL(url)
        }
    }

    var body: some View {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        guidance
                        Color.clear.frame(minHeight: 130, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .gesture(SpatialTapGesture(coordinateSpace: .global).onEnded { event in
                                showTip = false
                                if showTools { showTools = false; expanded = false; return }
                                guard ready, tapped == nil else { return }
                                pauseHold()
                                let location = camera.convert(event.location, from: nil)
                                if stable, hypot(location.x-camera.bounds.midX, location.y-camera.bounds.midY) <= 21,
                                   CACurrentMediaTime() - lastFrame < 0.15 {
                                    mark()
                                    return
                                }
                                tapped = location
                                deadline = CACurrentMediaTime() + (dim ? 4.5 : 3.2)
                                resetTarget("Hold still while we check this corner.")
                            })
                        controls(Outline(points))
                    }.frame(minHeight: geo.size.height - 16)
                }.padding(.horizontal, 14).padding(.vertical, 8)
            }.foregroundColor(.white)
        .background {
            CameraView(view: camera).overlay {
                ZStack {
                    if !showTools && (holdPoint != nil || tapped != nil) {
                        TimelineView(.animation(minimumInterval: 1.0/30.0, paused: reduceMotion)) { clock in
                            let turn = clock.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.65) / 1.65
                            ZStack {
                                Circle().trim(from: 0.12, to: 0.37).stroke(lineWidth: 1.5)
                                Circle().trim(from: 0.62, to: 0.87).stroke(lineWidth: 1.5)
                            }.frame(width: 58, height: 58)
                             .rotationEffect(.degrees(reduceMotion ? 0 : turn * 360))
                        }.frame(width: 58, height: 58)
                    }
                    Circle().fill(Color.black.opacity(0.16)).frame(width: 30, height: 30)
                    Circle().stroke(lineWidth: 1.35).frame(width: 30, height: 30)
                    ForEach(0..<4, id: \.self) { tick in
                        Capsule().frame(width: 1.35, height: 9).offset(y: -15.5)
                            .rotationEffect(.degrees(Double(tick) * 90))
                    }
                    Circle().frame(width: 3.3, height: 3.3)
                }
                    .frame(width: 42, height: 42)
                    .foregroundColor(stable ? lime : .white)
                    .overlay {
                        if !sideLabel.isEmpty && !showTools && !showTip {
                            Text(sideLabel).font(.subheadline.weight(.semibold)).monospacedDigit()
                                .fixedSize().padding(.horizontal, 12).padding(.vertical, 6)
                                .background(forest.opacity(0.94), in: Capsule()).offset(y: 52)
                        }
                    }
                    .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
                    .overlay(Circle().trim(from: 0, to: holdProgress)
                        .stroke(lime, lineWidth: 1.6).rotationEffect(.degrees(-90)).padding(-2))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }.ignoresSafeArea()
        }
        .overlay {
            if showTip {
                VStack(spacing: 5) {
                    Text("Point down at the ground").bold().foregroundColor(lime)
                    Text("Tap a corner or hold still for 2 seconds. Return to the first flag to finish.").foregroundColor(.white)
                }.font(.subheadline).multilineTextAlignment(.center).padding(16)
                 .frame(maxWidth: 300).background(forest.opacity(0.95), in: RoundedRectangle(cornerRadius: 20))
                 .allowsHitTesting(false)
                 .task {
                     try? await Task.sleep(nanoseconds: 3_500_000_000)
                     if !Task.isCancelled { showTip = false }
                 }
            }
        }
        .alert("Close the shape?", isPresented: $confirmClose) {
            Button("Finish and Review") { if Outline(points).valid { review() } }
            Button("Keep adding points", role: .cancel) {}
        } message: {
            Text("We’ll connect the last corner to the first. No need to mark the first corner again.")
        }
        .alert("Clear all points?", isPresented: $resetting) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                markers.forEach { $0.removeFromParentNode() }
                markers.removeAll(); guide.isHidden = true
                warning = ""
                resetTarget("Scan the ground again.")
            }
        }
        .alert("Leave this scan?", isPresented: $leaving) {
            Button("Keep scanning", role: .cancel) {}
            Button("Exit", role: .destructive) { leave() }
        } message: { Text("This outline will be discarded.") }
        .task(id: phase) {
            if torch { light(false) }
            samples.removeAll()
            stable = false
            lastFrame = 0
            stopHold(); blockedPoint = nil; tapped = nil; camera.session.pause()
            ready = false
            guard phase == .active else { return }
            guard ARWorldTrackingConfiguration.isSupported else { message = "This device requires manual measurements."; return }
            guard await AVCaptureDevice.requestAccess(for: .video) else { message = "Allow camera access in Settings or enter dimensions on the website."; return }
            guard !Task.isCancelled else { return }
            markers.forEach { $0.removeFromParentNode() }
            markers.removeAll(); guide.isHidden = true
            warning = ""
            let config = ARWorldTrackingConfiguration()
            config.planeDetection = [.horizontal]
            config.isLightEstimationEnabled = true
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
                config.sceneReconstruction = .mesh
            }
            camera.session.run(config, options: [.resetTracking, .removeExistingAnchors])
            dim = false; brightness = nil; sideLabel = ""; showTools = false; showTip = true
            ready = true
            while !Task.isCancelled {
                updateTarget()
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { break }
            }
        }
        .onDisappear {
            if torch { light(false) }
            stopHold(); blockedPoint = nil; tapped = nil; camera.session.pause()
        }
    }

    private func light(_ on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if on { try device.setTorchModeOn(level: 0.65) }
            else { device.torchMode = .off }
            torch = on
            resetTarget("Hold still while the camera adjusts.")
        } catch {
            resetTarget("Light unavailable. Try an outdoor light.")
        }
    }

    private func resetTarget(_ tip: String) {
        sideLabel = ""
        markers.first?.childNode(withName: "startHalo", recursively: false)?.isHidden = true
        guide.isHidden = true
        stopHold()
        stable = false
        samples.removeAll()
        message = tip
    }

    // Only use an estimated horizontal surface close to independently tracked texture.
    private func ground(_ frame: ARFrame) -> ARRaycastResult? {
        guard case .normal = frame.camera.trackingState,
              CACurrentMediaTime() - frame.timestamp < 0.35 else { return nil }
        let center = tapped ?? CGPoint(x: camera.bounds.midX, y: camera.bounds.midY)
        for target in [ARRaycastQuery.Target.existingPlaneGeometry, .estimatedPlane] {
            guard let query = camera.raycastQuery(from: center, allowing: target, alignment: .horizontal),
                  let hit = camera.session.raycast(query).first else { continue }
            let p = position(hit)
            let drop = frame.camera.transform.columns.3.y - p.y
            guard drop > 0.35, drop < 2.6 else { return nil }
            if target == .existingPlaneGeometry { return hit }
            guard hit.targetAlignment == .horizontal, simd_distance(SIMD3<Float>(frame.camera.transform.columns.3.x, frame.camera.transform.columns.3.y, frame.camera.transform.columns.3.z), p) < 3,
                  let cloud = frame.rawFeaturePoints else { return nil }
            var support = 0
            for point in cloud.points where abs(point.y - p.y) < 0.06 && simd_distance(point, p) < 0.55 {
                support += 1
                if support >= 3 { return hit }
            }
        }
        return nil
    }

    private func scanTip(_ frame: ARFrame?) -> String {
        guard let frame = frame else { return "Waiting for camera…" }
        if (frame.lightEstimate?.ambientIntensity ?? 1000) < 350 {
            return "Low light. Light the ground and scan across a textured edge."
        }
        switch frame.camera.trackingState {
        case .limited(.excessiveMotion): return "Pause and steady your phone."
        case .limited(.initializing): return "Move the phone slowly side to side, keeping the same patch in view."
        case .notAvailable: return "Waiting for tracking. Keep your phone steady."
        default: return "Shield the lens from glare. Slowly scan across a textured patch of ground, then hold still."
        }
    }

    private func position(_ hit: ARRaycastResult) -> SIMD3<Float> {
        let p = hit.worldTransform.columns.3
        return SIMD3(p.x, p.y, p.z)
    }

    private func atStart(_ p: SIMD3<Float>) -> Bool {
        guard markers.count >= 3, let first = markers.first?.simdPosition else { return false }
        return hypot(first.x-p.x,first.z-p.z) < 0.15 && abs(first.y-p.y) < 0.15
    }

    private func updateGuide(_ end: SIMD3<Float>) {
        guard let start = markers.last?.simdPosition else { guide.isHidden = true; return }
        let delta = end - start
        let inches = Int((hypot(delta.x,delta.z) / 0.0254).rounded())
        sideLabel = (atStart(end) ? "Close · " : "") + "\(inches/12)′ \(inches%12)″"
        let length = simd_length(delta)
        guard length > 0.01 else { guide.isHidden = true; return }
        if guide.parent == nil {
            let line = SCNCylinder(radius: 0.004, height: 1)
            line.firstMaterial?.lightingModel = .constant
            line.firstMaterial?.diffuse.contents = UIColor.white
            guide.geometry = line
            camera.scene.rootNode.addChildNode(guide)
        }
        guide.simdScale = SIMD3<Float>(1, length, 1)
        guide.simdPosition = start + delta * 0.5
        guide.simdOrientation = simd_quatf(from: SIMD3<Float>(0,1,0), to: delta / length)
        guide.isHidden = false
    }

    private func stopHold() {
        holdPoint = nil
        holdProgress = 0
    }

    private func pauseHold() {
        blockedPoint = samples.last ?? holdPoint ?? blockedPoint
        stopHold()
    }

    private func dwell(_ p: SIMD3<Float>, _ time: TimeInterval) {
        guard !confirmClose, !resetting, !leaving, ready else { stopHold(); return }
        if let old = blockedPoint {
            guard hypot(old.x-p.x, old.z-p.z) >= 0.15 else { return }
            blockedPoint = nil
        }
        let nearStart = atStart(p)
        if returning != nearStart { stopHold(); returning = nearStart }
        if nearStart { message = "Hold here to finish the outline…" }
        if !nearStart && (markers.count >= 64 || markers.contains(where: { hypot($0.position.x-p.x, $0.position.z-p.z) < 0.1 })) {
            stopHold()
            return
        }
        guard let start = holdPoint, simd_distance(start,p) <= 0.065 else {
            holdPoint = p
            holdStart = time
            holdProgress = 0
            return
        }
        holdProgress = CGFloat(min(1, (time-holdStart)/2))
        if stable && time-holdStart > 2 {
            pauseHold()
            if nearStart {
                let outline = Outline(points)
                guard outline.valid else { warning = outline.error; return }
                warning = ""
                review()
            } else { mark() }
        }
    }

    private func updateTarget() {
        if let intensity = camera.session.currentFrame?.lightEstimate?.ambientIntensity, intensity.isFinite {
            let smooth = (brightness ?? intensity) * 0.8 + intensity * 0.2
            brightness = smooth
            dim = smooth < (dim ? 450 : 350)
        }
        if showTools { resetTarget("Settings"); return }
        if let frame = camera.session.currentFrame, frame.camera.transform.columns.2.y < 0 { showTip = false }
        if tapped != nil && CACurrentMediaTime() > deadline {
            tapped = nil
            warning = "No flag placed. Scan a nearby edge slowly, then tap the green +."
            resetTarget("Scan the ground.")
            return
        }
        guard let frame = camera.session.currentFrame, let hit = ground(frame) else {
            resetTarget(scanTip(camera.session.currentFrame))
            return
        }
        guard frame.timestamp > lastFrame else { return }
        if frame.timestamp - lastFrame > 0.3 { stopHold(); samples.removeAll() }
        lastFrame = frame.timestamp
        let p = position(hit)
        showTip = false
        samples.append(p)
        while samples.count > (dim ? 5 : 3) { samples.removeFirst() }
        stable = samples.count == (dim ? 5 : 3) && samples.allSatisfy { simd_distance($0, p) < (hit.target == .estimatedPlane ? 0.045 : 0.06) }
        let snap = stable && atStart(p)
        markers.first?.childNode(withName: "startHalo", recursively: false)?.isHidden = !snap
        if stable {
            updateGuide(snap ? (markers.first?.simdPosition ?? p) : p)
        } else {
            sideLabel = ""
            guide.isHidden = true
            stopHold()
        }
        if tapped != nil {
            message = "Hold still to place the flag."
            if stable { mark(); tapped = nil; resetTarget("Aim at the next corner.") }
        } else {
            message = markers.count >= 3 ? "Keep marking or hold aim on the first flag to finish." : "Tap a corner or hold aim still for 2 seconds."
            if stable { dwell(p, frame.timestamp) }
        }
    }

    private func mark() {
        guard stable, let frame = camera.session.currentFrame, let hit = ground(frame),
              samples.count == (dim ? 5 : 3), frame.timestamp - lastFrame <= 0.3,
              samples.allSatisfy({ simd_distance($0, position(hit)) < (hit.target == .estimatedPlane ? 0.045 : 0.06) }) else {
            resetTarget("Hold still and reacquire the ground.")
            return
        }
        let node = SCNNode(geometry: SCNSphere(radius: 0.015))
        node.geometry?.firstMaterial?.diffuse.contents = UIColor.white
        node.geometry?.firstMaterial?.lightingModel = .constant
        warning = ""
        node.simdPosition = position(hit)
        if atStart(node.simdPosition) { askToClose(); return }
        guard markers.count < 64 else { warning = "Finish or undo a point."; return }
        if markers.contains(where: { hypot(node.position.x - $0.position.x, node.position.z - $0.position.z) < 0.1 }) {
            warning = "That corner is already marked."
            return
        }
        let artwork = UIGraphicsImageRenderer(size: CGSize(width: 76, height: 96)).image { _ in
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 8, y: 94))
            path.addLine(to: CGPoint(x: 8, y: 4))
            path.addLine(to: CGPoint(x: 71, y: 26))
            path.addLine(to: CGPoint(x: 8, y: 48))
            UIColor(red: 0.027, green: 0.329, blue: 0.216, alpha: 1).setFill()
            path.fill()
            UIColor.white.setStroke()
            path.lineWidth = 5
            path.lineJoinStyle = .round
            path.stroke()
        }
        let plane = SCNPlane(width: 0.2375, height: 0.3)
        plane.firstMaterial?.lightingModel = .constant
        plane.firstMaterial?.diffuse.contents = artwork
        plane.firstMaterial?.isDoubleSided = true
        let flag = SCNNode(geometry: plane)
        flag.pivot = SCNMatrix4MakeTranslation(-0.09375, -0.15, 0)
        flag.constraints = [SCNBillboardConstraint()]
        node.addChildNode(flag)
        if markers.isEmpty {
            let halo = SCNNode(geometry: SCNTorus(ringRadius: 0.12, pipeRadius: 0.008))
            halo.name = "startHalo"
            halo.geometry?.firstMaterial?.lightingModel = .constant
            halo.geometry?.firstMaterial?.diffuse.contents = UIColor.systemGreen
            halo.isHidden = true
            if !reduceMotion {
                halo.runAction(.repeatForever(.sequence([.scale(to: 1.25, duration: 0.5), .scale(to: 0.85, duration: 0.5)])))
            }
            node.addChildNode(halo)
        }
        camera.scene.rootNode.addChildNode(node)
        // Attach each edge to its newest corner so Undo and reset remove both.
        if let previous = markers.last {
            let delta = node.simdPosition - previous.simdPosition
            let length = simd_length(delta)
            if length > 0.001 {
                let bar = SCNCylinder(radius: 0.005, height: CGFloat(length))
                bar.firstMaterial?.lightingModel = .constant
                bar.firstMaterial?.diffuse.contents = UIColor(red: 0.65, green: 1, blue: 0.23, alpha: 1)
                let edge = SCNNode(geometry: bar)
                node.addChildNode(edge)
                edge.simdWorldPosition = previous.simdPosition + delta * 0.5
                edge.simdWorldOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: delta / length)
            }
        }
        markers.append(node)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        resetTarget("Point marked.")

    }

    private func askToClose() {
        pauseHold(); tapped = nil
        let outline = Outline(points)
        guard outline.valid else { warning = outline.error; return }
        warning = ""
        confirmClose = true
    }

    private func review() {
        let coordinates = markers.map { [Double($0.position.x), Double($0.position.z)] }
        guard let data = try? JSONEncoder().encode(coordinates),
              let payload = String(data: data, encoding: .utf8),
              var url = URLComponents(string: "https://www.alwaysgreenturfaz.com/prototypes/yard-measurement/") else { return }
        url.fragment = "iosOutline=" + payload
        if let target = url.url {
            openURL(target) { accepted in
                if !accepted { warning = "Could not open the estimator. Try Review again." }
            }
        }
    }
}

private struct Outline {
    let points: [CGPoint]
    var area = 0.0
    var perimeter = 0.0
    var error = ""
    var valid: Bool { points.count >= 3 && error.isEmpty }

    init(_ p: [CGPoint]) {
        points = p
        guard p.count >= 3 else { return }
        func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            (b.x-a.x)*(c.y-a.y) - (b.y-a.y)*(c.x-a.x)
        }
        func on(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Bool {
            abs(cross(a,b,c)) < 1e-8 && c.x >= min(a.x,b.x) && c.x <= max(a.x,b.x)
                && c.y >= min(a.y,b.y) && c.y <= max(a.y,b.y)
        }
        let feet = 3.280839895
        for i in p.indices {
            let a = p[i], b = p[(i+1)%p.count]
            let distance = hypot(b.x-a.x,b.y-a.y)
            if distance < 0.1 { error = "Keep corners at least 10 cm apart."; return }
            perimeter += Double(distance)*feet
            area += Double(a.x*b.y-b.x*a.y)
            for j in p.indices where j > i+1 && !(i == 0 && j == p.count-1) {
                let c = p[j], d = p[(j+1)%p.count]
                if (cross(a,b,c)*cross(a,b,d) < 0 && cross(c,d,a)*cross(c,d,b) < 0)
                    || on(a,b,c) || on(a,b,d) || on(c,d,a) || on(c,d,b) {
                    error = "Edges cross. Undo or add the next corner in order."
                    return
                }
            }
        }
        area = abs(area)/2
        if area < 0.1 { error = "Spread the points farther apart." }
        area *= feet * feet
    }

    func fit(_ size: CGSize) -> [CGPoint] {
        guard let first = points.first else { return [] }
        let bounds = points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        let scale = min((size.width-20)/max(0.01,bounds.width),(size.height-20)/max(0.01,bounds.height))
        return points.map { CGPoint(x: size.width/2 + ($0.x-bounds.midX)*scale,
                                    y: size.height/2 + ($0.y-bounds.midY)*scale) }
    }
}
