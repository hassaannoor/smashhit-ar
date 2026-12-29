// Convex polyhedra that can be sliced by planes — used both to draw the crystal
// obstacles and to fracture them into realistic, irregular glass shards.

import SceneKit
import simd

typealias V3 = SIMD3<Float>

struct ConvexMesh {
    /// Each face is a planar convex polygon. Winding is fixed up when building geometry.
    var faces: [[V3]]

    var centroid: V3 {
        var s = V3.zero, n: Float = 0
        for f in faces { for v in f { s += v; n += 1 } }
        return n > 0 ? s / n : .zero
    }

    var bounds: (lo: V3, hi: V3) {
        var lo = V3(repeating: .greatestFiniteMagnitude), hi = -lo
        for f in faces { for v in f { lo = simd_min(lo, v); hi = simd_max(hi, v) } }
        return (lo, hi)
    }

    /// Diagonal of the bounding box — a cheap size measure.
    var extent: Float { let b = bounds; return simd_length(b.hi - b.lo) }

    func translated(by t: V3) -> ConvexMesh { ConvexMesh(faces: faces.map { $0.map { $0 + t } }) }

    // MARK: Shapes

    static func box(_ size: V3) -> ConvexMesh {
        let h = size / 2
        func v(_ x: Float, _ y: Float, _ z: Float) -> V3 { V3(x * h.x, y * h.y, z * h.z) }
        return ConvexMesh(faces: [
            [v(-1, -1, 1), v(1, -1, 1), v(1, 1, 1), v(-1, 1, 1)],
            [v(1, -1, -1), v(-1, -1, -1), v(-1, 1, -1), v(1, 1, -1)],
            [v(1, -1, 1), v(1, -1, -1), v(1, 1, -1), v(1, 1, 1)],
            [v(-1, -1, -1), v(-1, -1, 1), v(-1, 1, 1), v(-1, 1, -1)],
            [v(-1, 1, 1), v(1, 1, 1), v(1, 1, -1), v(-1, 1, -1)],
            [v(-1, -1, -1), v(1, -1, -1), v(1, -1, 1), v(-1, -1, 1)],
        ])
    }

    static func octahedron(_ r: V3) -> ConvexMesh {
        let ring = [V3(r.x, 0, 0), V3(0, 0, r.z), V3(-r.x, 0, 0), V3(0, 0, -r.z)]
        var faces: [[V3]] = []
        for apex in [V3(0, r.y, 0), V3(0, -r.y, 0)] {
            for i in 0..<4 { faces.append([apex, ring[i], ring[(i + 1) % 4]]) }
        }
        return ConvexMesh(faces: faces)
    }

    /// A gem-cut plate: any convex outline (around the origin, in XY) with bevelled front and back.
    static func plate(_ outline: [SIMD2<Float>], depth: Float, bevel: Float = 0.78) -> ConvexMesh {
        let rim = outline.map { V3($0.x, $0.y, 0) }
        let front = outline.map { V3($0.x * bevel, $0.y * bevel, -depth / 2) }
        let back = outline.map { V3($0.x * bevel, $0.y * bevel, depth / 2) }
        var faces = [front, Array(back.reversed())]
        for i in outline.indices {
            let j = (i + 1) % outline.count
            faces.append([rim[i], rim[j], front[j], front[i]])
            faces.append([rim[j], rim[i], back[i], back[j]])
        }
        return ConvexMesh(faces: faces)
    }

    /// One point of a faceted star, from the star's centre to a tip along +Y. `half` is half the
    /// angle it fills, `inner` the distance to the notches, `depth` the thickness at the centre.
    static func starPoint(length: Float, inner: Float, half: Float, depth: Float) -> ConvexMesh {
        let f = V3(0, 0, -depth / 2), b = V3(0, 0, depth / 2), tip = V3(0, length, 0)
        let l = V3(-sin(half) * inner, cos(half) * inner, 0), r = V3(sin(half) * inner, cos(half) * inner, 0)
        return ConvexMesh(faces: [[f, l, tip], [f, tip, r], [b, tip, l], [b, r, tip], [f, b, l], [f, r, b]])
    }

