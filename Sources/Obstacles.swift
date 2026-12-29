// Obstacle types: satellites, stars, snowflakes, gyroscopes, panes, diamonds, crystal clusters, tunnel frames, rotors, pillars, pendulums,
// orbits, lattices and bonus gems. Which ones appear depends on the stage (see Stages.swift).
// Every breakable piece is a GlassPart backed by a ConvexMesh so it can be fractured on impact.
// Parts carry no geometry of their own: the whole obstacle is drawn as two merged meshes, one for
// the glass and one for its glowing lines.

import SceneKit
import simd

final class GlassPart {
    let node: SCNNode
    let mesh: ConvexMesh
    /// Collision box in the part's local space.
    let lo: V3, hi: V3
    let edge: Float
    var lastCamLocal: V3?

    init(node: SCNNode, mesh: ConvexMesh, edge: Float, hitShrink: Float) {
        self.edge = edge
        self.node = node
        self.mesh = mesh
        let b = mesh.bounds, c = (b.lo + b.hi) / 2, h = (b.hi - b.lo) / 2 * hitShrink
        lo = c - h
        hi = c + h
    }
}

final class Obstacle {
    enum Kind {
        case satellite, star, snowflake, gyro
        case pane, diamond, cluster, tunnel, rotor, pillars, pendulum, orbit, lattice, bonus
    }

    let kind: Kind
    let root = SCNNode()
    var parts: [GlassPart] = []
    var velocity = V3.zero
    var spinAxis = V3(0, 1, 0)
    var spinRate: Float = 0
    var traveled: Float = 0
    var broken = false
    /// Rough radius, used to keep obstacles above the floor.
    var radius: Float = 0.3
    let palette: Palette

    private let glassNode = SCNNode(), barNode = SCNNode()
    /// Glowing lines that belong to no part: rings, struts, cables.
    private var lines: [(a: V3, b: V3, thickness: Float)] = []
    /// A sphere round every part, in local space, to rule out most collision tests cheaply.
    private var boundCenter = V3.zero
    private(set) var reach: Float = 0
    var boundWorldCenter: V3 { root.simdConvertPosition(boundCenter, to: nil) }

    /// Stands on the floor and slides along it instead of floating.
    var standsOnFloor = false
    /// Pendulums: the root is a pivot this far above the obstacle's centre, and swings.
    var pivotHeight: Float = 0
    var swingAmplitude: Float = 0
    var swingRate: Float = 0
    var swingPhase: Float = 0
    /// Only the part that was hit breaks; the rest keeps coming.
    var breaksPiecewise = false
    /// Which screen edge is warning about this obstacle, while it is out of sight.
    var warningSide: Threat.Side?

    /// Roughly the middle of the obstacle, in world space.
    var center: V3 { root.simdWorldPosition + V3(0, standsOnFloor ? 0.8 : -pivotHeight, 0) }

    init(kind: Kind, palette: Palette) { self.kind = kind; self.palette = palette }

    /// Moves, spins and swings the obstacle by one time step.
    func advance(_ dt: Float) {
        root.simdWorldPosition += velocity * dt
        traveled += simd_length(velocity) * dt
        if spinRate != 0 { root.simdLocalRotate(by: simd_quatf(angle: spinRate * dt, axis: spinAxis)) }
        if swingAmplitude != 0 {
            let before = swingAmplitude * sin(swingPhase)
            swingPhase += swingRate * dt
            let after = swingAmplitude * sin(swingPhase)
            root.simdLocalRotate(by: simd_quatf(angle: after - before, axis: V3(0, 0, 1)))
        }
    }

    var points: Int {
        switch kind {
        case .pane, .lattice: return 1       // lattice: per pane broken
        case .diamond, .pillars, .satellite, .star, .snowflake, .gyro: return 2
        case .cluster, .tunnel, .rotor, .pendulum, .orbit: return 3
        case .bonus: return 0
        }
    }

    var material: SCNMaterial { kind == .bonus ? palette.gemGlass : palette.glass }
    var shardMaterial: SCNMaterial { kind == .bonus ? palette.gemGlass : palette.shardGlass }
    var edgeMaterial: SCNMaterial { kind == .bonus ? palette.gemEdge : palette.edge }

    @discardableResult
    func addPart(_ mesh: ConvexMesh, transform: simd_float4x4 = matrix_identity_float4x4,
                 edge: Float = 0.006, hitShrink: Float = 1) -> GlassPart {
        let node = SCNNode()
        node.simdTransform = transform
        root.addChildNode(node)
        let part = GlassPart(node: node, mesh: mesh, edge: edge, hitShrink: hitShrink)
        parts.append(part)
        return part
    }

