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
    @Environment(\.scenePhase) var phase
    @Environment(\.openURL) var openURL

    var body: some View {
        ZStack {
            CameraView(view: camera).ignoresSafeArea()
            Image(systemName: "plus.circle").font(.title).foregroundColor(.white).shadow(radius: 2)
            VStack {
                Text(message).padding().background(.regularMaterial).cornerRadius(12)
                Spacer()
                Text("\(markers.count) corners marked")
                HStack {
                    Button("Undo") { markers.removeLast().removeFromParentNode() }.disabled(markers.isEmpty)
                    Button("Mark corner", action: mark).disabled(!ready || markers.count >= 64)
                }
                Button("Review yard estimate", action: review).disabled(markers.count < 3)
            }.buttonStyle(.borderedProminent).padding().background(alignment: .bottom) { Color.white.opacity(0.85).frame(height: 150) }
        }
        .task(id: phase) {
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
            camera.session.run(config, options: [.resetTracking, .removeExistingAnchors])
            ready = true
            message = "Aim at a ground corner. Mark corners in order around the yard."
        }
    }

    private func mark() {
        guard let frame = camera.session.currentFrame, case .normal = frame.camera.trackingState,
              let query = camera.raycastQuery(from: CGPoint(x: camera.bounds.midX, y: camera.bounds.midY), allowing: .existingPlaneGeometry, alignment: .horizontal),
              let hit = camera.session.raycast(query).first else {
            message = "Ground tracking is not ready. Move slowly and aim closer to the ground."
            return
        }
        let node = SCNNode(geometry: SCNSphere(radius: 0.04))
        node.geometry?.firstMaterial?.diffuse.contents = UIColor.systemGreen
        node.simdTransform = hit.worldTransform
        camera.scene.rootNode.addChildNode(node)
        markers.append(node)
        message = "Corner marked. Continue around the boundary or review the outline."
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
