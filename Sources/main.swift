// SmashAR — an ARKit glass-smashing game.
// Crystal obstacles float toward you in your room. Tap to throw metal balls and shatter them.
// Balls bounce off your real floor. Gems give +3 balls; every 8 smashes in a row raises the
// multiplier (more balls per throw). Let glass reach you and you lose 5 balls. The run moves
// continuously through stages, each with its own colours and obstacles (see Stages.swift), and
// gets harder as the score grows. Everything stays within 90 degrees of where the player faced at
// the start (see PlayArc.swift).

import UIKit
import ARKit
import SceneKit
import simd

enum Category {
    static let floor = 1
    static let ball = 2
    static let shard = 4
}

final class Ball {
    let node: SCNNode
    let shadow = Visuals.ballShadow()
    var lastPos: V3
    var born: CFTimeInterval
    init(node: SCNNode, born: CFTimeInterval) {
        shadow.isHidden = true
        self.node = node; self.lastPos = node.simdWorldPosition; self.born = born
    }
}

// MARK: - View controller

final class GameViewController: UIViewController, ARSessionDelegate, ARSCNViewDelegate, SCNPhysicsContactDelegate {
    let sceneView = ARSCNView()
    let panel = ScorePanel()
    let message = UILabel()
    let flash = UIView()
    let banner = UILabel()
    let ghostCount = UILabel()
    let gameOverView = GameOverView()
    let cracks = CrackOverlay()
    let blindSpots = BlindSpotView()
    let pauseView = PauseView()
    let pauseButton = UIButton(type: .system)
    var pausedAt: CFTimeInterval?
    let crashCost = 5
    var spawnCount = 0
    var spawnBag: [Obstacle.Kind] = []
    var nextTrackReady = false
    /// Set when a run starts.
    var playArc: PlayArc?
    var difficulty: Float { Stage.difficulty(score: score) }
    var gameOverAt: CFTimeInterval = 0
    let restartDelay = 2.0      // so frantic last taps don't skip the game-over screen
    let stageGlow = EdgeGlow(borderWidth: 0)
    let dangerGlow = EdgeGlow(borderWidth: 7)

    var stageIndex = 0
    var stageTime: Float = 0
    var stage: Stage { Stage.at(stageIndex) }
    var alert = BallAlert.none
    var alertPhase: Float = 0
    var alertPulses = 0
    var lastThrow: CFTimeInterval = 0

    var obstacles: [Obstacle] = []
    var balls: [Ball] = []

    var ballCount = 25
    var score = 0
    var streak = 0
    var multiplier = 1
    var running = false
    var trackingReady = false
    var cameraConfigured = false
    var lastTime: CFTimeInterval = 0
    var spawnTimer: Float = 0
    var displayLink: CADisplayLink?
    var liveShards = 0
    var shardLimit = 150
    var detectingPlanes = false
    let sound = SoundEngine()
    var lastContactSound: [ObjectIdentifier: CFTimeInterval] = [:]
    var tinkWindowStart: CFTimeInterval = 0
    var tinksInWindow = 0

    // Floor: lowest detected horizontal plane, or an estimate until one is found.
    var floorHeights: [UUID: Float] = [:]
    var floorAnchorIDs = Set<UUID>()          // render-thread only
    var estimatedFloorY: Float?
    var floorY: Float? { floorHeights.values.min() ?? estimatedFloorY }
    let floorGrid = SCNNode()
    let floorCollider = SCNNode()

    let ballRadius: Float = 0.035
    let spawnDistance: Float = 3.5
    let haptic = UIImpactFeedbackGenerator(style: .medium)
    let heavyHaptic = UIImpactFeedbackGenerator(style: .heavy)
    let lightHaptic = UIImpactFeedbackGenerator(style: .light)
    let softHaptic = UIImpactFeedbackGenerator(style: .soft)
    var lastTapHaptic: CFTimeInterval = 0

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        sceneView.frame = view.bounds
        sceneView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sceneView.automaticallyUpdatesLighting = true
        // Full native resolution is 3x; drawing glass and bloom at 2x is less than half the pixels
        // and hard to tell apart on a phone.
        sceneView.antialiasingMode = .multisampling2X
        sceneView.contentScaleFactor = min(UIScreen.main.scale, 2)
        sceneView.preferredFramesPerSecond = 60
        sceneView.session.delegate = self
        sceneView.delegate = self
        sceneView.scene.physicsWorld.gravity = SCNVector3(0, -6.0, 0)
        sceneView.scene.physicsWorld.contactDelegate = self
        view.addSubview(sceneView)
        setupLighting()
        setupFloor()

        for glow in [stageGlow, dangerGlow] {
            glow.frame = view.bounds
            glow.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(glow)
        }
        stageGlow.depth = 150
        dangerGlow.depth = 70
        dangerGlow.setColor(ScorePanel.danger, strength: 0.75)
        dangerGlow.alpha = 0

        blindSpots.frame = view.bounds
        blindSpots.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blindSpots.onAppear = { [weak self] in self?.lightHaptic.impactOccurred() }
        view.addSubview(blindSpots)