    private func addLines(_ edges: [(V3, V3)], thickness: Float) {
        lines += edges.map { ($0.0, $0.1, thickness) }
    }

    /// Rebuilds the merged meshes from the parts that are left.
    func rebuildDisplay() {
        guard !parts.isEmpty else { return }
        glassNode.geometry = ConvexMesh.geometry(parts.map { ($0.mesh, $0.node.simdTransform) }, [material])
        var bars = lines
        for p in parts {
            let t = p.node.simdTransform
            func world(_ v: V3) -> V3 { let q = t * SIMD4(v, 1); return V3(q.x, q.y, q.z) }
            bars += p.mesh.edges.map { (world($0.0), world($0.1), p.edge) }
        }
        barNode.geometry = Visuals.barGeometry(bars, material: edgeMaterial)
    }

    private func finish() {
        for n in [glassNode, barNode] { n.castsShadow = false; root.addChildNode(n) }
        rebuildDisplay()
        boundCenter = parts.reduce(V3.zero) { $0 + $1.node.simdPosition } / Float(parts.count)
        reach = parts.map { simd_distance($0.node.simdPosition, boundCenter) + $0.mesh.extent }.max() ?? 0
    }

    // MARK: Factory

    static func make(_ kind: Kind, _ palette: Palette) -> Obstacle {
        let o = Obstacle(kind: kind, palette: palette)
        switch kind {
        case .satellite: o.buildSatellite()
        case .star: o.buildStar()
        case .snowflake: o.buildSnowflake()
        case .gyro: o.buildGyro()
        case .pane: o.buildPane()
        case .diamond: o.buildDiamond()
        case .cluster: o.buildCluster()
        case .tunnel: o.buildTunnel()
        case .rotor: o.buildRotor()
        case .pillars: o.buildPillars()
        case .pendulum: o.buildPendulum()
        case .orbit: o.buildOrbit()
        case .lattice: o.buildLattice()
        case .bonus: o.buildBonus()
        }
        o.finish()
        return o
    }

    private static func at(_ p: V3, _ q: simd_quatf = simd_quatf(angle: 0, axis: V3(0, 0, 1))) -> simd_float4x4 {
        var t = simd_float4x4(q)
        t.columns.3 = SIMD4(p, 1)
        return t
    }

    private static func roll(_ a: Float) -> simd_quatf { simd_quatf(angle: a, axis: V3(0, 0, 1)) }

    /// A crystal satellite: a pointed body, wings of hexagonal mirrors and an antenna, slowly rolling.
    private func buildSatellite() {
        addPart(.crystal(radius: 0.085, length: 0.2, tip: 0.11, baseTip: 0.07), hitShrink: 0.95)
        let r: Float = 0.105
        let hex = (0..<6).map { i -> SIMD2<Float> in
            let a = Float(i) / 6 * 2 * .pi
            return SIMD2(cos(a), sin(a)) * r
        }
        // Honeycomb: each wing is one mirror by the body and two beyond it.
        let dx = r * 1.56, dy = r * 0.9
        for side: Float in [-1, 1] {
            let x0 = side * 0.215
            for p in [V3(x0, 0, 0), V3(x0 + side * dx, dy, 0), V3(x0 + side * dx, -dy, 0)] {
                let tilt = simd_quatf(angle: side * 0.3, axis: V3(0, 1, 0))
                addPart(.plate(hex, depth: 0.035), transform: Obstacle.at(p + V3(0, 0, -abs(p.x) * 0.25), tilt), edge: 0.005)
            }
        }
        // Antenna and struts are only light; they do not collide.
        let mast = V3(0, 0.32, 0)
        addLines([(V3(0, 0.2, 0), mast), (mast, V3(-0.05, 0.37, 0)), (mast, V3(0.05, 0.37, 0)),
                                            (V3(-0.12, 0, 0), V3(0.12, 0, 0))], thickness: 0.005)
        spinAxis = simd_normalize(V3(0.12, 0.2, 1))
        spinRate = .random(in: 0.35...0.6) * (Bool.random() ? 1 : -1)
        radius = 0.45
    }

    /// A faceted star, turning like a wheel.
    private func buildStar() {
        let n = Bool.random() ? 5 : 6, s = Float.random(in: 0.36...0.46)
        let half = Float.pi / Float(n)
        for k in 0..<n {
            addPart(.starPoint(length: s, inner: s * 0.45, half: half, depth: 0.17),
                    transform: Obstacle.at(.zero, Obstacle.roll(Float(k) * 2 * half)), edge: 0.007, hitShrink: 0.85)
        }
        spinAxis = V3(0, 0, 1)
        spinRate = .random(in: 0.7...1.2) * (Bool.random() ? 1 : -1)
        radius = s
    }

