// The phone's "glass" cracking when an obstacle hits the player, then healing itself.
// Every strike is generated from scratch: jagged cracks race out from the impact, branch, thin
// towards their tips and stop where they meet another crack, with crushed facets at the centre.
// Strikes accumulate: a new one also makes the old cracks spread, and healing waits until the
// hits stop. Then the cracks retract from the tips inwards, glowing in the stage colour.

import UIKit

final class CrackOverlay: UIView {

    private struct Segment { let a: CGPoint, b: CGPoint }

    private final class Strike {
        let center: CGPoint
        let reach: CGFloat                       // furthest crack tip
        let segments: [Segment]
        let lineRoot = CALayer()                 // shadow + highlight, revealed through `mask`
        let highlight = CAShapeLayer()
        let mask = CAShapeLayer()
        let facets = CALayer()
        let spokes: [CGFloat] = (0..<40).map { _ in .random(in: 0.78...1.22) }  // tips advance unevenly
        var radius: CGFloat = 0
        var target: CGFloat
        var age: CGFloat = 0
        var healDelay: CGFloat = 0

        init(center: CGPoint, reach: CGFloat, segments: [Segment], target: CGFloat) {
            self.center = center; self.reach = reach; self.segments = segments; self.target = target
        }

        func applyRadius() {
            let path = CGMutablePath()
            for (i, k) in spokes.enumerated() {
                let a = CGFloat(i) / CGFloat(spokes.count) * 2 * .pi, r = radius * k
                let p = CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
                i == 0 ? path.move(to: p) : path.addLine(to: p)
            }
            path.closeSubpath()
            mask.path = path
            facets.opacity = Float(min(1, max(0, radius / 130)))
        }
    }

    private var strikes: [Strike] = []
    private var sinceStrike: CGFloat = 0
    private let healWait: CGFloat = 2.2
    var accent: UIColor = .white
    /// Off once the run is over, so the screen stays broken behind GAME OVER.
    var healsOverTime = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Control

    func clear() {
        strikes.forEach { $0.lineRoot.removeFromSuperlayer(); $0.facets.removeFromSuperlayer() }
        strikes.removeAll()
    }

    /// `energy` is about 0.7 (glancing) to 1.5 (big and fast).
    func strike(at p: CGPoint, energy: CGFloat) {
        // Glass that is already cracked is weaker.
        let e = min(1.8, energy * (1 + 0.12 * CGFloat(strikes.count)))
        // The shock drives existing cracks further, most of all the ones close by.
        for s in strikes {
            let near = 1 - min(1, hypot(s.center.x - p.x, s.center.y - p.y) / 500)
            s.target = min(s.reach * 1.3, max(s.radius, s.target * 0.7) + s.reach * (0.1 + 0.3 * near))
            s.highlight.fillColor = Self.lineColor
        }
        if strikes.count >= 5, let oldest = strikes.first {
            oldest.lineRoot.removeFromSuperlayer()
            oldest.facets.removeFromSuperlayer()
            strikes.removeFirst()
        }
        let s = makeStrike(at: p, energy: e)
        strikes.append(s)
        sinceStrike = 0
        for (i, s) in strikes.enumerated() { s.healDelay = CGFloat(i) * 0.4 }   // oldest first
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        s.applyRadius()
        layer.addSublayer(s.facets)
        layer.addSublayer(s.lineRoot)
        CATransaction.commit()
    }

    /// Call every frame.
    func update(_ dt: CGFloat) {
        guard !strikes.isEmpty else { return }
        sinceStrike += dt
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for s in strikes {
            s.age += dt
            let healing = healsOverTime && sinceStrike > healWait + s.healDelay
            if healing {
                let t = sinceStrike - healWait - s.healDelay
                // Starts gently, then draws in; big cracks take a little longer.
                s.radius -= dt * (40 + 260 * min(1, t / 1.2)) * (0.6 + s.reach / 700)
                s.target = s.radius
                s.highlight.fillColor = Self.blend(.white, accent, min(1, t / 0.4)).withAlphaComponent(0.95).cgColor
                s.applyRadius()
            } else if s.radius < s.target - 0.5 {
                // Cracks jump most of the way at once, then creep.
                let gap = s.target - s.radius
                let speed: CGFloat = gap > s.reach * 0.35 ? 15 : 3.5
                s.radius += gap * min(1, dt * speed)
                s.applyRadius()
            }
        }
        for s in strikes where s.radius <= 2 && s.age > 0.5 {
            s.lineRoot.removeFromSuperlayer()
            s.facets.removeFromSuperlayer()
        }
        strikes.removeAll { $0.radius <= 2 && $0.age > 0.5 }
        CATransaction.commit()
    }

    // MARK: Generation

