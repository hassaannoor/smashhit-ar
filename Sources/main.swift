// SmashAR — a tiny Smash Hit–style proof of concept for ARKit.
// Glass panes float toward you in your room. Tap to throw metal balls and shatter them.
// Hit blue crystals for +3 balls. Let a pane reach you and you lose 10 balls.

import UIKit
import ARKit
import SceneKit
import simd

// MARK: - Game objects

final class Pane {
    let node: SCNNode
    let size: SIMD2<Float>
    let thickness: Float
    let velocity: SIMD3<Float>
    var traveled: Float = 0
    var lastCamLocal: SIMD3<Float>?
    init(node: SCNNode, size: SIMD2<Float>, thickness: Float, velocity: SIMD3<Float>) {
        self.node = node; self.size = size; self.thickness = thickness; self.velocity = velocity
    }
}

final class Crystal {
    let node: SCNNode
    let velocity: SIMD3<Float>
    var traveled: Float = 0
    init(node: SCNNode, velocity: SIMD3<Float>) { self.node = node; self.velocity = velocity }
}

final class Ball {
    let node: SCNNode
    var lastPos: SIMD3<Float>
    let born: CFTimeInterval
    init(node: SCNNode, born: CFTimeInterval) {
        self.node = node; self.lastPos = node.simdWorldPosition; self.born = born
    }
}

// MARK: - View controller

final class GameViewController: UIViewController, ARSessionDelegate, ARSCNViewDelegate {
    let sceneView = ARSCNView()
    let hud = UILabel()
    let message = UILabel()
    let flash = UIView()

    var panes: [Pane] = []
    var crystals: [Crystal] = []
    var balls: [Ball] = []

    var ballCount = 25
    var score = 0
    var running = false
    var trackingReady = false
    var lastTime: CFTimeInterval = 0
    var spawnTimer: Float = 0
    var displayLink: CADisplayLink?

    let ballRadius: Float = 0.035
    let spawnDistance: Float = 3.5
    let haptic = UIImpactFeedbackGenerator(style: .medium)
    let heavyHaptic = UIImpactFeedbackGenerator(style: .heavy)
    let planeHaptic = UIImpactFeedbackGenerator(style: .light)

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        sceneView.frame = view.bounds
        sceneView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sceneView.autoenablesDefaultLighting = true
        sceneView.automaticallyUpdatesLighting = true
        sceneView.session.delegate = self
        sceneView.delegate = self
        sceneView.scene.physicsWorld.gravity = SCNVector3(0, -4.0, 0)
        view.addSubview(sceneView)

        flash.frame = view.bounds
        flash.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        flash.backgroundColor = UIColor.red.withAlphaComponent(0.45)
        flash.alpha = 0
        flash.isUserInteractionEnabled = false
        view.addSubview(flash)

        hud.translatesAutoresizingMaskIntoConstraints = false
        hud.font = .monospacedDigitSystemFont(ofSize: 22, weight: .bold)
        hud.textColor = .white
        hud.shadowColor = .black
        hud.shadowOffset = CGSize(width: 1, height: 1)
        view.addSubview(hud)

        message.translatesAutoresizingMaskIntoConstraints = false
        message.font = .systemFont(ofSize: 26, weight: .heavy)
        message.textColor = .white
        message.textAlignment = .center
        message.numberOfLines = 0
        message.shadowColor = .black
        message.shadowOffset = CGSize(width: 1, height: 1)
        view.addSubview(message)

