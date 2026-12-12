import AppKit
@preconcurrency import SceneKit
import SwiftUI

/// Animation state of the 3D headset preview in the guided tour and Settings.
enum HeadsetState: Equatable {
    case idle
    case searching
    case live
}

/// Sculpted 3D wireless headset models built from custom SceneKit parametric surface meshes
/// and calibrated dark-studio PBR materials (with optional `.usdz` bundle override).
/// Switches automatically based on connected hardware (`WF-1000XM5`, `WH-1000XM5`,
/// `WH-1000XM4 / ULT`, or `TWS Earbuds`).
@MainActor
final class HeadsetScene {
    let scene = SCNScene()

    private let floatNode = SCNNode()
    private let swayNode = SCNNode()
    private let pairNode = SCNNode()
    private let modelContainer = SCNNode()
    private let pulseRoot = SCNNode()

    private var state: HeadsetState?
    private var currentModel: HeadsetVisualModel?
    private var modelCache: [HeadsetVisualModel: SCNNode] = [:]
    private var baseline: (yaw: Double, pitch: Double)?
    private var lastAppliedReadout: LiveReadout?

    init() {
        buildLighting()
        buildCamera()

        scene.rootNode.addChildNode(floatNode)
        floatNode.addChildNode(swayNode)
        swayNode.addChildNode(pairNode)
        pairNode.addChildNode(modelContainer)
        scene.rootNode.addChildNode(pulseRoot)

        setModel(.wfXM5)
        pairNode.eulerAngles = SCNVector3(0.14, 0, 0)

        let up = SCNAction.moveBy(x: 0, y: 0.065, z: 0, duration: 2.2)
        up.timingMode = .easeInEaseOut
        floatNode.runAction(.repeatForever(.sequence([up, up.reversed()])))
    }

    // MARK: State & Model Selection

    func setModel(_ model: HeadsetVisualModel) {
        guard model != currentModel else { return }
        currentModel = model

        modelContainer.childNodes.forEach { $0.removeFromParentNode() }
        let node = modelCache[model] ?? {
            let built = Self.buildModel(for: model)
            modelCache[model] = built
            return built
        }()
        modelContainer.addChildNode(node)
    }

    func setState(_ newState: HeadsetState) {
        guard newState != state else { return }
        let previous = state
        state = newState

        pulseRoot.childNodes.forEach { $0.removeFromParentNode() }
        swayNode.removeAction(forKey: "sway")

        switch newState {
        case .idle:
            resetLivePose()
            startSway()
        case .searching:
            resetLivePose()
            startSway()
            startPulses(color: NSColor(calibratedRed: 0.25, green: 0.72, blue: 1.0, alpha: 1))
        case .live:
            baseline = nil
            lastAppliedReadout = nil
            celebrate(fromSearching: previous == .searching)
        }
    }

    /// Mirrors the wearer's head. Angles in degrees, relative to when tracking began.
    func apply(_ live: LiveReadout, animated: Bool = true) {
        guard state == .live, live.hasData else { return }
        if lastAppliedReadout == live { return }
        lastAppliedReadout = live

        if baseline == nil { baseline = (live.yaw, live.pitch) }
        guard var base = baseline else { return }
        base.yaw += Self.wrap(live.yaw - base.yaw) * 0.01
        base.pitch += (live.pitch - base.pitch) * 0.01
        baseline = base

        let yaw = Self.clamp(Self.wrap(live.yaw - base.yaw), 70)
        let pitch = Self.clamp(live.pitch - base.pitch, 45)
        let roll = Self.clamp(live.relativeRoll, 40)

        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.05 : 0
        pairNode.eulerAngles = SCNVector3(
            CGFloat(0.14 - Self.rad(pitch)),
            CGFloat(Self.rad(yaw)),
            CGFloat(-Self.rad(roll))
        )
        SCNTransaction.commit()
    }

    func recenter() { baseline = nil }

    private func resetLivePose() {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.25
        pairNode.eulerAngles = SCNVector3(0.14, 0, 0)
        SCNTransaction.commit()
    }

    // MARK: Animations

    private func startSway() {
        let left = SCNAction.rotateTo(x: 0, y: 0.34, z: 0, duration: 2.8, usesShortestUnitArc: true)
        let right = SCNAction.rotateTo(x: 0, y: -0.34, z: 0, duration: 2.8, usesShortestUnitArc: true)
        left.timingMode = .easeInEaseOut
        right.timingMode = .easeInEaseOut
        swayNode.runAction(.repeatForever(.sequence([left, right])), forKey: "sway")
    }

    private func celebrate(fromSearching: Bool) {
        swayNode.runAction(.rotateTo(x: 0, y: 0, z: 0, duration: 0.35, usesShortestUnitArc: true))
        guard fromSearching else { return }

        let spin = SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 0.85)
        spin.timingMode = .easeOut
        swayNode.runAction(spin)

        let grow = SCNAction.scale(to: 1.07, duration: 0.18)
        grow.timingMode = .easeOut
        let settle = SCNAction.scale(to: 1.0, duration: 0.35)
        settle.timingMode = .easeInEaseOut
        floatNode.runAction(.sequence([grow, settle]))

