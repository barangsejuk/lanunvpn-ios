import SwiftUI
import SceneKit
import UIKit

enum HologramGLBLoader {
    struct LoadedMesh {
        let geometry: SCNGeometry
        let texture: UIImage
    }

    static func loadFromMainBundle() -> LoadedMesh? {
        guard let url = Bundle.main.url(forResource: "hologram", withExtension: "glb"),
              let data = try? Data(contentsOf: url),
              data.count >= 28 else {
            return nil
        }

        let magic = readUInt32LE(data, offset: 0)
        let version = readUInt32LE(data, offset: 4)
        guard magic == 0x46546C67, version == 2 else {
            return nil
        }

        let jsonLength = Int(readUInt32LE(data, offset: 12))
        let jsonType = readUInt32LE(data, offset: 16)
        guard jsonType == 0x4E4F534A, 20 + jsonLength + 8 <= data.count else {
            return nil
        }

        let jsonData = data.subdata(in: 20..<(20 + jsonLength))
        guard let root = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any] else {
            return nil
        }

        let binHeaderOffset = 20 + jsonLength
        let binLength = Int(readUInt32LE(data, offset: binHeaderOffset))
        let binType = readUInt32LE(data, offset: binHeaderOffset + 4)
        let binStart = binHeaderOffset + 8
        guard binType == 0x004E4942, binStart + binLength <= data.count else {
            return nil
        }

        guard let meshes = root["meshes"] as? [[String: Any]],
              let primitives = meshes.first?["primitives"] as? [[String: Any]],
              let primitive = primitives.first,
              let attributes = primitive["attributes"] as? [String: Any],
              let posIdx = attributes["POSITION"] as? Int,
              let uvIdx = attributes["TEXCOORD_0"] as? Int,
              let idxAccIdx = primitive["indices"] as? Int,
              let accessors = root["accessors"] as? [[String: Any]],
              let bufferViews = root["bufferViews"] as? [[String: Any]],
              let images = root["images"] as? [[String: Any]],
              let imgBVIdx = images.first?["bufferView"] as? Int,
              posIdx < accessors.count,
              uvIdx < accessors.count,
              idxAccIdx < accessors.count,
              imgBVIdx < bufferViews.count else {
            return nil
        }

        guard let posSlice = sliceAccessor(accessors[posIdx], bufferViews: bufferViews, data: data, binStart: binStart, defaultElementBytes: 12),
              let uvSlice = sliceAccessor(accessors[uvIdx], bufferViews: bufferViews, data: data, binStart: binStart, defaultElementBytes: 8) else {
            return nil
        }

        let idxAccessor = accessors[idxAccIdx]
        let idxCompType = idxAccessor["componentType"] as? Int ?? 5123
        let bytesPerIndex = (idxCompType == 5125) ? 4 : 2
        guard let idxSlice = sliceAccessor(idxAccessor, bufferViews: bufferViews, data: data, binStart: binStart, defaultElementBytes: bytesPerIndex) else {
            return nil
        }

        let imgBV = bufferViews[imgBVIdx]
        let imgOffset = imgBV["byteOffset"] as? Int ?? 0
        let imgLength = imgBV["byteLength"] as? Int ?? 0
        guard imgLength > 0, binStart + imgOffset + imgLength <= data.count else {
            return nil
        }
        let imgData = data.subdata(in: (binStart + imgOffset)..<(binStart + imgOffset + imgLength))
        guard let texture = UIImage(data: imgData) else {
            return nil
        }

        let posSource = SCNGeometrySource(
            data: posSlice.bytes,
            semantic: .vertex,
            vectorCount: posSlice.count,
            usesFloatComponents: true,
            componentsPerVector: 3,
            bytesPerComponent: 4,
            dataOffset: 0,
            dataStride: posSlice.stride
        )

        // Do not flip V: both hologram.glb (Y=+1.68 -> V=0) and SceneKit use top-left (0, 0) UV origin.
        let uvSource = SCNGeometrySource(
            data: uvSlice.bytes,
            semantic: .texcoord,
            vectorCount: uvSlice.count,
            usesFloatComponents: true,
            componentsPerVector: 2,
            bytesPerComponent: 4,
            dataOffset: 0,
            dataStride: uvSlice.stride
        )