    /// A giant ice crystal: six blades, each with a pair of barbs, around a hexagonal heart.
    private func buildSnowflake() {
        let l = Float.random(in: 0.34...0.42)
        let blade: [SIMD2<Float>] = [SIMD2(0, l / 2), SIMD2(-0.034, l * 0.2), SIMD2(-0.02, -l / 2), SIMD2(0.02, -l / 2), SIMD2(0.034, l * 0.2)]
        let b = l * 0.4
        let barb: [SIMD2<Float>] = [SIMD2(0, b / 2), SIMD2(-0.022, 0), SIMD2(0, -b / 2), SIMD2(0.022, 0)]
        for k in 0..<6 {
            let a = Float(k) / 6 * 2 * .pi, q = Obstacle.roll(a)
            addPart(.plate(blade, depth: 0.05), transform: Obstacle.at(q.act(V3(0, 0.07 + l / 2, 0)), q), edge: 0.005)
            for side: Float in [-1, 1] {
                let lean = Obstacle.roll(a + side * .pi / 3)
                let foot = q.act(V3(0, 0.07 + l * 0.5, 0))
                addPart(.plate(barb, depth: 0.035), transform: Obstacle.at(foot + lean.act(V3(0, b / 2 + 0.02, 0)), lean), edge: 0.004)
            }
        }
        let heart = (0..<6).map { i -> SIMD2<Float> in
            let a = Float(i) / 6 * 2 * .pi
            return SIMD2(cos(a), sin(a)) * 0.085
        }
        addPart(.plate(heart, depth: 0.1, bevel: 0.55))
        spinAxis = simd_normalize(V3(0, 0.12, 1))
        spinRate = .random(in: 0.35...0.7) * (Bool.random() ? 1 : -1)
        radius = l + 0.07
    }

    /// A glass ring turning about a crystal at its centre. The gap between them is real.
    private func buildGyro() {
        let n = 10, r: Float = 0.35, w: Float = 0.085
        let half = Float.pi / Float(n)
        let y0 = (r - w / 2) * cos(half), y1 = (r + w / 2) * cos(half), mid = (y0 + y1) / 2
        let x0 = (r - w / 2) * sin(half) * 0.95, x1 = (r + w / 2) * sin(half) * 0.95
        let segment: [SIMD2<Float>] = [SIMD2(-x0, y0 - mid), SIMD2(x0, y0 - mid), SIMD2(x1, y1 - mid), SIMD2(-x1, y1 - mid)]
        for k in 0..<n {
            let q = Obstacle.roll(Float(k) * 2 * half)
            addPart(.plate(segment, depth: 0.09), transform: Obstacle.at(q.act(V3(0, mid, 0)), q), edge: 0.005)
        }
        addPart(.octahedron(V3(0.12, 0.19, 0.12)), edge: 0.007, hitShrink: 0.8)
        // A thin ring of light crossing the glass one.
        let ring = (0..<40).map { k -> V3 in
            let a = Float(k) / 40 * 2 * .pi
            return V3(0, cos(a), sin(a)) * (r - w)
        }
        addLines((0..<40).map { (ring[$0], ring[($0 + 1) % 40]) }, thickness: 0.004)
        spinAxis = simd_normalize(V3(0.35, 1, 0))
        spinRate = .random(in: 0.8...1.3) * (Bool.random() ? 1 : -1)
        radius = r + w / 2
    }