        let ring = makePulseRing(color: .systemGreen)
        pulseRoot.addChildNode(ring)
        ring.scale = SCNVector3(0.6, 0.6, 0.6)
        ring.opacity = 0.85
        let expand = SCNAction.group([.scale(to: 1.85, duration: 0.85), .fadeOut(duration: 0.85)])
        expand.timingMode = .easeOut
        ring.runAction(.sequence([expand, .removeFromParentNode()]))
    }

    private func startPulses(color: NSColor) {
        for i in 0..<3 {
            let ring = makePulseRing(color: color)
            ring.opacity = 0
            pulseRoot.addChildNode(ring)
            let reset = SCNAction.run { node in
                node.scale = SCNVector3(0.55, 0.55, 0.55)
                node.opacity = 0.65
            }
            let expand = SCNAction.group([.scale(to: 1.8, duration: 2.1), .fadeOut(duration: 2.1)])
            expand.timingMode = .easeOut
            ring.runAction(.sequence([
                .wait(duration: Double(i) * 0.7),
                .repeatForever(.sequence([reset, expand])),
            ]))
        }
    }

    private func makePulseRing(color: NSColor) -> SCNNode {
        // Horizontal sonar ripple beneath the floating headset (never slices across the model).
        let torus = SCNTorus(ringRadius: 1.05, pipeRadius: 0.010)
        torus.ringSegmentCount = 64
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.emission.contents = color
        m.writesToDepthBuffer = false
        torus.materials = [m]
        let node = SCNNode(geometry: torus)
        node.eulerAngles = SCNVector3(0.18, 0, 0)
        node.position = SCNVector3(0, -1.05, 0)
        return node
    }

    // MARK: Model Dispatch (+ Optional Bundled USDZ Override)

    private static func buildModel(for model: HeadsetVisualModel) -> SCNNode {
        let usdzName: String = switch model {
        case .wfXM5: "WF-1000XM5"
        case .whXM5: "WH-1000XM5"
        case .whClassic: "WH-1000XM4"
        case .twsBuds: "Earbuds"
        }
        if let url = Bundle.main.url(forResource: usdzName, withExtension: "usdz"),
           let loaded = try? SCNScene(url: url, options: nil) {
            let wrapper = SCNNode()
            loaded.rootNode.childNodes.forEach { wrapper.addChildNode($0) }
            normalizeBounds(wrapper, targetExtent: 2.4)
            return wrapper
        }

        switch model {
        case .wfXM5: return buildWFXM5Pair()
        case .whXM5: return buildWHXM5Headphones()
        case .whClassic: return buildWHClassicHeadphones()
        case .twsBuds: return buildTWSBudsPair()
        }
    }

    private static func normalizeBounds(_ node: SCNNode, targetExtent: Float) {
        let (minB, maxB) = node.boundingBox
        let size = max(Float(maxB.x - minB.x), max(Float(maxB.y - minB.y), Float(maxB.z - minB.z)))
        guard size > 0.001 else { return }
        let s = CGFloat(targetExtent / size)
        node.scale = SCNVector3(s, s, s)
        let cx = CGFloat(minB.x + maxB.x) * 0.5 * s
        let cy = CGFloat(minB.y + maxB.y) * 0.5 * s
        let cz = CGFloat(minB.z + maxB.z) * 0.5 * s
        node.position = SCNVector3(-cx, -cy, -cz)
    }

    // MARK: Sony WF-1000XM5 (True 3D Sculpted TWS Earbuds + Acoustic Dome Tip + Bronze Grilles)

    private static func buildWFXM5Pair() -> SCNNode {
        let root = SCNNode()
        root.addChildNode(makeWFXM5Earbud(side: -1))
        root.addChildNode(makeWFXM5Earbud(side: 1))
        return root
    }

    private static func makeWFXM5Earbud(side: CGFloat) -> SCNNode {
        let bud = SCNNode()
        // Asymmetric editorial 3/4 showcase: both buds angle naturally so you see the
        // curved satin outer faceplate, bronze mic grilles, glossy obsidian rim, and foam tips.
        let yawAngle: CGFloat = side < 0 ? 0.54 : -0.58
        let pitchAngle: CGFloat = 0.18
        bud.position = SCNVector3(0.86 * side, 0.02, 0)
        bud.eulerAngles = SCNVector3(pitchAngle, yawAngle, 0.08 * side)

        // Core acoustic housing built in +Z outer / -Z inner local coordinates.
        let shellGroup = SCNNode()
        let invert = side < 0

        // 1. Curved satin touch faceplate cap seated flush inside the obsidian cradle
        let capGeom = sculptedShellGeometry(
            uSteps: 72,
            vSteps: 22,
            invertWinding: invert,
            material: Materials.xm5SatinCap
        ) { u, t in
            let radScale = sin(t * .pi * 0.5)
            let zHeight = 0.190 - 0.082 * pow(t, 1.45)
            let edgeInward = t > 0.90 ? (t - 0.90) * 0.15 : 0.0
            let rMul = (0.74 * radScale) - edgeInward
            let base = wfXM5XY(u: u, width: 0.72, height: 0.90, mirrorX: side < 0 ? -1.0 : 1.0)
            return SIMD3<Float>(base.x * rMul, base.y * rMul, zHeight)
        }
        shellGroup.addChildNode(SCNNode(geometry: capGeom))

        // 2. Micro chrome parting seam wrapping cleanly around the cap edge
        let bezelGeom = sculptedShellGeometry(
            uSteps: 72,
            vSteps: 10,
            invertWinding: invert,
            material: Materials.darkChromeSeam
        ) { u, t in
            let rMul = 0.720 + 0.040 * t
            let zHeight = 0.110 - 0.016 * t
            let base = wfXM5XY(u: u, width: 0.72, height: 0.90, mirrorX: side < 0 ? -1.0 : 1.0)
            return SIMD3<Float>(base.x * rMul, base.y * rMul, zHeight)
        }
        shellGroup.addChildNode(SCNNode(geometry: bezelGeom))

        // 3. Sculpted high-gloss obsidian acoustic body rising flush from the seam cradle (zero step/overhang)
        let bodyGeom = sculptedShellGeometry(
            uSteps: 72,
            vSteps: 32,
            invertWinding: invert,
            material: Materials.obsidianGloss
        ) { u, t in
            // Sweeps smoothly from the flush cap bezel (r=0.75, z=+0.098) out around the gloss rim (r=1.02, z=-0.02)
            // down into the asymmetric anatomical ear-concha belly (r=0, z=-0.24).
            let theta = 0.85 + t * (.pi - 0.85)
            let rRadial = sin(theta)
            let belly = 1.0 + 0.08 * max(0, -cos(theta)) * (0.6 - 0.4 * sin(u))
            let zBase = 0.098 - 0.340 * pow(t, 1.35)
            let conchaOffset = t * (1 - t) * 0.035 * (sin(u) < 0 ? 1.0 : 0.35)
            let base = wfXM5XY(u: u, width: 0.72 * belly, height: 0.90 * belly, mirrorX: side < 0 ? -1.0 : 1.0)
            return SIMD3<Float>(base.x * rRadial, base.y * rRadial - conchaOffset, zBase)
        }
        shellGroup.addChildNode(SCNNode(geometry: bodyGeom))

        // 4. Recessed champagne-bronze FF microphone grille (seated cleanly outside the curved cap surface)
        let mirror: Float = side < 0 ? -1.0 : 1.0
        let micHub = SCNNode()
        micHub.position = SCNVector3(0.055 * CGFloat(mirror), -0.175, 0.174)
        // Tangent alignment to the lower-front curvature of the satin dome
        micHub.eulerAngles = SCNVector3(0.32, 0.14 * CGFloat(mirror), 0)

        let micRing = SCNNode(geometry: SCNTorus(ringRadius: 0.086, pipeRadius: 0.011))
        (micRing.geometry as? SCNTorus)?.ringSegmentCount = 48
        micRing.geometry?.firstMaterial = Materials.champagneGold
        micRing.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
        micHub.addChildNode(micRing)

        let micDisc = SCNNode(geometry: SCNCylinder(radius: 0.077, height: 0.014))
        (micDisc.geometry as? SCNCylinder)?.radialSegmentCount = 40
        micDisc.geometry?.firstMaterial = Materials.copperMesh
        micDisc.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
        micDisc.position = SCNVector3(0, 0, -0.002)
        micHub.addChildNode(micDisc)
        shellGroup.addChildNode(micHub)

        // 5. Upper metallic bronze feedback mic accent grille on upper touch shoulder
        let topVent = SCNNode(geometry: SCNCapsule(capRadius: 0.014, height: 0.11))
        topVent.geometry?.firstMaterial = Materials.champagneGold
        topVent.eulerAngles = SCNVector3(-0.24, 0, CGFloat.pi / 2 - 0.12 * CGFloat(mirror))
        topVent.position = SCNVector3(-0.02 * CGFloat(mirror), 0.245, 0.156)
        shellGroup.addChildNode(topVent)

        // 6. Inner ergonomic details: optical IR proximity sensor & 3 brass charging pins
        let irSensor = SCNNode(geometry: SCNCapsule(capRadius: 0.028, height: 0.085))
        irSensor.geometry?.firstMaterial = Materials.sensorGlass
        irSensor.eulerAngles = SCNVector3(0.20, 0, CGFloat.pi / 2)
        irSensor.position = SCNVector3(-0.04 * CGFloat(mirror), 0.07, -0.172)
        shellGroup.addChildNode(irSensor)

        for idx in -1...1 {
            let pin = SCNNode(geometry: SCNCylinder(radius: 0.013, height: 0.012))
            (pin.geometry as? SCNCylinder)?.radialSegmentCount = 24
            pin.geometry?.firstMaterial = Materials.champagneGold
            pin.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
            pin.position = SCNVector3(CGFloat(idx) * 0.045 - 0.03 * CGFloat(mirror), -0.14, -0.176)
            shellGroup.addChildNode(pin)
        }

        // Rotate shellGroup so outer face (+Z) aims toward +X * side
        shellGroup.eulerAngles = SCNVector3(0, CGFloat.pi / 2 * side, 0)
        bud.addChildNode(shellGroup)

        // 7. Angled acoustic stem collar & sculpted dome noise-isolation foam tip (+Y points inward toward center)
        let nozzleAssembly = SCNNode()
        nozzleAssembly.position = SCNVector3(-0.18 * side, -0.05, 0.08)
        nozzleAssembly.eulerAngles = SCNVector3(0.18, 0.26 * side, CGFloat.pi / 2 * side)

        let stem = SCNNode(geometry: SCNCylinder(radius: 0.095, height: 0.20))
        (stem.geometry as? SCNCylinder)?.radialSegmentCount = 40
        stem.geometry?.firstMaterial = Materials.obsidianGloss
        nozzleAssembly.addChildNode(stem)

        let gunmetalCollar = SCNNode(geometry: SCNCylinder(radius: 0.102, height: 0.032))
        (gunmetalCollar.geometry as? SCNCylinder)?.radialSegmentCount = 40
        gunmetalCollar.geometry?.firstMaterial = Materials.darkGunmetal
        gunmetalCollar.position = SCNVector3(0, 0.095, 0)
        nozzleAssembly.addChildNode(gunmetalCollar)

        let tipNode = makeSculptedEarTip()
        tipNode.position = SCNVector3(0, 0.21, 0)
        nozzleAssembly.addChildNode(tipNode)

        bud.addChildNode(nozzleAssembly)
        return bud
    }

    // MARK: Sony WH-1000XM5 (Stepless Sliders + Domed Acoustic Cups)

    private static func buildWHXM5Headphones() -> SCNNode {
        let root = SCNNode()

        // 1. Slim seamless composite headband arch
        let band = makeBandArchNode(
            startDeg: 14, endDeg: 166,
            radiusX: 0.95, radiusY: 0.98, centerY: 0.12,
            tubeThickness: 0.038, tubeWidth: 0.12,
            crownBulge: 0.018,
            material: Materials.xm5MatteShell
        )
        root.addChildNode(band)

        let padArch = makeBandArchNode(
            startDeg: 45, endDeg: 135,
            radiusX: 0.922, radiusY: 0.950, centerY: 0.118,
            tubeThickness: 0.022, tubeWidth: 0.108,
            crownBulge: 0.014,
            material: Materials.leatherette
        )
        root.addChildNode(padArch)

        // 2. Stepless cylindrical sliders + domed WH-1000XM5 oval cups
        for side in [CGFloat(-1), CGFloat(1)] {
            let ferrule = SCNNode(geometry: SCNCone(topRadius: 0.039, bottomRadius: 0.027, height: 0.09))
            (ferrule.geometry as? SCNCone)?.radialSegmentCount = 32
            ferrule.geometry?.firstMaterial = Materials.xm5MatteShell
            ferrule.position = SCNVector3(0.926 * side, 0.34, 0)
            ferrule.eulerAngles = SCNVector3(0, 0, 0.16 * side)
            root.addChildNode(ferrule)

            let slider = SCNNode(geometry: SCNCylinder(radius: 0.024, height: 0.56))
            (slider.geometry as? SCNCylinder)?.radialSegmentCount = 32
            slider.geometry?.firstMaterial = Materials.darkGunmetal
            slider.position = SCNVector3(0.942 * side, 0.04, 0)
            slider.eulerAngles = SCNVector3(0, 0, 0.04 * side)
            root.addChildNode(slider)

            let socket = SCNNode(geometry: SCNCapsule(capRadius: 0.038, height: 0.22))
            socket.geometry?.firstMaterial = Materials.xm5MatteShell
            socket.position = SCNVector3(0.935 * side, -0.26, 0.01)
            socket.eulerAngles = SCNVector3(0.08, 0, 0.06 * side)
            root.addChildNode(socket)

            let cupGroup = SCNNode()
            cupGroup.position = SCNVector3(0.83 * side, -0.58, 0.01)
            cupGroup.eulerAngles = SCNVector3(0.03, -0.11 * side, 0.07 * side)

            // Domed 3D oval outer acoustic cup shell (zero flat slab faces)
            let cupShell = makeDomedOvalCupNode(
                width: 0.64, height: 0.90, depth: 0.19, dome: 0.055,
                material: Materials.xm5MatteShell
            )
            cupShell.eulerAngles = SCNVector3(0, CGFloat.pi / 2 * side, 0)
            cupShell.position = SCNVector3(0.035 * side, 0, 0)
            cupGroup.addChildNode(cupShell)

            // Dual champagne-gold mic ports contoured flush on the domed outer surface
            for zOffset in [CGFloat(0.11), CGFloat(-0.11)] {
                let port = SCNNode(geometry: SCNCylinder(radius: 0.032, height: 0.010))
                (port.geometry as? SCNCylinder)?.radialSegmentCount = 32
                port.geometry?.firstMaterial = Materials.copperMesh
                port.eulerAngles = SCNVector3(zOffset > 0 ? 0.20 : -0.20, 0, CGFloat.pi / 2 - 0.34 * side)
                port.position = SCNVector3(0.146 * side, 0.20, zOffset)
                cupGroup.addChildNode(port)
            }

            let pad = makeOvalPadNode(
                radiusX: 0.285, radiusY: 0.395, tubeRadius: 0.076,
                segments: 64, radialSegments: 24,
                material: Materials.leatherette
            )
            pad.eulerAngles = SCNVector3(0, CGFloat.pi / 2, 0)
            pad.position = SCNVector3(-0.072 * side, 0, 0)
            cupGroup.addChildNode(pad)

            let driver = SCNNode(geometry: SCNShape(path: smoothOvalPath(width: 0.44, height: 0.66), extrusionDepth: 0.02))
            driver.geometry?.firstMaterial = Materials.darkCloth
            driver.eulerAngles = SCNVector3(0, CGFloat.pi / 2 * side, 0)
            driver.position = SCNVector3(-0.025 * side, 0, 0)
            cupGroup.addChildNode(driver)

            root.addChildNode(cupGroup)
        }

        root.position = SCNVector3(0, 0.04, 0)
        return root
    }

    // MARK: Sony WH-1000XM4 / ULT Classic Yoke Over-Ear

    private static func buildWHClassicHeadphones() -> SCNNode {
        let root = SCNNode()

        let band = makeBandArchNode(
            startDeg: 10, endDeg: 170,
            radiusX: 0.96, radiusY: 0.96, centerY: 0.14,
            tubeThickness: 0.050, tubeWidth: 0.160,
            crownBulge: 0.022,
            material: Materials.xm5MatteShell
        )
        root.addChildNode(band)

        for side in [CGFloat(-1), CGFloat(1)] {
            let copperBand = SCNNode(geometry: SCNBox(width: 0.052, height: 0.040, length: 0.132, chamferRadius: 0.010))
            copperBand.geometry?.firstMaterial = Materials.champagneGold
            copperBand.position = SCNVector3(0.942 * side, 0.30, 0)
            copperBand.eulerAngles = SCNVector3(0, 0, 0.12 * side)
            root.addChildNode(copperBand)

            let sliderBar = SCNNode(geometry: SCNBox(width: 0.036, height: 0.44, length: 0.105, chamferRadius: 0.012))
            sliderBar.geometry?.firstMaterial = Materials.darkGunmetal
            sliderBar.position = SCNVector3(0.955 * side, 0.09, 0)
            sliderBar.eulerAngles = SCNVector3(0, 0, 0.04 * side)
            root.addChildNode(sliderBar)

            let cupGroup = SCNNode()
            cupGroup.position = SCNVector3(0.84 * side, -0.58, 0.01)
            cupGroup.eulerAngles = SCNVector3(0.03, -0.10 * side, 0.06 * side)

            let cupShell = makeDomedOvalCupNode(
                width: 0.66, height: 0.90, depth: 0.20, dome: 0.055,
                material: Materials.xm5SatinCap
            )
            cupShell.eulerAngles = SCNVector3(0, CGFloat.pi / 2 * side, 0)
            cupShell.position = SCNVector3(0.035 * side, 0, 0)
            cupGroup.addChildNode(cupShell)

            let forkBridge = SCNNode(geometry: SCNCapsule(capRadius: 0.022, height: 0.38))
            forkBridge.geometry?.firstMaterial = Materials.darkGunmetal
            forkBridge.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
            forkBridge.position = SCNVector3(0.115 * side, 0.45, 0)
            cupGroup.addChildNode(forkBridge)

            let forkRear = SCNNode(geometry: SCNCapsule(capRadius: 0.022, height: 0.44))
            forkRear.geometry?.firstMaterial = Materials.darkGunmetal
            forkRear.position = SCNVector3(0.145 * side, 0.24, -0.17)
            forkRear.eulerAngles = SCNVector3(0, 0, -0.04 * side)
            cupGroup.addChildNode(forkRear)

            let copperMic = SCNNode(geometry: SCNTorus(ringRadius: 0.056, pipeRadius: 0.011))
            copperMic.geometry?.firstMaterial = Materials.champagneGold
            copperMic.eulerAngles = SCNVector3(0.12, 0, CGFloat.pi / 2 - 0.28 * side)
            copperMic.position = SCNVector3(0.174 * side, 0.21, 0.05)
            cupGroup.addChildNode(copperMic)

            let accentBar = SCNNode(geometry: SCNCapsule(capRadius: 0.010, height: 0.14))
            accentBar.geometry?.firstMaterial = Materials.champagneGold
            accentBar.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
            accentBar.position = SCNVector3(0.168 * side, -0.20, 0.0)
            cupGroup.addChildNode(accentBar)

            let pad = makeOvalPadNode(
                radiusX: 0.285, radiusY: 0.395, tubeRadius: 0.078,
                segments: 64, radialSegments: 24,
                material: Materials.leatherette
            )
            pad.eulerAngles = SCNVector3(0, CGFloat.pi / 2, 0)
            pad.position = SCNVector3(-0.072 * side, 0, 0)
            cupGroup.addChildNode(pad)

            let driver = SCNNode(geometry: SCNShape(path: smoothOvalPath(width: 0.44, height: 0.66), extrusionDepth: 0.02))
            driver.geometry?.firstMaterial = Materials.darkCloth
            driver.eulerAngles = SCNVector3(0, CGFloat.pi / 2 * side, 0)
            driver.position = SCNVector3(-0.025 * side, 0, 0)
            cupGroup.addChildNode(driver)

            root.addChildNode(cupGroup)
        }

        root.position = SCNVector3(0, 0.04, 0)
        return root
    }

    // MARK: Generic TWS / Pebble Earbuds (Sculpted Dome Pebbles + Flange Tip)

    private static func buildTWSBudsPair() -> SCNNode {
        let root = SCNNode()
        for side in [CGFloat(-1), CGFloat(1)] {
            let bud = SCNNode()
            bud.position = SCNVector3(0.90 * side, 0.04, 0)
            bud.eulerAngles = SCNVector3(0.16, side < 0 ? 0.50 : -0.72, 0.08 * side)

            let shellGroup = SCNNode()
            let pebbleBody = makeDomedOvalCupNode(
                width: 0.64, height: 0.68, depth: 0.26, dome: 0.09,
                material: Materials.obsidianGloss
            )
            shellGroup.addChildNode(pebbleBody)

            let ceramicCap = makeDomedOvalCupNode(
                width: 0.48, height: 0.50, depth: 0.06, dome: 0.055,
                material: Materials.slateCeramic
            )
            ceramicCap.position = SCNVector3(0, 0, 0.145)
            shellGroup.addChildNode(ceramicCap)

            shellGroup.eulerAngles = SCNVector3(0, CGFloat.pi / 2 * side, 0)
            bud.addChildNode(shellGroup)

            let nozzle = SCNNode()
            nozzle.position = SCNVector3(-0.18 * side, -0.02, 0.08)
            nozzle.eulerAngles = SCNVector3(0.15, 0.26 * side, CGFloat.pi / 2 * side)

            let stem = SCNNode(geometry: SCNCylinder(radius: 0.085, height: 0.18))
            (stem.geometry as? SCNCylinder)?.radialSegmentCount = 36
            stem.geometry?.firstMaterial = Materials.obsidianGloss
            nozzle.addChildNode(stem)

            let tip = makeSculptedEarTip()
            tip.position = SCNVector3(0, 0.16, 0)
            nozzle.addChildNode(tip)
            bud.addChildNode(nozzle)

            root.addChildNode(bud)
        }
        return root
    }

    // MARK: Sculpted Parametric 3D Shell & Ear Tip Builders

    /// Generates an authentic curved 3D umbrella/dome memory-foam or silicone ear tip (+Y tip nose) with dark acoustic sound bore.
    private static func makeSculptedEarTip() -> SCNNode {
        let tipRoot = SCNNode()

        let points: [(r: Float, h: Float)] = [
            (0.058, -0.03),  // inner skirt lip wrapped toward nozzle
            (0.160, -0.055), // flared umbrella rim
            (0.186, -0.01),  // outer belly curve
            (0.180, 0.05),   // rounded wall
            (0.142, 0.11),   // dome taper
            (0.090, 0.155),  // soft rounded nose
            (0.058, 0.165),  // bore lip crest
            (0.050, 0.150),  // inner bore bevel
            (0.048, 0.04),   // deep recessed acoustic channel
        ]

        let tipGeom = latheTipGeometry(profile: points, steps: 48, material: Materials.memoryFoam)
        tipRoot.addChildNode(SCNNode(geometry: tipGeom))

        let boreMesh = SCNNode(geometry: SCNCylinder(radius: 0.048, height: 0.016))
        (boreMesh.geometry as? SCNCylinder)?.radialSegmentCount = 32
        boreMesh.geometry?.firstMaterial = Materials.darkCloth
        boreMesh.position = SCNVector3(0, 0.105, 0)
        tipRoot.addChildNode(boreMesh)

        return tipRoot
    }

    private static func makeDomedOvalCupNode(
        width: Float,
        height: Float,
        depth: Float,
        dome: Float,
        material: SCNMaterial
    ) -> SCNNode {
        let halfD = depth * 0.5
        let geom = sculptedShellGeometry(uSteps: 72, vSteps: 28, material: material) { u, t in
            let theta = t * .pi
            let rRad = sin(theta)
            let zBase = cos(theta) * halfD
            let frontExtra = cos(theta) > 0 ? dome * pow(cos(theta), 1.4) : 0
            let c = cos(u)
            let s = sin(u)
            let exp: Float = 0.88
            let x = copysign(pow(abs(c), exp), c) * width * 0.5 * rRad
            let y = copysign(pow(abs(s), exp), s) * height * 0.5 * rRad
            return SIMD3<Float>(x, y, zBase + frontExtra)
        }
        return SCNNode(geometry: geom)
    }

    /// Signature Sony WF-1000XM5 asymmetric rounded bean XY silhouette.
    private static func wfXM5XY(u: Float, width: Float, height: Float, mirrorX: Float) -> SIMD2<Float> {
        let sn = sin(u)
        let cs = cos(u)
        // Fuller ergonomic upper lobe tapering smoothly toward lower front bezel
        let pinch = 1.0 + 0.10 * sn - 0.05 * cos(u * 2.0)
        let bulge = 1.0 + 0.04 * cos(u * 3.0 - 0.5)
        let x = mirrorX * (width * 0.5) * pinch * cs * bulge
        let y = (height * 0.5) * sn * (1.0 - 0.04 * cs)
        return SIMD2<Float>(x, y)
    }

    /// Parametric lofted closed-ring surface mesh (`u ∈ [0, 2π)` CCW, `t ∈ [0, 1]` from `+Z` dome toward `-Z`).
    /// Winding and outward finite-difference normals guarantee zero flat planes and crisp wrap-around specular curves.
    private static func sculptedShellGeometry(
        uSteps: Int,
        vSteps: Int,
        invertWinding: Bool = false,
        material: SCNMaterial,
        evaluator: (Float, Float) -> SIMD3<Float>
    ) -> SCNGeometry {
        var grid = [[SIMD3<Float>]](repeating: [SIMD3<Float>](repeating: .zero, count: uSteps + 1), count: vSteps + 1)
        for v in 0...vSteps {
            let t = Float(v) / Float(vSteps)
            for uIdx in 0...uSteps {
                let u = Float(uIdx) / Float(uSteps) * Float.pi * 2.0
                grid[v][uIdx] = evaluator(u, t)
            }
        }

        let stride = uSteps + 1
        var vertices: [SCNVector3] = []
        var normals: [SCNVector3] = []
        vertices.reserveCapacity((vSteps + 1) * stride)
        normals.reserveCapacity((vSteps + 1) * stride)

        for v in 0...vSteps {
            let vPrev = max(0, v - 1)
            let vNext = min(vSteps, v + 1)
            for uIdx in 0...uSteps {
                let uPrev = (uIdx - 1 + uSteps) % uSteps
                let uNext = (uIdx + 1) % uSteps

                let p = grid[v][uIdx]
                let dpDv = grid[vNext][uIdx] - grid[vPrev][uIdx]
                let dpDu = grid[v][uNext] - grid[v][uPrev]
                var n = invertWinding ? simd_cross(dpDu, dpDv) : simd_cross(dpDv, dpDu)
                let len = simd_length(n)
                if len > 1e-6 {
                    n /= len
                } else {
                    n = SIMD3<Float>(0, 0, v == 0 ? 1 : -1)
                }

                vertices.append(SCNVector3(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z)))
                normals.append(SCNVector3(CGFloat(n.x), CGFloat(n.y), CGFloat(n.z)))
            }
        }

        var indices: [Int32] = []
        indices.reserveCapacity(vSteps * uSteps * 6)
        for v in 0..<vSteps {
            let r0 = Int32(v * stride)
            let r1 = Int32((v + 1) * stride)
            for uIdx in 0..<uSteps {
                let a = r0 + Int32(uIdx)
                let b = r0 + Int32(uIdx + 1)
                let c = r1 + Int32(uIdx)
                let d = r1 + Int32(uIdx + 1)
                if invertWinding {
                    indices.append(contentsOf: [a, b, c, b, d, c])
                } else {
                    indices.append(contentsOf: [a, c, b, b, c, d])
                }
            }
        }

        let vSrc = SCNGeometrySource(vertices: vertices)
        let nSrc = SCNGeometrySource(normals: normals)
        let el = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        let geom = SCNGeometry(sources: [vSrc, nSrc], elements: [el])
        geom.materials = [material]
        return geom
    }

    /// Revolves a 2D tip cross-section profile around `+Y` with outward smooth normals and recessed sound bore.
    private static func latheTipGeometry(
        profile: [(r: Float, h: Float)],
        steps: Int,
        material: SCNMaterial
    ) -> SCNGeometry {
        let rows = profile.count
        let stride = steps + 1
        var grid = [[SIMD3<Float>]](repeating: [SIMD3<Float>](repeating: .zero, count: stride), count: rows)

        for row in 0..<rows {
            let (r, y) = profile[row]
            for col in 0...steps {
                let a = Float(col) / Float(steps) * Float.pi * 2.0
                grid[row][col] = SIMD3<Float>(r * cos(a), y, r * sin(a))
            }
        }

        var vertices: [SCNVector3] = []
        var normals: [SCNVector3] = []
        for row in 0..<rows {
            let rPrev = max(0, row - 1)
            let rNext = min(rows - 1, row + 1)
            for col in 0...steps {
                let cPrev = (col - 1 + steps) % steps
                let cNext = (col + 1) % steps
                let p = grid[row][col]
                let dpRow = grid[rNext][col] - grid[rPrev][col]
                let dpCol = grid[row][cNext] - grid[row][cPrev]
                var n = simd_cross(dpRow, dpCol)
                let len = simd_length(n)
                n = len > 1e-6 ? n / len : SIMD3<Float>(0, 1, 0)
                vertices.append(SCNVector3(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z)))
                normals.append(SCNVector3(CGFloat(n.x), CGFloat(n.y), CGFloat(n.z)))
            }
        }

        var indices: [Int32] = []
        for row in 0..<(rows - 1) {
            let r0 = Int32(row * stride)
            let r1 = Int32((row + 1) * stride)
            for col in 0..<steps {
                let a = r0 + Int32(col)
                let b = r0 + Int32(col + 1)
                let c = r1 + Int32(col)
                let d = r1 + Int32(col + 1)
                indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }

        let geom = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geom.materials = [material]
        return geom
    }

    /// High-density 120-vertex superellipse oval contour for inner driver baffles.
    private static func smoothOvalPath(width w: CGFloat, height h: CGFloat) -> NSBezierPath {
        let rx = w * 0.5
        let ry = h * 0.5
        let exp: CGFloat = 0.86
        let steps = 120
        let path = NSBezierPath()
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps) * .pi * 2.0
            let c = cos(t)
            let s = sin(t)
            let pt = NSPoint(x: copysign(pow(abs(c), exp), c) * rx, y: copysign(pow(abs(s), exp), s) * ry)
            if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
        }
        path.close()
        return path
    }

    /// Generates an open, smooth semicircular headband arch using swept elliptical rings (zero lower torus loop).
    private static func makeBandArchNode(
        startDeg: Double, endDeg: Double,
        radiusX: Double, radiusY: Double, centerY: Double,
        tubeThickness: Float, tubeWidth: Float, crownBulge: Float,
        material: SCNMaterial
    ) -> SCNNode {
        let steps = 56
        let radialSteps = 28
        var spine: [SIMD3<Float>] = []
        var rx: [Float] = []
        var rz: [Float] = []
        spine.reserveCapacity(steps + 1)

        for i in 0...steps {
            let u = Double(i) / Double(steps)
            let deg = startDeg + (endDeg - startDeg) * u
            let rad = deg * .pi / 180.0
            let x = Float(-cos(rad) * radiusX)
            let y = Float(centerY + sin(rad) * radiusY)
            spine.append(SIMD3<Float>(x, y, 0))

            let crownWeight = sin(Float(u) * .pi)
            rx.append(tubeThickness + crownBulge * 0.5 * crownWeight)
            rz.append(tubeWidth + crownBulge * crownWeight)
        }

        let geometry = sweptTubeGeometry(
            spine: spine, radiiN: rx, radiiB: rz, radialSteps: radialSteps, closedLoop: false, material: material
        )
        return SCNNode(geometry: geometry)
    }

    /// Generates a seamless closed oval earpad cushion (torus-like oval loop).
    private static func makeOvalPadNode(
        radiusX: Double, radiusY: Double, tubeRadius: Float,
        segments: Int, radialSegments: Int,
        material: SCNMaterial
    ) -> SCNNode {
        var spine: [SIMD3<Float>] = []
        spine.reserveCapacity(segments)
        for i in 0..<segments {
            let a = Double(i) / Double(segments) * .pi * 2.0
            spine.append(SIMD3<Float>(Float(cos(a) * radiusX), Float(sin(a) * radiusY), 0))
        }
        let rx = [Float](repeating: tubeRadius * 0.92, count: segments)
        let rz = [Float](repeating: tubeRadius * 1.12, count: segments)
        let geometry = sweptTubeGeometry(
            spine: spine, radiiN: rx, radiiB: rz, radialSteps: radialSegments, closedLoop: true, material: material
        )
        return SCNNode(geometry: geometry)
    }

    private static func sweptTubeGeometry(
        spine: [SIMD3<Float>],
        radiiN: [Float],
        radiiB: [Float],
        radialSteps: Int,
        closedLoop: Bool,
        material: SCNMaterial
    ) -> SCNGeometry {
        let count = spine.count
        var vertices: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var indices: [Int32] = []

        let refZ = SIMD3<Float>(0, 0, 1)

        var frames: [(N: SIMD3<Float>, B: SIMD3<Float>, T: SIMD3<Float>)] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            let prev = spine[closedLoop ? (i - 1 + count) % count : max(0, i - 1)]
            let next = spine[closedLoop ? (i + 1) % count : min(count - 1, i + 1)]
            let tangent = simd_normalize(next - prev)
            let b = simd_normalize(abs(simd_dot(tangent, refZ)) > 0.9 ? SIMD3<Float>(1, 0, 0) : refZ)
            let n = simd_normalize(simd_cross(b, tangent))
            let bOrtho = simd_normalize(simd_cross(tangent, n))
            frames.append((n, bOrtho, tangent))
        }

        let ringStride = radialSteps + 1
        for i in 0..<count {
            let p = spine[i]
            let (N, B, _) = frames[i]
            let rN = radiiN[i]
            let rB = radiiB[i]
            for s in 0...radialSteps {
                let theta = Float(s) / Float(radialSteps) * Float.pi * 2.0
                let c = cos(theta)
                let sn = sin(theta)
                let offset = N * (rN * c) + B * (rB * sn)
                let norm = simd_normalize(N * (c / max(rN, 0.001)) + B * (sn / max(rB, 0.001)))
                vertices.append(SCNVector3(CGFloat(p.x + offset.x), CGFloat(p.y + offset.y), CGFloat(p.z + offset.z)))
                normals.append(SCNVector3(CGFloat(norm.x), CGFloat(norm.y), CGFloat(norm.z)))
            }
        }

        let segmentCount = closedLoop ? count : count - 1
        for i in 0..<segmentCount {
            let r0 = Int32(i * ringStride)
            let r1 = Int32(((i + 1) % count) * ringStride)
            for s in 0..<radialSteps {
                let a = r0 + Int32(s)
                let b = r0 + Int32(s + 1)
                let c = r1 + Int32(s)
                let d = r1 + Int32(s + 1)
                indices.append(contentsOf: [a, b, c, b, d, c])
            }
        }

        if !closedLoop, let firstT = frames.first?.T, let lastT = frames.last?.T {
            let startCenterIdx = Int32(vertices.count)
            let p0 = spine[0]
            vertices.append(SCNVector3(CGFloat(p0.x), CGFloat(p0.y), CGFloat(p0.z)))
            normals.append(SCNVector3(CGFloat(-firstT.x), CGFloat(-firstT.y), CGFloat(-firstT.z)))
            for s in 0..<radialSteps {
                let baseStart = Int32(vertices.count)
                let theta0 = Float(s) / Float(radialSteps) * Float.pi * 2.0
                let theta1 = Float(s + 1) / Float(radialSteps) * Float.pi * 2.0
                let (N, B, _) = frames[0]
                let o0 = N * (radiiN[0] * cos(theta0)) + B * (radiiB[0] * sin(theta0))
                let o1 = N * (radiiN[0] * cos(theta1)) + B * (radiiB[0] * sin(theta1))
                vertices.append(SCNVector3(CGFloat(p0.x + o1.x), CGFloat(p0.y + o1.y), CGFloat(p0.z + o1.z)))
                vertices.append(SCNVector3(CGFloat(p0.x + o0.x), CGFloat(p0.y + o0.y), CGFloat(p0.z + o0.z)))
                normals.append(SCNVector3(CGFloat(-firstT.x), CGFloat(-firstT.y), CGFloat(-firstT.z)))
                normals.append(SCNVector3(CGFloat(-firstT.x), CGFloat(-firstT.y), CGFloat(-firstT.z)))
                indices.append(contentsOf: [startCenterIdx, baseStart, baseStart + 1])
            }

            let endIdx = count - 1
            let endCenterIdx = Int32(vertices.count)
            let pN = spine[endIdx]
            vertices.append(SCNVector3(CGFloat(pN.x), CGFloat(pN.y), CGFloat(pN.z)))
            normals.append(SCNVector3(CGFloat(lastT.x), CGFloat(lastT.y), CGFloat(lastT.z)))
            for s in 0..<radialSteps {
                let baseEnd = Int32(vertices.count)
                let theta0 = Float(s) / Float(radialSteps) * Float.pi * 2.0
                let theta1 = Float(s + 1) / Float(radialSteps) * Float.pi * 2.0
                let (N, B, _) = frames[endIdx]
                let o0 = N * (radiiN[endIdx] * cos(theta0)) + B * (radiiB[endIdx] * sin(theta0))
                let o1 = N * (radiiN[endIdx] * cos(theta1)) + B * (radiiB[endIdx] * sin(theta1))
                vertices.append(SCNVector3(CGFloat(pN.x + o0.x), CGFloat(pN.y + o0.y), CGFloat(pN.z + o0.z)))
                vertices.append(SCNVector3(CGFloat(pN.x + o1.x), CGFloat(pN.y + o1.y), CGFloat(pN.z + o1.z)))
                normals.append(SCNVector3(CGFloat(lastT.x), CGFloat(lastT.y), CGFloat(lastT.z)))
                normals.append(SCNVector3(CGFloat(lastT.x), CGFloat(lastT.y), CGFloat(lastT.z)))
                indices.append(contentsOf: [endCenterIdx, baseEnd, baseEnd + 1])
            }
        }

        let geom = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geom.materials = [material]
        return geom
    }

    // MARK: High-Contrast Dark-Studio Lighting, Fixed Exposure Camera & Materials

    private func buildLighting() {
        scene.background.contents = NSColor.clear
        // Crisp dark studio reflection map with narrow light strips prevents flat grey washout.
        scene.lightingEnvironment.contents = Self.studioEnvironment()
        scene.lightingEnvironment.intensity = 1.15

        let key = SCNLight()
        key.type = .directional
        key.intensity = 950
        key.color = NSColor(srgbRed: 1.0, green: 0.98, blue: 0.95, alpha: 1)
        let keyNode = SCNNode()
        keyNode.light = key
        keyNode.eulerAngles = SCNVector3(-0.62, 0.58, 0)
        scene.rootNode.addChildNode(keyNode)

        let rimCool = SCNLight()
        rimCool.type = .directional
        rimCool.intensity = 780
        rimCool.color = NSColor(srgbRed: 0.55, green: 0.80, blue: 1.0, alpha: 1)
        let rimNode = SCNNode()
        rimNode.light = rimCool
        rimNode.eulerAngles = SCNVector3(0.30, .pi * 0.86, 0)
        scene.rootNode.addChildNode(rimNode)

        let rimWarm = SCNLight()
        rimWarm.type = .directional
        rimWarm.intensity = 420
        rimWarm.color = NSColor(srgbRed: 1.0, green: 0.86, blue: 0.72, alpha: 1)
        let rimWarmNode = SCNNode()
        rimWarmNode.light = rimWarm
        rimWarmNode.eulerAngles = SCNVector3(-0.18, -.pi * 0.78, 0)
        scene.rootNode.addChildNode(rimWarmNode)

        let fill = SCNLight()
        fill.type = .directional
        fill.intensity = 220
        fill.color = NSColor(srgbRed: 0.92, green: 0.88, blue: 0.85, alpha: 1)
        let fillNode = SCNNode()
        fillNode.light = fill
        fillNode.eulerAngles = SCNVector3(0.42, -0.70, 0)
        scene.rootNode.addChildNode(fillNode)

        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.intensity = 95
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        scene.rootNode.addChildNode(ambientNode)
    }

    private func buildCamera() {
        let camera = SCNCamera()
        camera.projectionDirection = .horizontal
        camera.fieldOfView = 33
        // Fixed exposure sRGB rendering avoids Metal transparent-layer HDR color drift / grey washout.
        camera.wantsHDR = false
        let node = SCNNode()
        node.camera = camera
        node.position = SCNVector3(0, -0.02, 6.1)
        scene.rootNode.addChildNode(node)
    }

    /// Dark-room studio HDRI with sharp light ribbons so black finishes stay rich black while gleaming at curves.
    private static func studioEnvironment() -> NSImage {
        let size = NSSize(width: 512, height: 256)
        return NSImage(size: size, flipped: false) { rect in
            NSGradient(colorsAndLocations:
                (NSColor(srgbRed: 0.03, green: 0.035, blue: 0.055, alpha: 1), 0.0),
                (NSColor(srgbRed: 0.05, green: 0.06, blue: 0.095, alpha: 1), 0.50),
                (NSColor(srgbRed: 0.08, green: 0.10, blue: 0.16, alpha: 1), 1.0)
            )?.draw(in: rect, angle: 90)

            // Overhead diagonal softbox strip for clean sculpted highlight ribbon
            NSColor(srgbRed: 0.94, green: 0.96, blue: 1.0, alpha: 0.95).setFill()
            NSBezierPath(roundedRect: NSRect(x: 90, y: 175, width: 220, height: 22), xRadius: 11, yRadius: 11).fill()

            // Secondary warm side strip for champagne-bronze metallic glint
            NSColor(srgbRed: 1.0, green: 0.88, blue: 0.72, alpha: 0.65).setFill()
            NSBezierPath(roundedRect: NSRect(x: 330, y: 95, width: 110, height: 18), xRadius: 9, yRadius: 9).fill()

            return true
        }
    }

    private static func makeMicMeshImage() -> NSImage {
        let s = NSSize(width: 64, height: 64)
        return NSImage(size: s, flipped: false) { rect in
            NSColor(srgbRed: 0.78, green: 0.63, blue: 0.44, alpha: 1).setFill()
            rect.fill()
            NSColor(srgbRed: 0.09, green: 0.07, blue: 0.06, alpha: 1).setFill()
            for y in stride(from: 4.0, to: 62.0, by: 7.5) {
                let offset = Int(y / 7.5) % 2 == 0 ? 0.0 : 3.75
                for x in stride(from: 2.0 + offset, to: 62.0, by: 7.5) {
                    NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 4.2, height: 4.2)).fill()
                }
            }
            return true
        }
    }

    @MainActor
    private enum Materials {
        static let obsidianGloss = make(red: 0.025, green: 0.028, blue: 0.036, roughness: 0.11, metalness: 0.06, clearCoat: 0.88)
        static let xm5SatinCap = make(red: 0.065, green: 0.070, blue: 0.088, roughness: 0.56, metalness: 0.08, clearCoat: 0.05)
        static let xm5MatteShell = make(red: 0.055, green: 0.060, blue: 0.078, roughness: 0.66, metalness: 0.05, clearCoat: 0.03)
        static let darkChromeSeam = make(red: 0.018, green: 0.020, blue: 0.026, roughness: 0.28, metalness: 0.45, clearCoat: 0.25)
        static let darkGunmetal = make(red: 0.19, green: 0.21, blue: 0.25, roughness: 0.26, metalness: 0.88, clearCoat: 0.12)
        static let leatherette = make(red: 0.045, green: 0.048, blue: 0.058, roughness: 0.82, metalness: 0.0, clearCoat: 0.0)
        static let memoryFoam = make(red: 0.06, green: 0.062, blue: 0.075, roughness: 0.90, metalness: 0.0, clearCoat: 0.0)
        static let darkCloth = make(red: 0.022, green: 0.024, blue: 0.030, roughness: 0.96, metalness: 0.0, clearCoat: 0.0)
        static let slateCeramic = make(red: 0.28, green: 0.31, blue: 0.38, roughness: 0.34, metalness: 0.08, clearCoat: 0.30)
        static let sensorGlass = make(red: 0.02, green: 0.025, blue: 0.045, roughness: 0.05, metalness: 0.15, clearCoat: 1.0)
        static let champagneGold = make(red: 0.82, green: 0.66, blue: 0.46, roughness: 0.26, metalness: 0.88, clearCoat: 0.12)
        static let copperMesh: SCNMaterial = {
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = makeMicMeshImage()
            m.metalness.contents = 0.78
            m.roughness.contents = 0.34
            return m
        }()

        static func make(red: CGFloat, green: CGFloat, blue: CGFloat, roughness: CGFloat, metalness: CGFloat, clearCoat: CGFloat) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
            m.roughness.contents = roughness
            m.metalness.contents = metalness
            m.clearCoat.contents = clearCoat
            m.clearCoatRoughness.contents = 0.12
            return m
        }
    }

    private static func rad(_ deg: Double) -> Double { deg * .pi / 180 }
    private static func clamp(_ v: Double, _ limit: Double) -> Double { min(max(v, -limit), limit) }
    private static func wrap(_ deg: Double) -> Double {
        var d = deg.truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }
}

struct Headset3DView: NSViewRepresentable {
    var state: HeadsetState
    var live: LiveReadout
    var model: HeadsetVisualModel = .wfXM5

    func makeCoordinator() -> HeadsetScene { HeadsetScene() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 60
        view.isPlaying = true
        view.allowsCameraControl = false
        context.coordinator.setModel(model)
        context.coordinator.setState(state)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        context.coordinator.setModel(model)
        context.coordinator.setState(state)
        if state == .live {
            context.coordinator.apply(live)
        }
    }
}