    private static let lineColor = UIColor(white: 1, alpha: 0.85).cgColor

    private static func blend(_ a: UIColor, _ b: UIColor, _ t: CGFloat) -> UIColor {
        func rgb(_ c: UIColor) -> (CGFloat, CGFloat, CGFloat) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, al: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &al)
            return (r, g, b)
        }
        let x = rgb(a), y = rgb(b)
        return UIColor(red: x.0 + (y.0 - x.0) * t, green: x.1 + (y.1 - x.1) * t, blue: x.2 + (y.2 - x.2) * t, alpha: 1)
    }

    private static func crossing(_ p: CGPoint, _ q: CGPoint, _ s: Segment) -> CGPoint? {
        let r = CGPoint(x: q.x - p.x, y: q.y - p.y), d = CGPoint(x: s.b.x - s.a.x, y: s.b.y - s.a.y)
        let den = r.x * d.y - r.y * d.x
        guard abs(den) > 1e-6 else { return nil }
        let w = CGPoint(x: s.a.x - p.x, y: s.a.y - p.y)
        let t = (w.x * d.y - w.y * d.x) / den, u = (w.x * r.y - w.y * r.x) / den
        guard t > 0.001, t <= 1, u >= 0, u <= 1 else { return nil }
        return CGPoint(x: p.x + r.x * t, y: p.y + r.y * t)
    }

    private func makeStrike(at c: CGPoint, energy e: CGFloat) -> Strike {
        let area = bounds.insetBy(dx: -20, dy: -20)
        let maxLen = 330 * e
        // Only cracks still visible can stop a new one.
        let old = strikes.flatMap { s in s.segments.filter { hypot($0.a.x - s.center.x, $0.a.y - s.center.y) < s.radius } }
        var own: [Segment] = []
        var reach: CGFloat = 60
        let ink = CGMutablePath()

        func dist(_ p: CGPoint) -> CGFloat { hypot(p.x - c.x, p.y - c.y) }

        /// A tapered sliver, wide at the impact and hair-thin at the tip.
        func draw(_ pts: [CGPoint], _ w0: CGFloat, _ w1: CGFloat) {
            guard pts.count > 1 else { return }
            var left: [CGPoint] = [], right: [CGPoint] = []
            for i in pts.indices {
                let a = pts[max(0, i - 1)], b = pts[min(pts.count - 1, i + 1)]
                let l = max(0.001, hypot(b.x - a.x, b.y - a.y))
                let k = CGFloat(i) / CGFloat(pts.count - 1)
                let w = (w0 + (w1 - w0) * k) * .random(in: 0.7...1.3) / 2
                let n = CGPoint(x: -(b.y - a.y) / l * w, y: (b.x - a.x) / l * w)
                left.append(CGPoint(x: pts[i].x + n.x, y: pts[i].y + n.y))
                right.append(CGPoint(x: pts[i].x - n.x, y: pts[i].y - n.y))
            }
            ink.addLines(between: left + right.reversed())
            ink.closeSubpath()
        }

        /// Walks a jagged crack outwards until it runs out of energy, leaves the screen or meets another.
        func grow(from start: CGPoint, angle: CGFloat, length: CGFloat, width: CGFloat, depth: Int) -> [CGPoint] {
            var pts = [start], heading = angle, p = start, walked: CGFloat = 0
            var branches: [(CGPoint, CGFloat, CGFloat, CGFloat)] = []
            var mine: [Segment] = []
            while walked < length {
                let step = CGFloat.random(in: 9...26)
                if CGFloat.random(in: 0...1) < 0.16 { heading += .random(in: -0.45...0.45) }      // a sudden kink
                heading += .random(in: -0.13...0.13) + (angle - heading) * 0.25                     // but keeps its course
                var q = CGPoint(x: p.x + cos(heading) * step, y: p.y + sin(heading) * step)
                var stop = false
                let others = dist(p) > 16 ? own : []
                for s in old + others {
                    if let x = Self.crossing(p, q, s), hypot(x.x - p.x, x.y - p.y) < hypot(q.x - p.x, q.y - p.y) {
                        q = x; stop = true
                    }
                }
                mine.append(Segment(a: p, b: q))
                pts.append(q)
                walked += step
                p = q
                reach = max(reach, dist(q))
                if stop || !area.contains(q) { break }
                if depth < 2, walked > 28, CGFloat.random(in: 0...1) < 0.15 {
                    let side: CGFloat = Bool.random() ? 1 : -1
                    branches.append((q, heading + side * .random(in: 0.35...0.85),
                                     (length - walked) * .random(in: 0.3...0.75), width * (1 - walked / length)))
                }
            }
            own += mine
            draw(pts, width, 0.35)
            for b in branches where b.2 > 14 { _ = grow(from: b.0, angle: b.1, length: b.2, width: max(0.7, b.3 * 0.75), depth: depth + 1) }
            return pts
        }

        // Radial cracks, unevenly spaced and of very different lengths.
        let count = Int((9 + 4 * e).rounded()) + Int.random(in: -1...2)
        let a0 = CGFloat.random(in: 0..<(2 * .pi))
        var radials: [[CGPoint]] = []
        for i in 0..<count {
            let a = a0 + (CGFloat(i) + .random(in: -0.34...0.34)) / CGFloat(count) * 2 * .pi
            let long = CGFloat.random(in: 0...1)
            radials.append(grow(from: c, angle: a, length: maxLen * (0.28 + 0.95 * long * long), width: .random(in: 1.7...3.0), depth: 0))
        }

        /// Where a radial crosses a given distance from the impact.
        func point(on pts: [CGPoint], at r: CGFloat) -> CGPoint? {
            for i in 1..<pts.count {
                let d0 = dist(pts[i - 1]), d1 = dist(pts[i])
                if d0 <= r && d1 >= r {
                    let k = (r - d0) / max(0.001, d1 - d0)
                    return CGPoint(x: pts[i - 1].x + (pts[i].x - pts[i - 1].x) * k, y: pts[i - 1].y + (pts[i].y - pts[i - 1].y) * k)
                }
            }
            return nil
        }

        // Rings joining neighbouring radials: dense at the centre, broken further out. The panes
        // between them are shaded differently, as if each now sat at its own slight angle.
        let dark = CGMutablePath(), pale = CGMutablePath(), frost = CGMutablePath()
        let rings: [(CGFloat, CGFloat)] = [(9, 0.95), (18, 0.9), (31, 0.8), (50, 0.62), (78, 0.45), (118, 0.3), (170, 0.16)]
        for i in 0..<count {
            let u = radials[i], v = radials[(i + 1) % count]
            var inner: (CGPoint, CGPoint) = (c, c)
            for (k, ring) in rings.enumerated() {
                let r = ring.0 * e
                guard let a = point(on: u, at: r * .random(in: 0.85...1.15)), let b = point(on: v, at: r * .random(in: 0.85...1.15)) else { break }
                let joined = CGFloat.random(in: 0...1) < ring.1
                if joined {
                    let sag = CGFloat.random(in: 0.0...0.12)
                    let m = CGPoint(x: (a.x + b.x) / 2 + (c.x - (a.x + b.x) / 2) * sag, y: (a.y + b.y) / 2 + (c.y - (a.y + b.y) / 2) * sag)
                    draw([a, m, b], .random(in: 0.8...1.8), .random(in: 0.5...1.2))
                    own += [Segment(a: a, b: m), Segment(a: m, b: b)]
                }
                let quad = [inner.0, a, b, inner.1]
                // Shade only panes that are bounded by a crack.
                let path = k < 2 ? (Bool.random() ? frost : pale) : (Bool.random() ? dark : pale)
                if joined { path.addLines(between: quad); path.closeSubpath() }
                inner = (a, b)
            }
        }
        // Powdered glass around the point of impact.
        for _ in 0..<Int(26 * e) {
            let a = CGFloat.random(in: 0..<(2 * .pi)), r = pow(.random(in: 0...1), 1.6) * 60 * e, s = CGFloat.random(in: 0.6...2.4)
            let p = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r), h = CGFloat.random(in: 0..<(2 * .pi))
            ink.addLines(between: [0, 2.2, 4.0].map { CGPoint(x: p.x + cos(h + $0) * s, y: p.y + sin(h + $0) * s) })
            ink.closeSubpath()
        }

        let s = Strike(center: c, reach: reach, segments: own, target: reach * 0.8)   // the rest is held back for later shocks
        for (path, color) in [(dark, UIColor(white: 0, alpha: 0.13)), (pale, UIColor(white: 1, alpha: 0.08)), (frost, UIColor(white: 1, alpha: 0.3))] {
            let l = CAShapeLayer()
            l.path = path
            l.fillColor = color.cgColor
            s.facets.addSublayer(l)
        }
        // A dark offset edge under a bright one gives the crack depth on any background.
        let shadow = CAShapeLayer()
        shadow.path = ink
        shadow.fillColor = UIColor(white: 0, alpha: 0.6).cgColor
        shadow.setAffineTransform(CGAffineTransform(translationX: 0.9, y: 1.3))
        s.highlight.path = ink
        s.highlight.fillColor = Self.lineColor
        s.lineRoot.addSublayer(shadow)
        s.lineRoot.addSublayer(s.highlight)
        s.lineRoot.mask = s.mask
        return s
    }
}