    /// A gem-cut glass pane with a star etched into it: hexagon, octagon, shield or pointed arch.
    private func buildPane() {
        func ring(_ n: Int, _ w: Float, _ h: Float) -> [SIMD2<Float>] {
            (0..<n).map { i in
                let a = (Float(i) + 0.5) / Float(n) * 2 * .pi
                return SIMD2(cos(a) * w, sin(a) * h)
            }
        }
        let s = Float.random(in: 0.9...1.2)
        let shapes: [[SIMD2<Float>]] = [
            ring(6, 0.34, 0.34),
            ring(8, 0.27, 0.38),
            [SIMD2(0, -0.4), SIMD2(0.24, -0.14), SIMD2(0.28, 0.24), SIMD2(0, 0.32), SIMD2(-0.28, 0.24), SIMD2(-0.24, -0.14)],
            [SIMD2(-0.24, -0.34), SIMD2(0.24, -0.34), SIMD2(0.24, 0.08), SIMD2(0.14, 0.27), SIMD2(0, 0.38), SIMD2(-0.14, 0.27), SIMD2(-0.24, 0.08)],
        ]
        let outline = shapes.randomElement()!.map { $0 * s }
        let depth = Float.random(in: 0.07...0.11), n = outline.count
        let tilt = Obstacle.roll(.random(in: -0.25...0.25))
        addPart(.plate(outline, depth: depth, bevel: 0.82), transform: simd_float4x4(tilt), edge: 0.007, hitShrink: 0.92)
        // The etching: a star inside the rim, joined to its corners.
        var etching: [(V3, V3)] = []
        for i in 0..<n {
            let a = outline[i], b = outline[(i + 1) % n], z = -depth / 2
            let corner = V3(a.x * 0.82, a.y * 0.82, z), next = V3(b.x * 0.82, b.y * 0.82, z)
            let m = (a + b) / 2 * 0.36
            etching += [(corner, V3(m.x, m.y, z)), (V3(m.x, m.y, z), next)]
        }
        addLines(etching.map { (tilt.act($0.0), tilt.act($0.1)) }, thickness: 0.004)
        spinAxis = V3(0, 0, 1)
        spinRate = .random(in: 0.15...0.35) * (Bool.random() ? 1 : -1)
        radius = 0.4 * s
    }

    private func buildDiamond() {
        let s = Float.random(in: 0.8...1.15)
        addPart(.octahedron(V3(0.22, 0.32, 0.22) * s), edge: 0.008, hitShrink: 0.7)
        spinAxis = V3(0, 1, 0)
        spinRate = .random(in: 0.6...1.2) * (Bool.random() ? 1 : -1)
        radius = 0.32 * s
    }

    private func buildCluster() {
        let n = Int.random(in: 4...6)
        let a0 = Float.random(in: 0..<(2 * .pi))
        for i in 0..<n {
            let a = a0 + Float(i) / Float(n) * 2 * .pi + .random(in: -0.3...0.3)
            let dir = simd_normalize(V3(cos(a), sin(a), .random(in: -0.5...0.3)))
            let l = Float.random(in: 0.22...0.45), r = Float.random(in: 0.045...0.075)
            let mesh = ConvexMesh.crystal(radius: r, length: l, tip: r * .random(in: 1.4...2.2))
            var t = simd_float4x4(simd_quatf(from: V3(0, 1, 0), to: dir))
            t.columns.3 = SIMD4(dir * (l / 2 + 0.02), 1)
            addPart(mesh, transform: t, hitShrink: 0.85)
        }
        addPart(.octahedron(V3(0.08, 0.1, 0.08)), hitShrink: 0.8)
        spinAxis = V3(0, 0, 1)
        spinRate = .random(in: 0.3...0.7) * (Bool.random() ? 1 : -1)
        radius = 0.55
    }

    /// A square glass frame with a neon tunnel receding into it, wrapped in a glass diamond.
    /// The hole is real: throw through it and nothing breaks, or walk through it unharmed.
    private func buildTunnel() {
        let s: Float = 0.62, b: Float = 0.06, d: Float = 0.12
        addPart(.box(V3(s, b, d)), transform: Obstacle.at(V3(0, s / 2 - b / 2, 0)))
        addPart(.box(V3(s, b, d)), transform: Obstacle.at(V3(0, -s / 2 + b / 2, 0)))
        addPart(.box(V3(b, s - 2 * b, d)), transform: Obstacle.at(V3(-s / 2 + b / 2, 0, 0)))
        addPart(.box(V3(b, s - 2 * b, d)), transform: Obstacle.at(V3(s / 2 - b / 2, 0, 0)))

        // Outer diamond
        let r: Float = s * 0.78, len = r * sqrt(2), db: Float = 0.045
        for k in 0..<4 {
            let ang = Float(k) * .pi / 2 + .pi / 4
            let mid = V3(cos(ang), sin(ang), 0) * (r / 2 * sqrt(2))
            let q = simd_quatf(angle: ang + .pi / 2, axis: V3(0, 0, 1))
            addPart(.box(V3(len + db, db, 0.07)), transform: Obstacle.at(mid + V3(0, 0, 0.05), q), hitShrink: 0.9)
        }

        // Decorative neon tunnel receding away from the player (+Z faces away).
        for i in 1...8 {
            let sz = (s - b) * pow(0.8, Float(i)), h = sz / 2, z = 0.07 * Float(i)
            let corners = [V3(-h, -h, z), V3(h, -h, z), V3(h, h, z), V3(-h, h, z)]
            addLines((0..<4).map { (corners[$0], corners[($0 + 1) % 4]) }, thickness: 0.006 * (1 - Float(i) * 0.09))
        }
        spinAxis = V3(0, 0, 1)
        spinRate = .random(in: 0.15...0.35) * (Bool.random() ? 1 : -1)
        radius = r
    }