        let element = SCNGeometryElement(
            data: idxSlice.bytes,
            primitiveType: .triangles,
            primitiveCount: idxSlice.count / 3,
            bytesPerIndex: bytesPerIndex
        )

        let geometry = SCNGeometry(sources: [posSource, uvSource], elements: [element])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.diffuse.contents = texture
        material.diffuse.wrapS = .clamp
        material.diffuse.wrapT = .clamp
        material.blendMode = .alpha
        material.transparencyMode = .default
        material.writesToDepthBuffer = true
        material.readsFromDepthBuffer = true
        geometry.materials = [material]

        return LoadedMesh(geometry: geometry, texture: texture)
    }

    private struct AccessorSlice {
        let bytes: Data
        let count: Int
        let stride: Int
    }

    private static func sliceAccessor(
        _ accessor: [String: Any],
        bufferViews: [[String: Any]],
        data: Data,
        binStart: Int,
        defaultElementBytes: Int
    ) -> AccessorSlice? {
        guard let bvIdx = accessor["bufferView"] as? Int,
              bvIdx < bufferViews.count,
              let count = accessor["count"] as? Int,
              count > 0 else {
            return nil
        }
        let bv = bufferViews[bvIdx]
        let bvOffset = bv["byteOffset"] as? Int ?? 0
        let accOffset = accessor["byteOffset"] as? Int ?? 0
        let stride = bv["byteStride"] as? Int ?? defaultElementBytes
        let byteLen = count * stride
        let start = binStart + bvOffset + accOffset
        guard start >= binStart, start + byteLen <= data.count else {
            return nil
        }
        return AccessorSlice(
            bytes: data.subdata(in: start..<(start + byteLen)),
            count: count,
            stride: stride
        )
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        var val: UInt32 = 0
        val |= UInt32(data[offset])
        val |= UInt32(data[offset + 1]) << 8
        val |= UInt32(data[offset + 2]) << 16
        val |= UInt32(data[offset + 3]) << 24
        return val
    }
}

final class HologramSCNView: SCNView {
    weak var frustumAdapterNode: SCNNode?
    private static let targetAspect: CGFloat = 1.0697826086956521 / 1.48

    override func layoutSubviews() {
        super.layoutSubviews()
        updateFrustumScale()
    }

    func updateFrustumScale() {
        guard bounds.width > 0, bounds.height > 0, let node = frustumAdapterNode else { return }
        let viewAspect = bounds.width / bounds.height
        let scaleX = Float(viewAspect / Self.targetAspect)
        node.scale = SCNVector3(scaleX, 1.0, 1.0)
    }
}