    /// A natural-looking crystal: a slightly irregular, tapered prism along +Y with a pointed tip.
    static func crystal(radius r: Float, length l: Float, tip: Float, baseTip: Float = 0, sides: Int = 6) -> ConvexMesh {
        let a0 = Float.random(in: 0..<(2 * .pi))
        let ring: [SIMD2<Float>] = (0..<sides).map { i in
            let a = a0 + Float(i) / Float(sides) * 2 * .pi
            let rr = r * Float.random(in: 0.92...1.08)
            return SIMD2(cos(a) * rr, sin(a) * rr)
        }
        let y0 = -l / 2, y1 = l / 2, taper: Float = 0.88
        let bottom = ring.map { V3($0.x, y0, $0.y) }
        let top = ring.map { V3($0.x * taper, y1, $0.y * taper) }
        let apex = V3(0, y1 + tip, 0)
        var faces: [[V3]] = []
        for i in 0..<sides {
            let j = (i + 1) % sides
            faces.append([bottom[i], bottom[j], top[j], top[i]])
            faces.append([top[i], top[j], apex])
        }
        if baseTip > 0.001 {
            let base = V3(0, y0 - baseTip, 0)
            for i in 0..<sides { faces.append([bottom[(i + 1) % sides], bottom[i], base]) }
        } else {
            faces.append(bottom.reversed())
        }
        return ConvexMesh(faces: faces)
    }

    // MARK: Slicing

    /// Splits the mesh by a plane. Returns (negative side, positive side), or nil if the plane misses.
    func split(point p: V3, normal n: V3) -> (ConvexMesh, ConvexMesh)? {
        let eps: Float = 1e-6
        var neg: [[V3]] = [], pos: [[V3]] = [], cut: [V3] = []
        for face in faces {
            let d = face.map { simd_dot($0 - p, n) }
            var fn: [V3] = [], fp: [V3] = []
            for i in 0..<face.count {
                let j = (i + 1) % face.count
                let a = face[i], b = face[j], da = d[i], db = d[j]
                if da <= eps { fn.append(a) }
                if da >= -eps { fp.append(a) }
                if abs(da) <= eps { cut.append(a) }
                if (da < -eps && db > eps) || (da > eps && db < -eps) {
                    let x = a + (b - a) * (da / (da - db))
                    fn.append(x); fp.append(x); cut.append(x)
                }
            }
            if fn.count >= 3 { neg.append(fn) }
            if fp.count >= 3 { pos.append(fp) }
        }
        var pts: [V3] = []
        for c in cut where !pts.contains(where: { simd_distance_squared($0, c) < 1e-10 }) { pts.append(c) }
        guard pts.count >= 3 else { return nil }
        let c = pts.reduce(V3.zero, +) / Float(pts.count)
        let u = simd_normalize(ConvexMesh.perpendicular(n)), w = simd_cross(n, u)
        let angle: (V3) -> Float = { atan2(simd_dot($0 - c, w), simd_dot($0 - c, u)) }
        pts.sort { angle($0) < angle($1) }
        neg.append(pts)
        pos.append(pts.reversed())
        guard neg.count >= 4, pos.count >= 4 else { return nil }
        return (ConvexMesh(faces: neg), ConvexMesh(faces: pos))
    }

    static func perpendicular(_ n: V3) -> V3 {
        abs(n.x) < 0.9 ? simd_cross(n, V3(1, 0, 0)) : simd_cross(n, V3(0, 1, 0))
    }

    static func randomUnit() -> V3 {
        while true {
            let v = V3(.random(in: -1...1), .random(in: -1...1), .random(in: -1...1))
            let l = simd_length(v)
            if l > 0.1 && l <= 1 { return v / l }
        }
    }

    /// Shatters like glass: radial cracks spreading from the impact point, then random
    /// cuts that favour the area near the impact, so shards are small there and large far away.
    func fracture(impact: V3, direction: V3, radial: Int, total: Int) -> [ConvexMesh] {
        var pieces = [self]
        let axis = simd_length(direction) > 1e-4 ? simd_normalize(direction) : ConvexMesh.randomUnit()
        let u = simd_normalize(ConvexMesh.perpendicular(axis)), w = simd_cross(axis, u)
        let a0 = Float.random(in: 0..<Float.pi)
        for i in 0..<radial {
            let ang = a0 + Float(i) / Float(radial) * .pi + .random(in: -0.3...0.3)
            let normal = u * cos(ang) + w * sin(ang)   // plane contains the impact axis
            pieces = pieces.flatMap { piece -> [ConvexMesh] in
                guard let (a, b) = piece.split(point: impact, normal: normal) else { return [piece] }
                return [a, b]
            }
        }
        let minSize: Float = 0.012
        var attempts = 0
        while pieces.count < total && attempts < total * 4 {
            attempts += 1
            let idx: Int
            if Float.random(in: 0...1) < 0.55 {
                idx = pieces.indices.max { pieces[$0].extent < pieces[$1].extent }!
            } else {
                let big = pieces.indices.filter { pieces[$0].extent > 0.05 }
                guard let near = big.min(by: {
                    simd_distance(pieces[$0].centroid, impact) < simd_distance(pieces[$1].centroid, impact)
                }) else { continue }
                idx = near
            }
            let piece = pieces[idx]
            let c = piece.centroid
            let p = c + ConvexMesh.randomUnit() * piece.extent * 0.12
            guard let (a, b) = piece.split(point: p, normal: ConvexMesh.randomUnit()),
                  a.extent > minSize, b.extent > minSize else { continue }
            pieces[idx] = a
            pieces.append(b)
        }
        return pieces
    }