        NSLayoutConstraint.activate([
            hud.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            hud.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            message.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            message.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])

        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        updateHUD()
        message.text = "Slowly move your phone around\nto scan the room…"
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard ARWorldTrackingConfiguration.isSupported else {
            message.text = "ARKit world tracking\nis not supported on this device."
            return
        }
        let config = ARWorldTrackingConfiguration()
        config.environmentTexturing = .automatic
        config.planeDetection = [.horizontal, .vertical]
        sceneView.session.run(config)

        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sceneView.session.pause()
        displayLink?.invalidate()
    }

    // MARK: ARSessionDelegate

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        DispatchQueue.main.async {
            if case .normal = camera.trackingState {
                if !self.trackingReady {
                    self.trackingReady = true
                    if !self.running { self.message.text = "SMASH AR\n\nGrids show the walls & floor\nyour phone is tracking.\n\nTap to start" }
                }
            }
        }
    }

    // MARK: Tracking grid (ARSCNViewDelegate, render thread)

    func renderer(_ renderer: SCNSceneRenderer, didAdd node: SCNNode, for anchor: ARAnchor) {
        guard let plane = anchor as? ARPlaneAnchor else { return }
        let geo = SCNPlane()
        geo.materials = [Visuals.gridMaterial()]
        let grid = SCNNode(geometry: geo)
        grid.name = "grid"
        layoutGrid(grid, for: plane)
        grid.opacity = 0
        grid.runAction(.sequence([
            .fadeOpacity(to: 1, duration: 0.5),
            .repeatForever(.sequence([.fadeOpacity(to: 0.5, duration: 1.4), .fadeOpacity(to: 1, duration: 1.4)])),
        ]))
        node.addChildNode(grid)
        DispatchQueue.main.async { self.planeHaptic.impactOccurred() }
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let plane = anchor as? ARPlaneAnchor, let grid = node.childNode(withName: "grid", recursively: false) else { return }
        layoutGrid(grid, for: plane)
    }

    func layoutGrid(_ grid: SCNNode, for plane: ARPlaneAnchor) {
        guard let geo = grid.geometry as? SCNPlane else { return }
        var w = plane.extent.x, h = plane.extent.z, rot: Float = 0
        if #available(iOS 16.0, *) {
            w = plane.planeExtent.width; h = plane.planeExtent.height; rot = plane.planeExtent.rotationOnYAxis
        }
        Visuals.sizeGrid(geo, width: w, height: h)
        grid.simdPosition = plane.center
        grid.simdOrientation = simd_quatf(angle: rot, axis: [0, 1, 0]) * simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
    }

    // MARK: Input

    @objc func handleTap(_ g: UITapGestureRecognizer) {
        guard trackingReady else { return }
        if !running { startGame(); return }
        guard ballCount > 0 else { return }

        let p = g.location(in: sceneView)
        let near = sceneView.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 0))
        let far = sceneView.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 1))
        let origin = SIMD3<Float>(near.x, near.y, near.z)
        let dir = simd_normalize(SIMD3<Float>(far.x, far.y, far.z) - origin)
        throwBall(from: origin + dir * 0.15, dir: dir)
        ballCount -= 1
        updateHUD()
        if ballCount <= 0 { gameOver() }
    }

    func throwBall(from pos: SIMD3<Float>, dir: SIMD3<Float>) {
        let sphere = SCNSphere(radius: CGFloat(ballRadius))
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = UIColor(white: 0.85, alpha: 1)
        m.metalness.contents = 1.0
        m.roughness.contents = 0.15
        sphere.materials = [m]

        let node = SCNNode(geometry: sphere)
        node.simdWorldPosition = pos
        let body = SCNPhysicsBody(type: .dynamic, shape: SCNPhysicsShape(geometry: sphere))
        body.mass = 0.3
        body.categoryBitMask = 0
        body.collisionBitMask = 0
        body.isAffectedByGravity = true
        body.velocity = SCNVector3(dir * 9 + SIMD3<Float>(0, 0.8, 0))
        node.physicsBody = body
        sceneView.scene.rootNode.addChildNode(node)
        balls.append(Ball(node: node, born: CACurrentMediaTime()))
    }

    // MARK: Game flow

    func startGame() {
        clearAll()
        ballCount = 25
        score = 0
        spawnTimer = 0.5
        running = true
        message.text = nil
        updateHUD()
    }

    func gameOver() {
        running = false
        message.text = "GAME OVER\nScore: \(score)\n\nTap to play again"
    }

    func clearAll() {
        panes.forEach { $0.node.removeFromParentNode() }
        crystals.forEach { $0.node.removeFromParentNode() }
        balls.forEach { $0.node.removeFromParentNode() }
        panes.removeAll(); crystals.removeAll(); balls.removeAll()
    }

    func updateHUD() {
        hud.text = "● \(ballCount)    ★ \(score)"
    }

    // MARK: Spawning

    var cameraTransform: simd_float4x4? { sceneView.session.currentFrame?.camera.transform }

    func spawnObstacle() {
        guard let cam = cameraTransform else { return }
        let camPos = SIMD3<Float>(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
        var forward = -SIMD3<Float>(cam.columns.2.x, cam.columns.2.y, cam.columns.2.z)
        forward.y = 0
        if simd_length(forward) < 0.01 { forward = SIMD3<Float>(0, 0, -1) }
        forward = simd_normalize(forward)
        let right = simd_normalize(simd_cross(forward, SIMD3<Float>(0, 1, 0)))

        let lateral = Float.random(in: -0.7...0.7)
        let vertical = Float.random(in: -0.35...0.35)
        let pos = camPos + forward * spawnDistance + right * lateral + SIMD3<Float>(0, vertical, 0)
        // Aim at where the player is standing now, with a little scatter so some can be dodged.
        let target = camPos + right * Float.random(in: -0.3...0.3)
        let speed = min(0.35 + Float(score) * 0.012, 0.95)
        let velocity = simd_normalize(target - pos) * speed

        if Float.random(in: 0...1) < 0.2 {
            spawnCrystal(at: pos, velocity: velocity)
        } else {
            spawnPane(at: pos, facing: camPos, velocity: velocity)
        }
    }

    func spawnPane(at pos: SIMD3<Float>, facing camPos: SIMD3<Float>, velocity: SIMD3<Float>) {
        let w = Float.random(in: 0.3...0.7)
        let h = Float.random(in: 0.3...0.7)
        let t = Float.random(in: 0.08...0.2)
        let node = Visuals.glassBlock(width: w, height: h, depth: t)
        node.simdWorldPosition = pos
        node.simdLook(at: SIMD3<Float>(camPos.x, pos.y, camPos.z))
        node.opacity = 0
        node.runAction(.fadeIn(duration: 0.4))
        sceneView.scene.rootNode.addChildNode(node)
        panes.append(Pane(node: node, size: SIMD2(w, h), thickness: t, velocity: velocity))
    }

    func spawnCrystal(at pos: SIMD3<Float>, velocity: SIMD3<Float>) {
        let geo = SCNPyramid(width: 0.12, height: 0.18, length: 0.12)
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = UIColor(red: 0.2, green: 0.6, blue: 1.0, alpha: 1)
        m.emission.contents = UIColor(red: 0.05, green: 0.25, blue: 0.6, alpha: 1)
        m.metalness.contents = 0.3
        m.roughness.contents = 0.1
        geo.materials = [m]
        let pyr = SCNNode(geometry: geo)
        pyr.position = SCNVector3(0, -0.09, 0)
        let node = SCNNode()
        node.addChildNode(pyr)
        node.simdWorldPosition = pos
        node.runAction(.repeatForever(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 2)))
        sceneView.scene.rootNode.addChildNode(node)
        crystals.append(Crystal(node: node, velocity: velocity))
    }

    // MARK: Game loop

    @objc func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTime == 0 ? 0 : Float(min(now - lastTime, 0.05))
        lastTime = now
        guard running, let cam = cameraTransform else { return }
        let camPos = SIMD3<Float>(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)

        // Spawn
        spawnTimer -= dt
        if spawnTimer <= 0 {
            spawnObstacle()
            spawnTimer = max(0.8, 1.9 - Float(score) * 0.025)
        }

        // Move obstacles
        for p in panes {
            p.node.simdWorldPosition += p.velocity * dt
            p.traveled += simd_length(p.velocity) * dt
        }
        for c in crystals {
            c.node.simdWorldPosition += c.velocity * dt
            c.traveled += simd_length(c.velocity) * dt
        }

        // Ball vs glass / crystal
        for ball in balls {
            let pos = ball.node.presentation.simdWorldPosition
            for p in panes where segmentHitsPane(ball.lastPos, pos, pane: p, radius: ballRadius) {
                let v = ball.node.physicsBody.map { SIMD3<Float>($0.velocity) } ?? .zero
                shatter(p, impulseDir: simd_length(v) > 0.01 ? simd_normalize(v) : .zero)
                score += 1
                haptic.impactOccurred()
            }
            for c in crystals where distancePointToSegment(c.node.simdWorldPosition, ball.lastPos, pos) < ballRadius + 0.1 {
                collectCrystal(c)
            }
            ball.lastPos = pos
        }

        // Glass vs player
        for p in panes {
            let local = p.node.simdConvertPosition(camPos, from: nil)
            if let last = p.lastCamLocal,
               segmentHitsBox(last, local, size: p.size, thickness: p.thickness, radius: 0.08) {
                playerHit(by: p)
            }
            p.lastCamLocal = local
        }

        // Cleanup
        let maxTravel = spawnDistance + 2.0
        for p in panes where p.traveled > maxTravel { removePane(p) }
        crystals.removeAll { c in
            if c.traveled > maxTravel { c.node.removeFromParentNode(); return true }
            return false
        }
        balls.removeAll { b in
            if now - b.born > 3.5 { b.node.removeFromParentNode(); return true }
            return false
        }

        updateHUD()
    }

    // MARK: Collision helpers

    func segmentHitsPane(_ a: SIMD3<Float>, _ b: SIMD3<Float>, pane: Pane, radius: Float) -> Bool {
        guard pane.node.parent != nil else { return false }
        let la = pane.node.simdConvertPosition(a, from: nil)
        let lb = pane.node.simdConvertPosition(b, from: nil)
        return segmentHitsBox(la, lb, size: pane.size, thickness: pane.thickness, radius: radius)
    }

    /// Segment in the box's local space vs a thin box centered at origin, thin along z.
    func segmentHitsBox(_ a: SIMD3<Float>, _ b: SIMD3<Float>, size: SIMD2<Float>, thickness: Float, radius: Float) -> Bool {
        let halfT = thickness / 2 + radius
        if min(a.z, b.z) > halfT || max(a.z, b.z) < -halfT { return false }
        let s: Float = abs(a.z - b.z) > 1e-5 ? simd_clamp(a.z / (a.z - b.z), 0, 1) : 0
        let hit = a + (b - a) * s
        return abs(hit.x) <= size.x / 2 + radius && abs(hit.y) <= size.y / 2 + radius
    }

    func distancePointToSegment(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let ab = b - a
        let len2 = simd_length_squared(ab)
        let t = len2 > 1e-8 ? simd_clamp(simd_dot(p - a, ab) / len2, 0, 1) : 0
        return simd_distance(p, a + ab * t)
    }

    // MARK: Effects

    func removePane(_ p: Pane) {
        p.node.removeFromParentNode()
        panes.removeAll { $0 === p }
    }

    func shatter(_ p: Pane, impulseDir: SIMD3<Float>) {
        let cols = 3, rows = 3, layers = 2
        let cw = p.size.x / Float(cols), ch = p.size.y / Float(rows), cd = p.thickness / Float(layers)
        let mat = Visuals.glassMaterial()
        let root = sceneView.scene.rootNode
        let center = p.node.simdWorldPosition
        for i in 0..<cols { for j in 0..<rows { for k in 0..<layers {
            let sw = cw * .random(in: 0.55...0.95), sh = ch * .random(in: 0.55...0.95), sd = cd * .random(in: 0.6...0.95)
            let geo = SCNBox(width: CGFloat(sw), height: CGFloat(sh), length: CGFloat(sd), chamferRadius: 0.003)
            geo.materials = [mat]
            let chunk = SCNNode(geometry: geo)
            chunk.addChildNode(Visuals.edgeFrame(width: sw, height: sh, depth: sd, thickness: 0.003))
            let localPos = SIMD3<Float>(-p.size.x / 2 + cw * (Float(i) + 0.5),
                                        -p.size.y / 2 + ch * (Float(j) + 0.5),
                                        -p.thickness / 2 + cd * (Float(k) + 0.5))
            chunk.simdWorldTransform = p.node.simdWorldTransform
            chunk.simdWorldPosition = p.node.simdConvertPosition(localPos, to: nil)
            let body = SCNPhysicsBody(type: .dynamic, shape: SCNPhysicsShape(geometry: geo))
            body.mass = 0.05
            body.categoryBitMask = 0
            body.collisionBitMask = 0
            let outward = chunk.simdWorldPosition - center
            let jitter = SIMD3<Float>(.random(in: -1...1), .random(in: -0.3...1.5), .random(in: -1...1))
            let push: SIMD3<Float> = impulseDir * Float.random(in: 1.5...3.5)
            let spread: SIMD3<Float> = outward * Float(5) + jitter * Float(0.7)
            body.velocity = SCNVector3(push + spread)
            body.angularVelocity = SCNVector4(Float.random(in: -1...1), Float.random(in: -1...1),
                                              Float.random(in: -1...1), Float.random(in: 4...12))
            chunk.physicsBody = body
            root.addChildNode(chunk)
            chunk.runAction(.sequence([.wait(duration: 1.0), .fadeOut(duration: 0.7), .removeFromParentNode()]))
        } } }

        // Burst of sparks filling the block's volume.
        if let shape = p.node.geometry {
            let sparks = SCNNode()
            sparks.simdWorldTransform = p.node.simdWorldTransform
            sparks.addParticleSystem(Visuals.shatterSparks(in: shape))
            root.addChildNode(sparks)
            sparks.runAction(.sequence([.wait(duration: 1.5), .removeFromParentNode()]))
        }
        removePane(p)
    }

    func collectCrystal(_ c: Crystal) {
        c.node.removeAllActions()
        c.node.runAction(.sequence([
            .group([.scale(to: 2.0, duration: 0.2), .fadeOut(duration: 0.2)]),
            .removeFromParentNode(),
        ]))
        crystals.removeAll { $0 === c }
        ballCount += 3
        haptic.impactOccurred(intensity: 0.6)
    }

    func playerHit(by p: Pane) {
        shatter(p, impulseDir: .zero)
        ballCount = max(0, ballCount - 10)
        heavyHaptic.impactOccurred()
        flash.alpha = 1
        UIView.animate(withDuration: 0.5) { self.flash.alpha = 0 }
        updateHUD()
        if ballCount <= 0 { gameOver() }
    }
}

// MARK: - App delegate

final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.rootViewController = GameViewController()
        w.makeKeyAndVisible()
        window = w
        UIApplication.shared.isIdleTimerDisabled = true
        return true
    }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