    /// A slow propeller: long crystal blades sweeping round a core. Throw between the blades to miss.
    private func buildRotor() {
        let blades = Int.random(in: 3...4), l: Float = 0.42
        for k in 0..<blades {
            let a = Float(k) / Float(blades) * 2 * .pi
            let dir = V3(cos(a), sin(a), 0)
            let q = simd_quatf(angle: a, axis: V3(0, 0, 1)) * simd_quatf(angle: 0.5, axis: V3(1, 0, 0))
            addPart(.box(V3(l, 0.11, 0.035)), transform: Obstacle.at(dir * (l / 2 + 0.07), q))
        }
        addPart(.octahedron(V3(0.09, 0.09, 0.12)), hitShrink: 0.8)
        spinAxis = V3(0, 0, 1)
        spinRate = .random(in: 1.0...1.7) * (Bool.random() ? 1 : -1)
        radius = l + 0.08
    }

    /// Crystals growing out of your floor, tall enough to meet you, with gaps to slip through.
    private func buildPillars() {
        let n = Int.random(in: 2...3), gap: Float = 0.5
        for k in 0..<n {
            let h = Float.random(in: 0.9...1.6), r = Float.random(in: 0.07...0.1), tip = r * 2
            let x = (Float(k) - Float(n - 1) / 2) * gap
            // Local y = 0 is the floor.
            addPart(.crystal(radius: r, length: h, tip: tip),
                    transform: Obstacle.at(V3(x, h / 2, .random(in: -0.15...0.15))), hitShrink: 0.95)
        }
        standsOnFloor = true
        radius = 0
    }

    /// A heavy glass blade swinging from a pivot above.
    private func buildPendulum() {
        pivotHeight = 1.1
        let w: Float = 0.5, h: Float = 0.34
        addPart(.box(V3(w, h, 0.08)), transform: Obstacle.at(V3(0, -pivotHeight, 0)), edge: 0.008)
        addPart(.octahedron(V3(0.1, 0.12, 0.1)), transform: Obstacle.at(V3(0, -pivotHeight - h / 2 - 0.1, 0)), hitShrink: 0.8)
        // The cable is only light; it does not collide.
        addLines([(V3(0, 0, 0), V3(0, -pivotHeight + h / 2, 0))], thickness: 0.006)
        swingAmplitude = 0.6
        swingRate = .random(in: 1.6...2.2)
        radius = h / 2 + 0.22
    }

    /// A planet with crystal moons circling it on a tilted ring.
    private func buildOrbit() {
        addPart(.octahedron(V3(0.13, 0.16, 0.13)), edge: 0.007, hitShrink: 0.75)
        let moons = Int.random(in: 4...6), r: Float = 0.36
        var ring: [V3] = []
        for k in 0..<48 {
            let a = Float(k) / 48 * 2 * .pi
            ring.append(V3(cos(a) * r, sin(a) * 0.12, sin(a) * r))
        }
        addLines((0..<48).map { (ring[$0], ring[($0 + 1) % 48]) }, thickness: 0.003)
        for k in 0..<moons {
            let p = ring[k * 48 / moons]
            let s = Float.random(in: 0.045...0.075)
            addPart(.octahedron(V3(s, s * 1.4, s)), transform: Obstacle.at(p), edge: 0.004)
        }
        spinAxis = simd_normalize(V3(0, r, -0.12))   // the ring's own normal, so it turns in place
        spinRate = .random(in: 1.0...1.6) * (Bool.random() ? 1 : -1)
        radius = 0.42
    }

    /// A wall of small panes. Each one breaks on its own, so you punch your own hole through it.
    private func buildLattice() {
        let cols = 4, rows = 3, cell: Float = 0.24, size: Float = 0.21
        for i in 0..<cols { for j in 0..<rows {
            let x = (Float(i) - Float(cols - 1) / 2) * cell, y = (Float(j) - Float(rows - 1) / 2) * cell
            addPart(.box(V3(size, size, 0.05)), transform: Obstacle.at(V3(x, y, 0)), edge: 0.004)
        } }
        breaksPiecewise = true
        radius = cell * Float(rows) / 2
    }

    /// Bonus gem: worth +3 balls.
    private func buildBonus() {
                addPart(.octahedron(V3(0.07, 0.11, 0.07)), edge: 0.005, hitShrink: 1.3)
        spinAxis = V3(0, 1, 0)
        spinRate = 3
        radius = 0.11
    }
}
