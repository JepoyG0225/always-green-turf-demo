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
    @State private var camera = ARSCNView()
    @State private var markers: [SCNNode] = []
    @State private var message = "Move slowly to find the ground. Aim the crosshair at each corner in order."
    @State private var ready = false
    @State private var torch = false
    @State private var stable = false
    @State private var samples: [SIMD3<Float>] = []
    @State private var lastFrame: TimeInterval = 0
    @Environment(\.scenePhase) var phase
    @Environment(\.openURL) var openURL

    var body: some View {
        ZStack {
            CameraView(view: camera).overlay {
                Image(systemName: "plus").font(.title.bold()).foregroundColor(stable ? .green : .white).shadow(radius: 2)
            }.ignoresSafeArea()

            VStack {
                Text(message).padding().background(.regularMaterial).cornerRadius(12)
                if let policy = URL(string: "https://www.alwaysgreenturfaz.com/prototypes/yard-measurement/privacy") {
                    Link("Privacy policy", destination: policy)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                        .buttonStyle(.plain)
                }
                if AVCaptureDevice.default(for: .video)?.hasTorch == true {
                    Button(torch ? "Turn light off" : "Turn light on") { light(!torch) }
                        .disabled(!ready)
                }
                Spacer()
                Text("\(markers.count) points marked")
                HStack {
                    Button("Undo") { markers.removeLast().removeFromParentNode() }.disabled(markers.isEmpty)
                    Button("Mark point", action: mark).disabled(!ready || !stable || markers.count >= 64)
                }
                Button("Finish and Review", action: review).disabled(markers.count < 3)
            }.buttonStyle(.borderedProminent).padding().background(alignment: .bottom) { Color.white.opacity(0.85).frame(height: 150) }
        }
        .task(id: phase) {
            if torch { light(false) }
            samples.removeAll()
            stable = false
            lastFrame = 0
            camera.session.pause()
            ready = false
            guard phase == .active else { return }
            guard ARWorldTrackingConfiguration.isSupported else { message = "This device requires manual measurements."; return }
            guard await AVCaptureDevice.requestAccess(for: .video) else { message = "Allow camera access in Settings or enter dimensions on the website."; return }
            guard !Task.isCancelled else { return }
            markers.forEach { $0.removeFromParentNode() }
            markers.removeAll()
            let config = ARWorldTrackingConfiguration()
            config.planeDetection = [.horizontal]
            config.isLightEstimationEnabled = true
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
                config.sceneReconstruction = .mesh
            }
            camera.session.run(config, options: [.resetTracking, .removeExistingAnchors])
            ready = true
            while !Task.isCancelled {
                updateTarget()
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { break }
            }
        }
        .onDisappear {
            if torch { light(false) }
            camera.session.pause()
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
        stable = false
        samples.removeAll()
        message = tip
    }

    private func ground(_ frame: ARFrame) -> ARRaycastResult? {
        guard case .normal = frame.camera.trackingState,
              CACurrentMediaTime() - frame.timestamp < 0.35,
              let query = camera.raycastQuery(from: CGPoint(x: camera.bounds.midX, y: camera.bounds.midY), allowing: .existingPlaneGeometry, alignment: .horizontal),
              let hit = camera.session.raycast(query).first else { return nil }
        let drop = frame.camera.transform.columns.3.y - hit.worldTransform.columns.3.y
        guard drop > 0.35, drop < 2.6 else { return nil }
        return hit
    }

    private func position(_ hit: ARRaycastResult) -> SIMD3<Float> {
        let p = hit.worldTransform.columns.3
        return SIMD3(p.x, p.y, p.z)
    }

    private func updateTarget() {
        guard let frame = camera.session.currentFrame, let hit = ground(frame) else {
            let dim = (camera.session.currentFrame?.lightEstimate?.ambientIntensity ?? 1000) < 350
            resetTarget(dim ? "Low light. Light the ground and slowly sweep across a textured edge." : "Aim down and slowly scan the ground near your feet.")
            return
        }
        guard frame.timestamp > lastFrame else { return }
        if frame.timestamp - lastFrame > 0.3 { samples.removeAll() }
        lastFrame = frame.timestamp
        let p = position(hit)
        samples.append(p)
        if samples.count > 4 { samples.removeFirst() }
        stable = samples.count == 4 && samples.allSatisfy { simd_distance($0, p) < 0.06 }
        message = stable ? "Ground found. Mark a point on the boundary." : "Hold the crosshair still over the ground."
    }

    private func mark() {
        guard stable, let frame = camera.session.currentFrame, let hit = ground(frame),
              samples.allSatisfy({ simd_distance($0, position(hit)) < 0.06 }) else {
            resetTarget("Hold still and reacquire the ground.")
            return
        }
        let node = SCNNode(geometry: SCNSphere(radius: 0.04))
        node.geometry?.firstMaterial?.diffuse.contents = UIColor.systemGreen
        node.simdTransform = hit.worldTransform
        camera.scene.rootNode.addChildNode(node)
        // Attach each edge to its newest corner so Undo and reset remove both.
        if let previous = markers.last {
            let delta = node.simdPosition - previous.simdPosition
            let length = simd_length(delta)
            if length > 0.001 {
                let bar = SCNCylinder(radius: 0.018, height: CGFloat(length))
                bar.firstMaterial?.lightingModel = .constant
                bar.firstMaterial?.diffuse.contents = UIColor(red: 0.65, green: 1, blue: 0.23, alpha: 1)
                let edge = SCNNode(geometry: bar)
                node.addChildNode(edge)
                edge.simdWorldPosition = previous.simdPosition + delta * 0.5
                edge.simdWorldOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: delta / length)
            }
        }
        markers.append(node)
        resetTarget("Point marked.")
    }

    private func review() {
        let coordinates = markers.map { [Double($0.position.x), Double($0.position.z)] }
        guard let data = try? JSONEncoder().encode(coordinates),
              let payload = String(data: data, encoding: .utf8),
              var url = URLComponents(string: "https://www.alwaysgreenturfaz.com/prototypes/yard-measurement/") else { return }
        url.fragment = "iosOutline=" + payload
        if let target = url.url {
            openURL(target) { accepted in
                if !accepted { message = "Could not open the estimator. Try Review again." }
            }
        }
    }
}