    // MARK: Geometry

    /// Flat-shaded triangle geometry with outward-facing normals.
    func geometry(_ materials: [SCNMaterial]) -> SCNGeometry {
        ConvexMesh.geometry([(self, matrix_identity_float4x4)], materials)
    }

    /// Several meshes, each with its own transform, merged into one geometry (one draw call).
    static func geometry(_ meshes: [(mesh: ConvexMesh, transform: simd_float4x4)], _ materials: [SCNMaterial]) -> SCNGeometry {
        var pos: [SCNVector3] = [], nor: [SCNVector3] = [], idx: [Int32] = []
        for m in meshes { m.mesh.append(m.transform, &pos, &nor, &idx) }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nor)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        g.materials = materials
        return g
    }

    private func append(_ t: simd_float4x4, _ pos: inout [SCNVector3], _ nor: inout [SCNVector3], _ idx: inout [Int32]) {
        let c = centroid
        for face in faces where face.count >= 3 {
            var f = face
            var nrm = V3.zero
            for i in 0..<f.count {
                let a = f[i], b = f[(i + 1) % f.count]
                nrm += V3((a.y - b.y) * (a.z + b.z), (a.z - b.z) * (a.x + b.x), (a.x - b.x) * (a.y + b.y))
            }
            let len = simd_length(nrm)
            guard len > 1e-10 else { continue }
            nrm /= len
            let fc = f.reduce(V3.zero, +) / Float(f.count)
            if simd_dot(nrm, fc - c) < 0 { f.reverse(); nrm = -nrm }
            let base = Int32(pos.count)
            let n4 = t * SIMD4(nrm, 0), n = SCNVector3(V3(n4.x, n4.y, n4.z))     // rotations only, so normals stay unit length
            for v in f {
                let p = t * SIMD4(v, 1)
                pos.append(SCNVector3(V3(p.x, p.y, p.z)))
                nor.append(n)
            }
            for i in 1..<(f.count - 1) { idx += [base, base + Int32(i), base + Int32(i + 1)] }
        }
    }

    /// Unique edges of the mesh (shared face edges listed once).
    var edges: [(V3, V3)] {
        struct Key: Hashable { let a: SIMD3<Int32>, b: SIMD3<Int32> }
        func q(_ v: V3) -> SIMD3<Int32> { SIMD3<Int32>((v * 20000).rounded(.toNearestOrEven)) }
        func less(_ x: SIMD3<Int32>, _ y: SIMD3<Int32>) -> Bool {
            x.x != y.x ? x.x < y.x : (x.y != y.y ? x.y < y.y : x.z < y.z)
        }
        var seen = Set<Key>(), out: [(V3, V3)] = []
        for f in faces {
            for i in 0..<f.count {
                let a = f[i], b = f[(i + 1) % f.count]
                let qa = q(a), qb = q(b)
                guard qa != qb else { continue }
                let k = less(qa, qb) ? Key(a: qa, b: qb) : Key(a: qb, b: qa)
                if seen.insert(k).inserted { out.append((a, b)) }
            }
        }
        return out
    }

    /// Hairline edge geometry (used on small shards, where glowing bars would be too heavy).
    func edgeLines(_ material: SCNMaterial) -> SCNGeometry {
        var pos: [SCNVector3] = [], idx: [Int32] = []
        for (a, b) in edges {
            idx += [Int32(pos.count), Int32(pos.count + 1)]
            pos += [SCNVector3(a), SCNVector3(b)]
        }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .line)])
        g.materials = [material]
        return g
    }
}