struct SkullSurfaceView: UIViewRepresentable {
    let isAnimating: Bool
    let isBursting: Bool
    let onReady: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReady: onReady)
    }

    func makeUIView(context: Context) -> HologramSCNView {
        let scnView = HologramSCNView(frame: .zero)
        scnView.backgroundColor = .clear
        scnView.isOpaque = false
        scnView.antialiasingMode = .multisampling4X
        scnView.allowsCameraControl = false
        scnView.preferredFramesPerSecond = 30

        let scene = SCNScene()
        scene.background.contents = UIColor.clear

        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = 1.48
        camera.zNear = 0.1
        camera.zFar = 12.0

        let cameraNode = SCNNode()
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0.2, 4.0)
        scene.rootNode.addChildNode(cameraNode)

        let adapterNode = SCNNode()
        scene.rootNode.addChildNode(adapterNode)

        let skullNode = SCNNode()
        adapterNode.addChildNode(skullNode)

        if let loaded = HologramGLBLoader.loadFromMainBundle() {
            let meshNode = SCNNode(geometry: loaded.geometry)
            skullNode.addChildNode(meshNode)
            context.coordinator.hasMesh = true
        } else {
            context.coordinator.hasMesh = false
            DispatchQueue.main.async {
                onReady(false)
            }
        }

        scnView.scene = scene
        scnView.pointOfView = cameraNode
        scnView.frustumAdapterNode = adapterNode
        scnView.delegate = context.coordinator

        context.coordinator.scnView = scnView
        context.coordinator.skullNode = skullNode
        context.coordinator.isAnimating = isAnimating

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        scnView.addGestureRecognizer(pan)

        scnView.isPlaying = context.coordinator.hasMesh
        return scnView
    }

    func updateUIView(_ uiView: HologramSCNView, context: Context) {
        let coord = context.coordinator
        let wasAnimating = coord.isAnimating
        coord.isAnimating = isAnimating
        if isAnimating && !wasAnimating {
            coord.motionStartTime = nil
            coord.boost(for: 1.8)
        }
        if isBursting {
            coord.boost(for: 1.2)
        }
        let targetFPS = coord.isCurrentlyBursting ? 60 : 30
        if uiView.preferredFramesPerSecond != targetFPS {
            uiView.preferredFramesPerSecond = targetFPS
        }
        uiView.updateFrustumScale()
        if coord.hasMesh && (isAnimating || !coord.reportedReadyFlag) {
            uiView.isPlaying = true
        }
    }

    final class Coordinator: NSObject, SCNSceneRendererDelegate {
        weak var scnView: HologramSCNView?
        weak var skullNode: SCNNode?
        let onReady: (Bool) -> Void

        var hasMesh = false
        var isAnimating = false
        var motionStartTime: TimeInterval?
        private var reportedReady = false
        var reportedReadyFlag: Bool { reportedReady }
        private var burstUntil: Date = .distantPast

        func boost(for seconds: TimeInterval) {
            let candidate = Date().addingTimeInterval(seconds)
            if candidate > burstUntil {
                burstUntil = candidate
            }
        }

        var isCurrentlyBursting: Bool {
            Date() < burstUntil
        }

        private var isDragging = false
        private var dragYaw: Float = 0
        private var dragPitch: Float = 0
        private var lastUpdateTime: TimeInterval?

        init(onReady: @escaping (Bool) -> Void) {
            self.onReady = onReady
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            let trans = gesture.translation(in: view)
            let maxYaw: Float = 22.0 * .pi / 180.0
            let maxPitch: Float = 12.0 * .pi / 180.0

            switch gesture.state {
            case .began:
                isDragging = true
                scnView?.isPlaying = hasMesh
            case .changed:
                let dx = Float(trans.x / max(1.0, view.bounds.width))
                let dy = Float(trans.y / max(1.0, view.bounds.height))
                dragYaw = max(-maxYaw, min(maxYaw, dragYaw + dx * 1.1))
                dragPitch = max(-maxPitch, min(maxPitch, dragPitch + dy * 0.8))
                gesture.setTranslation(.zero, in: view)
            case .ended, .cancelled, .failed:
                isDragging = false
            default:
                break
            }
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            guard let skullNode else { return }

            let dt: Float
            if let prev = lastUpdateTime {
                dt = Float(min(0.1, max(0.0, time - prev)))
            } else {
                dt = 0.016
            }
            lastUpdateTime = time

            if !isDragging && (abs(dragYaw) > 0.0005 || abs(dragPitch) > 0.0005) {
                let decay = max(0.0, 1.0 - dt * 7.0)
                dragYaw *= decay
                dragPitch *= decay
                if abs(dragYaw) <= 0.0005 { dragYaw = 0 }
                if abs(dragPitch) <= 0.0005 { dragPitch = 0 }
            }

            if isAnimating {
                if motionStartTime == nil {
                    motionStartTime = time
                }
                let t = max(0.0, time - (motionStartTime ?? time))
                let bobY = Float(sin(t * .pi / 2.0)) * 0.038
                let swayYaw = Float(sin(t * .pi / 3.0)) * (6.0 * .pi / 180.0)
                skullNode.position = SCNVector3(0, bobY, 0)
                skullNode.eulerAngles = SCNVector3(dragPitch, swayYaw + dragYaw, 0)
            } else {
                skullNode.position = SCNVector3(0, 0, 0)
                skullNode.eulerAngles = SCNVector3(dragPitch, dragYaw, 0)
            }
        }

        func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
            if hasMesh && !reportedReady {
                reportedReady = true
                DispatchQueue.main.async {
                    self.onReady(true)
                }
            }
            let needsContinuousFrames = isAnimating || isDragging || abs(dragYaw) > 0.0005 || abs(dragPitch) > 0.0005
            if hasMesh && !needsContinuousFrames {
                DispatchQueue.main.async {
                    if !self.isAnimating && !self.isDragging && abs(self.dragYaw) <= 0.0005 && abs(self.dragPitch) <= 0.0005 {
                        self.scnView?.isPlaying = false
                    }
                }
            }
        }
    }
}