        flash.frame = view.bounds
        flash.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        flash.backgroundColor = UIColor.red.withAlphaComponent(0.45)
        flash.alpha = 0
        flash.isUserInteractionEnabled = false
        view.addSubview(flash)

        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)

        message.translatesAutoresizingMaskIntoConstraints = false
        message.font = .systemFont(ofSize: 24, weight: .heavy)
        message.textColor = .white
        message.textAlignment = .center
        message.numberOfLines = 0
        message.layer.shadowColor = ScorePanel.cyan.cgColor
        message.layer.shadowRadius = 10
        message.layer.shadowOpacity = 0.9
        message.layer.shadowOffset = .zero
        view.addSubview(message)

        banner.numberOfLines = 0
        banner.textAlignment = .center
        banner.alpha = 0
        ghostCount.font = .monospacedDigitSystemFont(ofSize: 150, weight: .bold)
        ghostCount.textColor = ScorePanel.danger
        ghostCount.textAlignment = .center
        ghostCount.alpha = 0
        for l in [banner, ghostCount] {
            l.translatesAutoresizingMaskIntoConstraints = false
            l.layer.shadowOffset = .zero
            l.layer.shadowOpacity = 0.9
            l.layer.shadowRadius = 14
            view.addSubview(l)
        }
        ghostCount.layer.shadowColor = ScorePanel.danger.cgColor

        gameOverView.frame = view.bounds
        gameOverView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(gameOverView)
        // On top of everything, HUD included: it is the phone's own glass that breaks.
        cracks.frame = view.bounds
        cracks.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(cracks)

        pauseButton.translatesAutoresizingMaskIntoConstraints = false
        pauseButton.setImage(UIImage(systemName: "pause.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)), for: .normal)
        pauseButton.tintColor = .white
        pauseButton.backgroundColor = UIColor(red: 0.02, green: 0.06, blue: 0.12, alpha: 0.55)
        pauseButton.layer.cornerRadius = 22
        pauseButton.layer.borderWidth = 1.5
        pauseButton.accessibilityLabel = "Pause"
        pauseButton.isHidden = true
        pauseButton.addTarget(self, action: #selector(pauseGame), for: .touchUpInside)
        view.addSubview(pauseButton)
        pauseView.frame = view.bounds
        pauseView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pauseView.onResume = { [weak self] in self?.resumeGame() }
        pauseView.onRestart = { [weak self] in self?.resumeGame(); self?.startGame() }
        pauseView.onStats = { [weak self] in
            guard let self = self else { return }
            self.sceneView.showsStatistics.toggle()
            self.pauseView.setStats(on: self.sceneView.showsStatistics)
        }
        view.addSubview(pauseView)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pauseGame), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(thermalChanged), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        applyQuality()

        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            panel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            panel.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.94),
            panel.heightAnchor.constraint(equalToConstant: 108),
            pauseButton.topAnchor.constraint(equalTo: panel.bottomAnchor, constant: -16),
            pauseButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            pauseButton.widthAnchor.constraint(equalToConstant: 44),
            pauseButton.heightAnchor.constraint(equalToConstant: 44),
            banner.topAnchor.constraint(equalTo: panel.bottomAnchor, constant: 36),
            banner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            ghostCount.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            ghostCount.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            message.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -40),
            message.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            message.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])

        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        applyStageColors(duration: 0)
        updateHUD()
        updateMusicMix()
        // Compile every stage's glass shaders now, so changing stage never drops a frame.
        let warmUp: [SCNNode] = Stage.all.flatMap { $0.palette.materials }.map {
            let g = SCNBox(width: 0.1, height: 0.1, length: 0.1, chamferRadius: 0)
            g.materials = [$0]
            return SCNNode(geometry: g)
        }
        sceneView.prepare(warmUp) { _ in }
        message.text = "Slowly move your phone around\nand point it at the floor…"
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard ARWorldTrackingConfiguration.isSupported else {
            message.text = "ARKit world tracking\nis not supported on this device."
            return
        }
        setPlaneDetection(true)

        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sceneView.session.pause()
        displayLink?.invalidate()
    }

    /// Looking for surfaces is constant work for the phone, so it stops once a run has a floor.
    /// Surfaces already found are kept.
    func setPlaneDetection(_ on: Bool) {
        guard on != detectingPlanes else { return }
        detectingPlanes = on
        let config = ARWorldTrackingConfiguration()
        config.environmentTexturing = .automatic
        config.planeDetection = on ? [.horizontal, .vertical] : []
        sceneView.session.run(config)
    }

    // MARK: Heat

    @objc func thermalChanged() { DispatchQueue.main.async { self.applyQuality() } }

    /// When the phone reports that it is getting hot, trade some detail for a steady frame rate.
    func applyQuality() {
        let state = ProcessInfo.processInfo.thermalState
        let hot = state == .serious || state == .critical
        sceneView.contentScaleFactor = min(UIScreen.main.scale, hot ? 1.5 : 2)
        sceneView.preferredFramesPerSecond = state == .critical ? 30 : 60
        shardLimit = hot ? 70 : 150
    }

    // MARK: Scene setup

    func setupLighting() {
        let root = sceneView.scene.rootNode
        let sun = SCNLight()
        sun.type = .directional
        sun.intensity = 600
        sun.castsShadow = false      // balls have their own cheap shadow, see Visuals.ballShadow
        let sunNode = SCNNode()
        sunNode.light = sun
        sunNode.eulerAngles = SCNVector3(-Float.pi / 2 + 0.3, 0.4, 0)
        root.addChildNode(sunNode)

        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.intensity = 250
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        root.addChildNode(ambientNode)
    }

    func setupFloor() {
        let root = sceneView.scene.rootNode

        let grid = SCNPlane(width: CGFloat(Visuals.floorSize), height: CGFloat(Visuals.floorSize))
        grid.materials = [Visuals.floorMaterial()]
        floorGrid.geometry = grid
        floorGrid.eulerAngles.x = -.pi / 2
        floorGrid.castsShadow = false
        floorGrid.renderingOrder = -10
        floorGrid.opacity = 0
        root.addChildNode(floorGrid)

        // Invisible slab whose top surface is the real floor. Balls, shards and splinters bounce off it.
        let slab = SCNBox(width: 60, height: 0.2, length: 60, chamferRadius: 0)
        let invisible = SCNMaterial()
        invisible.colorBufferWriteMask = []
        invisible.writesToDepthBuffer = false
        slab.materials = [invisible]
        floorCollider.geometry = slab
        floorCollider.castsShadow = false
        floorCollider.position = SCNVector3(0, -100, 0)
        let body = SCNPhysicsBody(type: .static, shape: SCNPhysicsShape(geometry: slab))
        body.categoryBitMask = Category.floor
        body.collisionBitMask = Category.ball | Category.shard
        body.restitution = 0.7
        body.friction = 0.5
        floorCollider.physicsBody = body
        root.addChildNode(floorCollider)
    }

    func applyFloor() {
        guard let y = floorY else { return }
        floorCollider.simdPosition = V3(0, y - 0.1, 0)
        floorCollider.physicsBody?.resetTransform()
        if floorGrid.opacity == 0 && !floorGrid.hasActions {
            floorGrid.runAction(.fadeOpacity(to: 1, duration: 0.6))
        }
    }

    func configureCameraIfNeeded() {
        guard !cameraConfigured, let cam = sceneView.pointOfView?.camera else { return }
        cam.wantsHDR = true
        cam.wantsExposureAdaptation = false
        cam.exposureOffset = 0
        cam.bloomIntensity = 1.1
        cam.bloomThreshold = 0.85
        cam.bloomBlurRadius = 14
        cameraConfigured = true
    }

    // MARK: ARSessionDelegate

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        DispatchQueue.main.async {
            if case .normal = camera.trackingState {
                if !self.trackingReady {
                    self.trackingReady = true
                    if !self.running { self.showTitle() }
                }
            }
        }
    }

    func showTitle() {
        guard gameOverView.isHidden else { return }
        message.text = floorHeights.isEmpty
            ? "SMASH AR\n\nPoint at the floor until\nthe glowing grid appears.\n\nThen face where you want\nto play and tap to start"
            : "SMASH AR\n\nFloor found.\n\nFace where you want to play\nand tap to start"
    }

    // MARK: Plane tracking (ARSCNViewDelegate, render thread)

    func planeWorldY(_ plane: ARPlaneAnchor) -> Float {
        (plane.transform * SIMD4<Float>(plane.center, 1)).y
    }

    func isFloor(_ plane: ARPlaneAnchor) -> Bool {
        guard plane.alignment == .horizontal else { return false }
        if ARPlaneAnchor.isClassificationSupported, case .floor = plane.classification { return true }
        guard let camY = sceneView.session.currentFrame?.camera.transform.columns.3.y else { return false }
        return planeWorldY(plane) < camY - 0.8
    }

    func renderer(_ renderer: SCNSceneRenderer, didAdd node: SCNNode, for anchor: ARAnchor) {
        guard let plane = anchor as? ARPlaneAnchor else { return }
        if isFloor(plane) {
            floorAnchorIDs.insert(plane.identifier)
            let y = planeWorldY(plane)
            DispatchQueue.main.async {
                let first = self.floorHeights.isEmpty
                self.floorHeights[plane.identifier] = y
                self.estimatedFloorY = nil
                self.applyFloor()
                if self.running { self.setPlaneDetection(false) }
                if first {
                    self.haptic.impactOccurred()
                    if self.trackingReady && !self.running { self.showTitle() }
                }
            }
            return
        }
        let geo = SCNPlane()
        geo.materials = [Visuals.gridMaterial()]
        let grid = SCNNode(geometry: geo)
        grid.name = "grid"
        grid.castsShadow = false
        layoutGrid(grid, for: plane)
        grid.opacity = 0
        grid.runAction(.sequence([
            .fadeOpacity(to: 0.8, duration: 0.5),
            .repeatForever(.sequence([.fadeOpacity(to: 0.35, duration: 1.4), .fadeOpacity(to: 0.8, duration: 1.4)])),
        ]))
        node.addChildNode(grid)
        DispatchQueue.main.async { self.lightHaptic.impactOccurred() }
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let plane = anchor as? ARPlaneAnchor else { return }
        if floorAnchorIDs.contains(plane.identifier) {
            let y = planeWorldY(plane)
            DispatchQueue.main.async {
                self.floorHeights[plane.identifier] = y
                self.applyFloor()
            }
            return
        }
        if let grid = node.childNode(withName: "grid", recursively: false) { layoutGrid(grid, for: plane) }
    }

    func renderer(_ renderer: SCNSceneRenderer, didRemove node: SCNNode, for anchor: ARAnchor) {
        guard floorAnchorIDs.remove(anchor.identifier) != nil else { return }
        DispatchQueue.main.async {
            self.floorHeights[anchor.identifier] = nil
            self.applyFloor()
        }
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
        guard trackingReady, pausedAt == nil else { return }
        if !running {
            if CACurrentMediaTime() - gameOverAt > restartDelay { startGame() }
            return
        }
        guard ballCount > 0 else { return }

        let p = g.location(in: sceneView)
        let near = sceneView.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 0))
        let far = sceneView.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 1))
        let origin = V3(near.x, near.y, near.z)
        let dir = simd_normalize(V3(far.x, far.y, far.z) - origin)

        // Multiplier throws several balls in a tight spread for the price of one.
        let side = simd_normalize(ConvexMesh.perpendicular(dir))
        let up = simd_cross(side, dir)
        for k in 0..<multiplier {
            var d = dir
            if k > 0 {
                let a = Float(k) / Float(multiplier) * 2 * .pi
                d = simd_normalize(dir + (side * cos(a) + up * sin(a)) * 0.035)
            }
            throwBall(from: origin + d * 0.15, dir: d)
        }
        sound.play("throw", at: origin + dir * 0.4, volume: 0.45, reverb: 0.05)
        ballCount -= 1
        lastThrow = CACurrentMediaTime()
        updateHUD()
        if alert != .none { showGhostCount() }
    }

    func throwBall(from pos: V3, dir: V3) {
        let sphere = SCNSphere(radius: CGFloat(ballRadius))
        sphere.segmentCount = 32
        sphere.materials = [Visuals.chrome]

        let node = SCNNode(geometry: sphere)
        node.simdWorldPosition = pos
        node.addParticleSystem(Visuals.ballTrail())
        let body = SCNPhysicsBody(type: .dynamic, shape: SCNPhysicsShape(geometry: sphere))
        body.mass = 0.3
        body.categoryBitMask = Category.ball
        body.collisionBitMask = Category.floor
        body.restitution = 0.75
        body.friction = 0.3
        body.rollingFriction = 0.02
        body.damping = 0.02
        body.continuousCollisionDetectionThreshold = CGFloat(ballRadius)
        body.contactTestBitMask = Category.floor
        body.isAffectedByGravity = true
        body.velocity = SCNVector3(dir * 9 + V3(0, 0.8, 0))
        node.physicsBody = body
        sceneView.scene.rootNode.addChildNode(node)
        let ball = Ball(node: node, born: CACurrentMediaTime())
        sceneView.scene.rootNode.addChildNode(ball.shadow)
        balls.append(ball)
    }

    // MARK: Game flow

    func startGame() {
        guard let pov = sceneView.pointOfView else { return }
        playArc = PlayArc(cameraForward: pov.simdWorldFront, cameraUp: pov.simdWorldUp)
        clearAll()
        if floorHeights.isEmpty, let cam = cameraTransform {
            estimatedFloorY = cam.columns.3.y - 1.4
            applyFloor()
        }
        if !floorHeights.isEmpty { setPlaneDetection(false) }
        ballCount = 25
        score = 0
        streak = 0
        multiplier = 1
        running = true
        pauseButton.isHidden = false
        message.text = nil
        gameOverView.hide()
        cracks.clear()
        blindSpots.clear()
        spawnCount = 0
        cracks.healsOverTime = true
        dangerGlow.layer.removeAllAnimations()
        dangerGlow.alpha = 0
        setTrackingGrids(visible: false)
        updateHUD()
        enterStage(0)
    }

    // MARK: Pause

    /// Also called when the app is interrupted: a phone call, Control Centre, switching apps.
    @objc func pauseGame() {
        guard running, pausedAt == nil else { return }
        pausedAt = CACurrentMediaTime()
        setFrozen(true)
        sound.pause()
        sceneView.preferredFramesPerSecond = 30
        UIApplication.shared.isIdleTimerDisabled = false
        pauseButton.isHidden = true
        pauseView.show(stage: stageIndex + 1, stageName: stage.name, color: stage.palette.color)
    }

    func resumeGame() {
        guard let since = pausedAt else { return }
        // Anything timed by the clock carries on as if no time had passed.
        let gap = CACurrentMediaTime() - since
        pausedAt = nil
        lastThrow += gap
        balls.forEach { $0.born += gap }
        // The player may have moved: do not count that as walking through the glass.
        for o in obstacles { o.parts.forEach { $0.lastCamLocal = nil } }
        setFrozen(false)
        sound.resume()
        applyQuality()
        UIApplication.shared.isIdleTimerDisabled = true
        pauseButton.isHidden = false
        pauseView.hide()
    }

    /// Stops physics, particles and animations in the scene. The camera picture stays live.
    private func setFrozen(_ frozen: Bool) {
        sceneView.scene.physicsWorld.speed = frozen ? 0 : 1
        sceneView.scene.rootNode.isPaused = frozen
    }

    // MARK: Stages

    func enterStage(_ index: Int) {
        stageIndex = index
        stageTime = 0
        spawnBag = []
        spawnTimer = index == 0 ? 0.8 : 2.2      // a breath between stages
        applyStageColors(duration: 1.8)
        updateHUD()
        updateMusicMix()
        nextTrackReady = false

        let color = stage.palette.color
        let text = NSMutableAttributedString(string: "STAGE \(index + 1)\n", attributes: [
            .font: UIFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: color, .kern: 4])
        text.append(NSAttributedString(string: stage.name, attributes: [
            .font: UIFont.systemFont(ofSize: 34, weight: .heavy), .foregroundColor: UIColor.white, .kern: 2]))
        if index > 0 {
            text.append(NSAttributedString(string: "\n+\(Stage.clearBonus) balls", attributes: [
                .font: UIFont.systemFont(ofSize: 20, weight: .bold), .foregroundColor: color]))
        }
        banner.attributedText = text
        banner.layer.shadowColor = color.cgColor
        banner.layer.removeAllAnimations()
        banner.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        UIView.animate(withDuration: 0.4) { self.banner.alpha = 1; self.banner.transform = .identity }
        UIView.animate(withDuration: 0.6, delay: 2.4, options: []) { self.banner.alpha = 0 }
        playAhead("stage", volume: 0.8)
    }

    func applyStageColors(duration: CFTimeInterval) {
        let color = stage.palette.color
        panel.setAccent(color)
        pauseButton.layer.borderColor = color.cgColor
        cracks.accent = color
        message.layer.shadowColor = color.cgColor
        stageGlow.setColor(color, strength: 0.26, duration: duration)
        SCNTransaction.begin()
        SCNTransaction.animationDuration = duration
        floorGrid.geometry?.firstMaterial?.multiply.contents = color
        SCNTransaction.commit()
    }

    // MARK: Running out of balls

    func updateMusicMix() {
        guard running else { sound.setMusic(["title": 1]); return }
        switch alert {
        case .none: sound.setMusic([Stage.track(stageIndex): 1])
        case .low: sound.setMusic(["danger": 0.8])
        case .critical: sound.setMusic(["danger": 1])
        }
    }

    func updateAlert(_ dt: Float) {
        let new = running ? BallAlert(balls: ballCount) : .none
        if new != alert {
            let worse = new.rawValue > alert.rawValue
            alert = new
            alertPhase = 0
            alertPulses = 0
            updateMusicMix()
            if worse {
                heavyHaptic.impactOccurred()
                playAhead("alarm", volume: 0.9)
                showGhostCount()
            }
            if new == .none {
                panel.setAlert(.none, pulse: 0)
                UIView.animate(withDuration: 0.4) { self.dangerGlow.alpha = 0 }
            }
        }
        guard alert != .none else { return }
        alertPhase += dt * alert.rate
        if alertPhase >= 1 {
            alertPhase -= 1
            alertPulses += 1
            if alert == .critical || alertPulses % 2 == 0 { playAhead("alarm", volume: alert == .critical ? 0.7 : 0.45) }
        }
        let pulse = 0.5 - 0.5 * cos(alertPhase * 2 * .pi)
        panel.setAlert(alert, pulse: pulse)
        dangerGlow.alpha = CGFloat(alert == .critical ? 0.55 + 0.45 * pulse : 0.25 + 0.4 * pulse)
    }

    /// The remaining count, briefly, right where the player is aiming.
    func showGhostCount() {
        ghostCount.text = "\(ballCount)"
        ghostCount.layer.removeAllAnimations()
        ghostCount.alpha = 0.5
        ghostCount.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        UIView.animate(withDuration: 0.7, delay: 0, options: [.curveEaseOut]) {
            self.ghostCount.alpha = 0
            self.ghostCount.transform = CGAffineTransform(scaleX: 1.25, y: 1.25)
        }
    }

    /// Interface sounds come from just in front of the player.
    func playAhead(_ name: String, volume: Float) {
        guard let cam = cameraTransform else { return }
        let p = cam * SIMD4<Float>(0, 0, -0.5, 1)
        sound.play(name, at: V3(p.x, p.y, p.z), volume: volume, reverb: 0.1)
    }

    func gameOver() {
        guard running else { return }
        running = false
        pauseButton.isHidden = true
        setPlaneDetection(true)
        gameOverAt = CACurrentMediaTime()
        cracks.healsOverTime = false
        blindSpots.clear()
        updateAlert(0)
        banner.layer.removeAllAnimations()
        banner.alpha = 0

        // The music cuts dead so the game-over sound has the stage to itself, then the calm theme returns.
        sound.setMusic([:], rate: 14)
        playAhead("gameover", volume: 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if !self.running { self.updateMusicMix() } }

        for delay in [0, 0.12, 0.24] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.heavyHaptic.impactOccurred() }
        }
        dangerGlow.layer.removeAllAnimations()
        dangerGlow.alpha = 1
        gameOverView.show(score: score, stage: stageIndex + 1, stageName: stage.name, color: stage.palette.color,
                          promptDelay: restartDelay)
        setTrackingGrids(visible: true)
    }

    func setTrackingGrids(visible: Bool) {
        sceneView.scene.rootNode.enumerateChildNodes { node, _ in
            guard node.name == "grid" else { return }
            node.isHidden = !visible
        }
    }

    func clearAll() {
        obstacles.forEach { $0.root.removeFromParentNode() }
        balls.forEach { $0.node.removeFromParentNode(); $0.shadow.removeFromParentNode() }
        obstacles.removeAll(); balls.removeAll()
    }

    func updateHUD() {
        panel.update(balls: ballCount, multiplier: multiplier, score: score, stage: stageIndex + 1)
    }

    // MARK: Spawning

    var cameraTransform: simd_float4x4? { sceneView.session.currentFrame?.camera.transform }

    func spawnObstacle() {
        guard let cam = cameraTransform, let arc = playArc, let pov = sceneView.pointOfView else { return }
        let camPos = V3(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)

        // Some obstacles start out of sight, to the left or right but always inside the play arc.
        // BlindSpotView warns of them.
        let hidden = obstacles.filter { $0.warningSide != nil }.count
        spawnCount += 1
        let blind = spawnCount > 2 && hidden < Stage.maxBlind(difficulty)
            && Float.random(in: 0...1) < Stage.blindChance(difficulty)
        if blind { spawnTimer += 0.6 }           // time to turn
        let angle = arc.spawnAngle(cameraForward: pov.simdWorldFront,
                                   offset: blind ? Float.random(in: Stage.blindOffset(difficulty)) : nil)
        let dir = arc.direction(at: angle)

        let o = nextObstacle(arc)
        var pos: V3 = camPos + dir * spawnDistance + arc.up * Float.random(in: -0.4...0.35)
        if let fy = floorY { pos.y = max(pos.y, fy + o.radius + 0.12) }
        // Aim at where the player is now, with a little scatter so some can be dodged. The scatter
        // never points backwards, so nothing drifts behind them.
        var aside = simd_cross(dir, arc.up) * Float.random(in: -0.3...0.3)
        if simd_dot(aside, arc.forward) < 0 { aside = -aside }
        var target: V3 = camPos + aside
        if !arc.tilted { target.y = max(target.y, pos.y - 0.3) }
        if o.standsOnFloor {
            pos.y = floorY ?? camPos.y - 1.4
            target.y = pos.y
        }
        o.velocity = simd_normalize(target - pos) * Stage.speed(difficulty)

        o.root.simdWorldPosition = pos + V3(0, o.pivotHeight, 0)
        // Local -Z faces the player.
        o.root.simdWorldOrientation = simd_quatf(simd_float3x3(columns: (simd_cross(arc.up, dir), arc.up, dir)))
        o.root.opacity = 0
        o.root.runAction(.fadeIn(duration: 0.5))
        sceneView.scene.rootNode.addChildNode(o.root)
        obstacles.append(o)
    }

    func nextObstacle(_ arc: PlayArc) -> Obstacle {
        if spawnBag.isEmpty { spawnBag = stage.shuffledBag() }
        var kind = spawnBag.removeLast()
        // Lying down, the arc runs overhead: nothing can stand on the floor or hang from above there.
        if arc.tilted {
            if kind == .pillars { kind = .cluster }
            if kind == .pendulum { kind = .rotor }
        }
        return Obstacle.make(kind, stage.palette)
    }

    // MARK: Game loop

    @objc func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTime == 0 ? 0 : Float(min(now - lastTime, 0.05))
        lastTime = now
        guard pausedAt == nil else { return }
        configureCameraIfNeeded()
        cracks.update(CGFloat(dt))
        guard let cam = cameraTransform else { return }
        let camPos = V3(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
        sound.setListener(cam)
        sound.updateMusic(dt)

        // The floor grid follows you, snapped to its cells so the lines stay put in the room.
        if let fy = floorY {
            let c = Visuals.gridCell
            floorGrid.simdPosition = V3((camPos.x / c).rounded() * c, fy + 0.003, (camPos.z / c).rounded() * c)
        }

        // Balls live on after the game ends so they can finish bouncing.
        balls.removeAll { b in
            let expired = now - b.born > 6 || b.node.presentation.simdWorldPosition.y < (floorY ?? -10) - 1
            if expired {
                b.shadow.removeFromParentNode()
                b.node.runAction(.sequence([.fadeOut(duration: 0.3), .removeFromParentNode()]))
            }
            return expired
        }

        updateBallShadows()

        guard running else { return }

        // The last ball still counts: the run ends only once it has had time to hit something.
        if ballCount <= 0 && now - lastThrow > 2 { gameOver(); return }
        updateAlert(dt)

        stageTime += dt
        panel.setProgress(min(stageTime / Stage.duration, 1))
        if stageTime >= Stage.duration && ballCount > 0 {
            ballCount += Stage.clearBonus
            enterStage(stageIndex + 1)
        }

        if stageTime > 15 && !nextTrackReady {
            nextTrackReady = true
            sound.prepare(Stage.track(stageIndex + 1))
        }

        spawnTimer -= dt
        if spawnTimer <= 0 {
            spawnTimer = Stage.interval(difficulty)
            spawnObstacle()
        }

        for o in obstacles { o.advance(dt) }

        // Ball vs glass
        for ball in balls {
            let pos = ball.node.presentation.simdWorldPosition
            let step = simd_distance(pos, ball.lastPos) + 0.1
            for o in obstacles where !o.broken && simd_distance(pos, o.boundWorldCenter) < o.reach + step {
                for part in o.parts {
                    let a = part.node.simdConvertPosition(ball.lastPos, from: nil)
                    let b = part.node.simdConvertPosition(pos, from: nil)
                    let r = V3(repeating: ballRadius)
                    guard let hitLocal = segmentHitsBox(a, b, lo: part.lo - r, hi: part.hi + r) else { continue }
                    let v = ball.node.physicsBody.map { V3($0.velocity) } ?? .zero
                    let dir = simd_length(v) > 0.01 ? simd_normalize(v) : simd_normalize(pos - ball.lastPos)
                    smash(o, hitPart: part, impactWorld: part.node.simdConvertPosition(hitLocal, to: nil), dir: dir)
                    awardSmash(o)
                    break
                }
            }
            ball.lastPos = pos
        }

        // Glass vs player
        for o in obstacles where !o.broken && o.kind != .bonus && simd_distance(camPos, o.boundWorldCenter) < o.reach + 0.6 {
            for part in o.parts {
                let local = part.node.simdConvertPosition(camPos, from: nil)
                defer { part.lastCamLocal = local }
                let r = V3(repeating: 0.08)
                if let last = part.lastCamLocal, segmentHitsBox(last, local, lo: part.lo - r, hi: part.hi + r) != nil {
                    playerHit(by: o, part: part, camPos: camPos)
                    break
                }
            }
        }

        // Gone once it has passed the player, so nothing lingers behind them.
        for o in obstacles where !o.broken {
            let past = simd_dot(o.center - camPos, simd_normalize(o.velocity))
            guard past > 0.25 || o.traveled > spawnDistance + 2 else { continue }
            o.broken = true
            o.root.runAction(.sequence([.fadeOut(duration: 0.3), .removeFromParentNode()]))
        }
        obstacles.removeAll { $0.broken }
        if running { updateBlindSpots(dt) }
    }

    /// Keeps each ball's shadow on the floor below it: tight and dark near the floor, wide and faint above.
    func updateBallShadows() {
        guard let fy = floorY else { return }
        for b in balls {
            let p = b.node.presentation.simdWorldPosition, h = max(0, p.y - fy - ballRadius)
            b.shadow.isHidden = h > 1.6
            guard h <= 1.6 else { continue }
            let size = ballRadius * 2 * (1.5 + h * 1.8)
            b.shadow.simdPosition = V3(p.x, fy + 0.004, p.z)
            b.shadow.simdScale = V3(size, size, 1)
            b.shadow.opacity = CGFloat(0.9 * (1 - h / 1.6))
        }
    }

    /// Works out which obstacles are heading for the player from outside the screen.
    func updateBlindSpots(_ dt: Float) {
        guard let pov = sceneView.pointOfView, let m = pov.camera?.projectionTransform, m.m11 > 0, m.m22 > 0 else { return }
        var threats: [(threat: Threat, gem: UIColor?)] = []
        for o in obstacles {
            let t = Threat.evaluate(position: pov.simdConvertPosition(o.center, from: nil),
                                    velocity: pov.simdConvertVector(o.velocity, from: nil),
                                    tanH: 1 / Float(m.m11), tanV: 1 / Float(m.m22), previous: o.warningSide)
            o.warningSide = t?.side
            if let t = t { threats.append((t, o.kind == .bonus ? o.palette.gemColor : nil)) }
        }
        blindSpots.update(threats, dt: CGFloat(dt))
    }

    // MARK: Collision helpers

    /// Segment vs axis-aligned box (slab test). Returns the entry point, or nil on a miss.
    func segmentHitsBox(_ a: V3, _ b: V3, lo: V3, hi: V3) -> V3? {
        let d = b - a
        var t0: Float = 0, t1: Float = 1
        for i in 0..<3 {
            if abs(d[i]) < 1e-7 {
                if a[i] < lo[i] || a[i] > hi[i] { return nil }
            } else {
                var ta = (lo[i] - a[i]) / d[i], tb = (hi[i] - a[i]) / d[i]
                if ta > tb { swap(&ta, &tb) }
                t0 = max(t0, ta); t1 = min(t1, tb)
                if t0 > t1 { return nil }
            }
        }
        return a + d * t0
    }

    // MARK: Smashing

    func awardSmash(_ o: Obstacle) {
        if o.kind == .bonus {
            ballCount += 3
            haptic.impactOccurred(intensity: 0.6)
            sound.play("bonus", at: o.root.simdWorldPosition, volume: 0.9, reverb: 0.35)
        } else {
            score += o.points * multiplier
            streak += 1
            if streak % 8 == 0 && multiplier < 5 {
                multiplier += 1
                panel.pulseMultiplier()
                if let cam = cameraTransform {
                    let ahead = cam * SIMD4<Float>(0, 0, -0.5, 1)
                    sound.play("multiplier", at: V3(ahead.x, ahead.y, ahead.z), volume: 0.8, pitch: 1, reverb: 0.2)
                }
            }
            haptic.impactOccurred()
        }
        updateHUD()
    }

    func smash(_ o: Obstacle, hitPart: GlassPart?, impactWorld: V3, dir: V3, whole: Bool = false) {
        // A lattice loses only the pane that was hit; everything else shatters whole.
        let breaking: [GlassPart]
        if o.breaksPiecewise, !whole, let hit = hitPart {
            breaking = [hit]
            o.parts.removeAll { $0 === hit }
        } else {
            breaking = o.parts
        }
        o.broken = whole || !o.breaksPiecewise || o.parts.isEmpty
        playShatterSound(o, at: impactWorld)
        let root = sceneView.scene.rootNode
        let budget: Float = liveShards > shardLimit ? 0.35 : (liveShards > shardLimit / 2 ? 0.65 : 1)
        for part in breaking {
            let primary = part === hitPart
            let impactLocal = simd_clamp(part.node.simdConvertPosition(impactWorld, from: nil), part.lo, part.hi)
            let dirLocal = part.node.simdConvertVector(dir, from: nil)
            let sizeFactor = simd_clamp(part.mesh.extent / 0.7, 0.4, 1.3)
            // Tiny pieces just snap in two, which keeps many-part obstacles cheap.
            let tiny = !primary && part.mesh.extent < 0.18
            let total = tiny ? 2 : max(3, Int(Float(primary ? 22 : 9) * sizeFactor * budget))
            let pieces = part.mesh.fracture(impact: impactLocal, direction: dirLocal,
                                            radial: primary ? 4 : (tiny ? 1 : 2), total: total)
            spawnShards(pieces, from: part.node, material: o.shardMaterial, edge: o.palette.shardEdge, impactWorld: impactWorld,
                        dir: dir, inherit: o.velocity)
        }

        let fx = SCNNode()
        fx.simdWorldPosition = impactWorld
        let tint = o.kind == .bonus ? o.palette.gemColor : o.palette.color
        fx.addParticleSystem(Visuals.splinterBurst(count: Int(140 * budget), colliders: [floorCollider], color: tint))
        fx.addParticleSystem(Visuals.impactSparks())
        root.addChildNode(fx)
        fx.runAction(.sequence([.wait(duration: 2.5), .removeFromParentNode()]))
        let flashNode = Visuals.impactFlash(size: 0.5, color: tint)
        flashNode.simdWorldPosition = impactWorld
        root.addChildNode(flashNode)

        breaking.forEach { $0.node.removeFromParentNode() }
        if o.broken { o.root.removeFromParentNode() } else { o.rebuildDisplay() }
    }

    func spawnShards(_ pieces: [ConvexMesh], from part: SCNNode, material: SCNMaterial, edge: SCNMaterial,
                     impactWorld: V3, dir: V3, inherit: V3) {
        let root = sceneView.scene.rootNode
        let partRotation = part.simdWorldOrientation
        for piece in pieces {
            let c = piece.centroid
            let local = piece.translated(by: -c)
            let geo = local.geometry([material])
            let node = SCNNode(geometry: geo)
            node.castsShadow = false
            node.simdWorldOrientation = partRotation
            node.simdWorldPosition = part.simdConvertPosition(c, to: nil)
            let outline = SCNNode(geometry: local.edgeLines(edge))
            outline.castsShadow = false
            node.addChildNode(outline)

            let size = local.extent
            // Slivers too small to tell apart collide as plain boxes, which is much cheaper.
            let big = size > 0.08, b = local.bounds, d = b.hi - b.lo
            let shape = big
                ? SCNPhysicsShape(geometry: geo, options: [.type: SCNPhysicsShape.ShapeType.convexHull, .collisionMargin: 0.002])
                : SCNPhysicsShape(geometry: SCNBox(width: CGFloat(d.x * 0.7), height: CGFloat(d.y * 0.7), length: CGFloat(d.z * 0.7), chamferRadius: 0))
            let body = SCNPhysicsBody(type: .dynamic, shape: shape)
            body.mass = CGFloat(max(0.01, size * 0.2))
            body.categoryBitMask = Category.shard
            body.collisionBitMask = Category.floor
            if size > 0.04 { body.contactTestBitMask = Category.floor }     // only these are heard and felt
            body.restitution = 0.3
            body.friction = 0.7
            body.rollingFriction = 0.2
            body.angularDamping = 0.15

            let wp = node.simdWorldPosition
            let away = wp - impactWorld
            let dist = simd_length(away)
            let outward = dist > 1e-4 ? away / dist : ConvexMesh.randomUnit()
            let near: Float = 1 / (1 + dist * 5)
            let push: Float = 3.2 * near * Float.random(in: 0.6...1.2)
            let spread: Float = Float.random(in: 0.5...1.8) * near + 0.25
            let lift = V3(0, Float.random(in: 0...0.8), 0)
            var v: V3 = dir * push
            v += outward * spread
            v += lift + inherit
            body.velocity = SCNVector3(v)
            let spin = ConvexMesh.randomUnit()
            let spinSpeed: Float = Float.random(in: 3...14) / (1 + size * 4)
            body.angularVelocity = SCNVector4(spin.x, spin.y, spin.z, spinSpeed)
            node.physicsBody = body

            root.addChildNode(node)
            liveShards += 1
            node.runAction(.sequence([
                .wait(duration: .random(in: 2.2...3.4)),
                .fadeOut(duration: 0.6),
                .removeFromParentNode(),
            ])) { [weak self] in
                DispatchQueue.main.async { self?.liveShards -= 1 }
            }
        }
    }

    // MARK: Sound

    func playShatterSound(_ o: Obstacle, at p: V3) {
        switch o.kind {
        case .bonus:
            sound.play("tink", at: p, volume: 1, pitch: 1.25)
        case .pane, .lattice:
            sound.play("shatter", at: p, volume: 0.9, pitch: 1.05)
        case .diamond, .pendulum:
            sound.play("shatter", at: p, volume: 1, pitch: 0.92)
        case .cluster, .tunnel, .rotor, .pillars, .orbit, .satellite, .star, .snowflake, .gyro:
            // Big obstacles: two overlapping breaks for a fuller, longer crash.
            sound.play("shatter", at: p, volume: 1, pitch: 0.9)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) {
                self.sound.play("shatter", at: p + V3(0.15, 0, 0), volume: 0.75, pitch: 1.1)
            }
        }
    }

    // Physics thread: balls and shards hitting the floor.
    func physicsWorld(_ world: SCNPhysicsWorld, didBegin contact: SCNPhysicsContact) {
        let other = contact.nodeA === floorCollider ? contact.nodeB : contact.nodeA
        guard let cat = other.physicsBody?.categoryBitMask else { return }
        let impulse = Float(contact.collisionImpulse)
        let p = V3(contact.contactPoint)
        let size: Float = {
            let (lo, hi) = other.boundingBox
            return simd_distance(V3(lo), V3(hi))
        }()
        DispatchQueue.main.async { self.contactSound(node: other, category: cat, impulse: impulse, at: p, size: size) }
    }

    func contactSound(node: SCNNode, category: Int, impulse: Float, at p: V3, size: Float) {
        let now = CACurrentMediaTime()
        let id = ObjectIdentifier(node)
        if let last = lastContactSound[id], now - last < 0.07 { return }
        if category == Category.ball {
            guard impulse > 0.06 else { return }
            lastContactSound[id] = now
            sound.play("bounce", at: p, volume: min(1, 0.15 + impulse / 1.6), pitch: 1, reverb: 0.2)
            tapHaptic(min(1, 0.25 + impulse / 2), at: p, now: now)
        } else if category == Category.shard {
            guard impulse > 0.004 else { return }
            if now - tinkWindowStart > 0.1 { tinkWindowStart = now; tinksInWindow = 0 }
            guard tinksInWindow < 6 else { return }
            tinksInWindow += 1
            lastContactSound[id] = now
            let pitch = simd_clamp(1.35 - size * 1.6, 0.7, 1.45)   // small shards ring higher
            sound.play("tink", at: p, volume: min(1, 0.1 + impulse / 0.2) * 0.75, pitch: pitch,
                       reverb: 0.2, essential: false)
            tapHaptic(min(0.5, 0.12 + impulse / 0.4), at: p, now: now)
        }
        if lastContactSound.count > 400 {
            lastContactSound = lastContactSound.filter { now - $0.value < 1 }
        }
    }

    /// A soft tap in time with a bounce or clink, fainter further away. Spaced out so a shower of
    /// shards feels like a patter rather than a buzz.
    func tapHaptic(_ strength: Float, at p: V3, now: CFTimeInterval) {
        guard now - lastTapHaptic > 0.09, let cam = cameraTransform else { return }
        let d = simd_distance(p, V3(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z))
        let felt = strength / max(1, d * 0.5)
        guard felt > 0.08 else { return }
        lastTapHaptic = now
        softHaptic.impactOccurred(intensity: CGFloat(felt))
    }

    /// Cracks the screen on the side the glass came in from, harder for bigger and faster pieces.
    func crackScreen(_ o: Obstacle, part: GlassPart, partCenter: V3) {
        guard let pov = sceneView.pointOfView else { return }
        let extent = part.mesh.extent, speed = simd_length(o.velocity)
        let offset = pov.simdConvertPosition(partCenter, from: nil) / (extent / 2 + 0.08)
        let from = speed > 1e-4 ? -pov.simdConvertVector(o.velocity / speed, from: nil) : .zero
        func along(_ off: Float, _ dir: Float) -> CGFloat {
            CGFloat(simd_clamp(simd_clamp(off, -1, 1) * 0.3 + dir * 0.35 + .random(in: -0.07...0.07), -0.46, 0.46))
        }
        let p = CGPoint(x: view.bounds.width * (0.5 + along(offset.x, from.x)),
                        y: view.bounds.height * (0.5 - along(offset.y, from.y)))
        cracks.strike(at: p, energy: CGFloat(simd_clamp(0.5 + extent * 0.45 + speed * 0.35, 0.7, 1.5)))
    }

    func playerHit(by o: Obstacle, part: GlassPart, camPos: V3) {
        let center = part.node.simdConvertPosition((part.lo + part.hi) / 2, to: nil)
        let toward = simd_length(o.velocity) > 1e-4 ? simd_normalize(o.velocity) : .zero
        crackScreen(o, part: part, partCenter: center)
        smash(o, hitPart: part, impactWorld: center, dir: toward, whole: true)
        sound.play("crash", at: camPos + V3(0, -0.1, 0), volume: 1, reverb: 0.3)
        ballCount = max(0, ballCount - crashCost)
        streak = 0
        multiplier = 1
        heavyHaptic.impactOccurred()
        flash.alpha = 1
        UIView.animate(withDuration: 0.5) { self.flash.alpha = 0 }
        panel.damage()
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
