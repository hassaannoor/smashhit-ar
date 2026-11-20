// Obstacle types: glass panes, spinning diamonds, crystal clusters, neon tunnel frames and bonus gems.
// Every breakable piece is a GlassPart backed by a ConvexMesh so it can be fractured on impact.

import SceneKit
import simd

final class GlassPart {
    let node: SCNNode
    let mesh: ConvexMesh
    /// Collision box in the part's local space.
    let lo: V3, hi: V3
    var lastCamLocal: V3?

    init(node: SCNNode, mesh: ConvexMesh, hitShrink: Float) {
        self.node = node
        self.mesh = mesh
        let b = mesh.bounds, c = (b.lo + b.hi) / 2, h = (b.hi - b.lo) / 2 * hitShrink
        lo = c - h
        hi = c + h
    }
}

final class Obstacle {
    enum Kind { case pane, diamond, cluster, tunnel, bonus }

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

    init(kind: Kind) { self.kind = kind }

    var points: Int {
        switch kind {
        case .pane: return 1
        case .diamond: return 2
        case .cluster, .tunnel: return 3
        case .bonus: return 0
        }
    }

    var material: SCNMaterial { kind == .bonus ? Visuals.bonusGlass : Visuals.glass }

    @discardableResult
    func addPart(_ mesh: ConvexMesh, transform: simd_float4x4 = matrix_identity_float4x4,
                 edge: Float = 0.006, hitShrink: Float = 1) -> GlassPart {
        let node = SCNNode(geometry: mesh.geometry([material]))
        node.simdTransform = transform
        node.castsShadow = false
        node.addChildNode(Visuals.edgeBars(mesh.edges, thickness: edge,
                                           material: kind == .bonus ? Visuals.bonusEdge : Visuals.neonEdge))
        root.addChildNode(node)
        let part = GlassPart(node: node, mesh: mesh, hitShrink: hitShrink)
        parts.append(part)
        return part
    }

    // MARK: Factory

    static func random(score: Int) -> Obstacle {
        let r = Float.random(in: 0...1)
        if score < 3 { return r < 0.8 ? pane() : bonus() }
        switch r {
        case ..<0.30: return pane()
        case ..<0.46: return diamond()
        case ..<0.64: return cluster()
        case ..<0.82: return tunnel()
        default: return bonus()
        }
    }

    static func pane() -> Obstacle {
        let o = Obstacle(kind: .pane)
        let w = Float.random(in: 0.35...0.8), h = Float.random(in: 0.3...0.7), d = Float.random(in: 0.05...0.14)
        let roll = simd_quatf(angle: .random(in: -0.35...0.35), axis: V3(0, 0, 1))
        o.addPart(.box(V3(w, h, d)), transform: simd_float4x4(roll))
        o.radius = max(w, h) / 2
        return o
    }

    static func diamond() -> Obstacle {
        let o = Obstacle(kind: .diamond)
        let s = Float.random(in: 0.8...1.15)
        o.addPart(.octahedron(V3(0.22, 0.32, 0.22) * s), edge: 0.008, hitShrink: 0.7)
        o.spinAxis = V3(0, 1, 0)
        o.spinRate = .random(in: 0.6...1.2) * (Bool.random() ? 1 : -1)
        o.radius = 0.32 * s
        return o
    }

    static func cluster() -> Obstacle {
        let o = Obstacle(kind: .cluster)
        let n = Int.random(in: 4...6)
        let a0 = Float.random(in: 0..<(2 * .pi))
        for i in 0..<n {
            let a = a0 + Float(i) / Float(n) * 2 * .pi + .random(in: -0.3...0.3)
            let dir = simd_normalize(V3(cos(a), sin(a), .random(in: -0.5...0.3)))
            let l = Float.random(in: 0.22...0.45), r = Float.random(in: 0.045...0.075)
            let mesh = ConvexMesh.crystal(radius: r, length: l, tip: r * .random(in: 1.4...2.2))
            var t = simd_float4x4(simd_quatf(from: V3(0, 1, 0), to: dir))
            t.columns.3 = SIMD4(dir * (l / 2 + 0.02), 1)
            o.addPart(mesh, transform: t, hitShrink: 0.85)
        }
        o.addPart(.octahedron(V3(0.08, 0.1, 0.08)), hitShrink: 0.8)
        o.spinAxis = V3(0, 0, 1)
        o.spinRate = .random(in: 0.3...0.7) * (Bool.random() ? 1 : -1)
        o.radius = 0.55
        return o
    }

    /// A square glass frame with a neon tunnel receding into it, wrapped in a glass diamond.
    /// The hole is real: throw through it and nothing breaks, or walk through it unharmed.
    static func tunnel() -> Obstacle {
        let o = Obstacle(kind: .tunnel)
        let s: Float = 0.62, b: Float = 0.06, d: Float = 0.12
        func at(_ p: V3, _ q: simd_quatf = simd_quatf(angle: 0, axis: V3(0, 0, 1))) -> simd_float4x4 {
            var t = simd_float4x4(q); t.columns.3 = SIMD4(p, 1); return t
        }
        o.addPart(.box(V3(s, b, d)), transform: at(V3(0, s / 2 - b / 2, 0)))
        o.addPart(.box(V3(s, b, d)), transform: at(V3(0, -s / 2 + b / 2, 0)))
        o.addPart(.box(V3(b, s - 2 * b, d)), transform: at(V3(-s / 2 + b / 2, 0, 0)))
        o.addPart(.box(V3(b, s - 2 * b, d)), transform: at(V3(s / 2 - b / 2, 0, 0)))

        // Outer diamond
        let r: Float = s * 0.78, len = r * sqrt(2), db: Float = 0.045
        for k in 0..<4 {
            let ang = Float(k) * .pi / 2 + .pi / 4
            let mid = V3(cos(ang), sin(ang), 0) * (r / 2 * sqrt(2))
            let q = simd_quatf(angle: ang + .pi / 2, axis: V3(0, 0, 1))
            o.addPart(.box(V3(len + db, db, 0.07)), transform: at(mid + V3(0, 0, 0.05), q), hitShrink: 0.9)
        }

        // Decorative neon tunnel receding away from the player (+Z faces away).
        for i in 1...8 {
            let sz = (s - b) * pow(0.8, Float(i)), h = sz / 2, z = 0.07 * Float(i)
            let corners = [V3(-h, -h, z), V3(h, -h, z), V3(h, h, z), V3(-h, h, z)]
            let ring = Visuals.edgeBars((0..<4).map { (corners[$0], corners[($0 + 1) % 4]) },
                                        thickness: 0.006, material: Visuals.tunnelNeon)
            ring.opacity = CGFloat(1 - Float(i) * 0.1)
            o.root.addChildNode(ring)
        }
        o.spinAxis = V3(0, 0, 1)
        o.spinRate = .random(in: 0.15...0.35) * (Bool.random() ? 1 : -1)
        o.radius = r
        return o
    }

    /// Bonus gem: worth +3 balls.
    static func bonus() -> Obstacle {
        let o = Obstacle(kind: .bonus)
        o.addPart(.octahedron(V3(0.07, 0.11, 0.07)), edge: 0.005, hitShrink: 1.3)
        o.spinAxis = V3(0, 1, 0)
        o.spinRate = 3
        o.radius = 0.11
        return o
    }
}
