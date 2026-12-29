// Warnings for obstacles the player cannot see. The screen edge nearest the obstacle shines, at the
// height it is coming from, with arrows marching outwards: "turn this way". It gets brighter,
// bigger and quicker as the obstacle closes in, and goes out once the obstacle is on screen.

import UIKit
import simd

struct Threat {
    enum Side: Int { case left = 0, right = 1 }
    var side: Side
    var urgency: Float      // 0…1
    var height: Float       // 0 top … 1 bottom of the screen

    /// `p` and `v`: the obstacle's position and velocity in camera space (x right, y up, -z ahead).
    /// `tanH`, `tanV`: tangents of half the field of view. `previous`: the side shown last frame.
    static func evaluate(position p: V3, velocity v: V3, tanH: Float, tanV: Float, previous: Side?) -> Threat? {
        let angle = atan2(p.x, -p.z)                         // 0 ahead, ± pi behind
        guard abs(angle) > atan(tanH) else { return nil }    // its centre is on screen
        let distance = max(simd_length(p), 0.05)
        let closing = -simd_dot(v, p / distance)
        guard closing > 0.02 else { return nil }             // already past the player
        // Directly behind, either way round is as short: keep to one side instead of flickering.
        let side: Side = abs(angle) > 2.6 ? (previous ?? (angle < 0 ? .left : .right)) : (angle < 0 ? .left : .right)
        let seconds = distance / closing
        let level = p.y / max(simd_length(SIMD2(p.x, p.z)), 0.3) / tanV
        return Threat(side: side, urgency: simd_clamp(1 - (seconds - 1) / 7, 0.15, 1),
                      height: simd_clamp(0.5 - 0.5 * level, 0.3, 0.8))   // clear of the panel and pause button
    }
}

final class BlindSpotView: UIView {
    // White-hot with an orange glow in every stage; plain red is reserved for running out of balls.
    static let hot = UIColor(red: 1, green: 0.5, blue: 0.08, alpha: 1)

    private final class Indicator {
        let root = CALayer(), glow = CAGradientLayer(), bar = CAShapeLayer()
        let arrows = (0..<3).map { _ in CAShapeLayer() }
        var strength: CGFloat = 0, urgency: CGFloat = 0, height: CGFloat = 0.5
        var burst: CGFloat = 0, phase: CGFloat = 0
        var color = BlindSpotView.hot
    }

    private let sides = [Indicator(), Indicator()]
    /// Called when a side lights up.
    var onAppear: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        for s in sides {
            s.glow.type = .radial
            s.glow.startPoint = CGPoint(x: 0.5, y: 0.5)
            s.glow.endPoint = CGPoint(x: 1, y: 1)
            s.glow.locations = [0, 0.35, 1]
            s.root.addSublayer(s.glow)
            s.bar.fillColor = UIColor.white.cgColor
            s.bar.shadowOffset = .zero
            s.bar.shadowOpacity = 1
            s.bar.shadowRadius = 12
            s.root.addSublayer(s.bar)
            for a in s.arrows {
                a.fillColor = nil
                a.strokeColor = UIColor.white.cgColor
                a.lineCap = .round
                a.lineJoin = .round
                a.shadowOffset = .zero
                a.shadowOpacity = 1
                a.shadowRadius = 6
                s.root.addSublayer(a)
            }
            s.root.opacity = 0
            layer.addSublayer(s.root)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func clear() { update([], dt: 10) }

    /// Call every frame with everything currently out of sight.
    func update(_ threats: [(threat: Threat, gem: UIColor?)], dt: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, s) in sides.enumerated() {
            // The most urgent obstacle speaks for its side; a gem only when nothing dangerous is there.
            let here = threats.filter { $0.threat.side.rawValue == i }
            let danger = here.filter { $0.gem == nil }
            let top = (danger.isEmpty ? here : danger).max { $0.threat.urgency < $1.threat.urgency }
            if let top = top {
                let h = CGFloat(top.threat.height), u = CGFloat(top.threat.urgency)
                if s.strength < 0.05 {
                    s.height = h; s.urgency = u; s.phase = 0; s.burst = 1
                    onAppear?()
                }
                s.height += (h - s.height) * min(1, dt * 8)
                s.urgency += (u - s.urgency) * min(1, dt * 6)
                s.strength += (1 - s.strength) * min(1, dt * 10)
                s.color = top.gem ?? Self.hot
            } else {
                s.strength = max(0, s.strength - dt * 4)
            }
            s.burst = max(0, s.burst - dt * 1.8)
            s.phase += dt * (1.0 + 1.5 * s.urgency)          // stays under 3 flashes a second
            draw(s, left: i == 0)
        }
        CATransaction.commit()
    }

    private func draw(_ s: Indicator, left: Bool) {
        s.root.opacity = Float(s.strength)
        guard s.strength > 0 else { return }
        let w = bounds.width, y = bounds.height * s.height, u = s.urgency
        let pulse = 0.5 + 0.5 * cos(s.phase * 2 * .pi)
        let shine = min(1, 0.5 + 0.3 * u + 0.25 * pulse * (0.5 + 0.5 * u) + 0.5 * s.burst)
        let edge: CGFloat = left ? 0 : w, inward: CGFloat = left ? 1 : -1

        // Light spilling in from the edge.
        let reach = 85 + 75 * u + 45 * s.burst, tall = 190 + 170 * u + 120 * s.burst
        s.glow.frame = CGRect(x: edge - reach, y: y - tall, width: reach * 2, height: tall * 2)
        s.glow.colors = [s.color.withAlphaComponent(0.95 * shine).cgColor, s.color.withAlphaComponent(0.5 * shine).cgColor,
                         s.color.withAlphaComponent(0).cgColor]

        // White-hot strip on the edge itself.
        let bh = 110 + 150 * u + 90 * s.burst, bw = 5 + 5 * u + 3 * pulse
        s.bar.path = UIBezierPath(roundedRect: CGRect(x: left ? -bw : w - bw, y: y - bh / 2, width: bw * 2, height: bh),
                                  cornerRadius: bw).cgPath
        s.bar.shadowColor = s.color.cgColor
        s.bar.opacity = Float(shine)

        // Arrows pointing off screen, lighting up one after another towards the edge.
        let size = 11 + 5 * u
        for (k, a) in s.arrows.enumerated() {
            let x = edge + inward * (24 + CGFloat(k) * (size + 4))   // k = 0 is nearest the edge
            let p = UIBezierPath()
            p.move(to: CGPoint(x: x + inward * size * 0.55, y: y - size))
            p.addLine(to: CGPoint(x: x - inward * size * 0.35, y: y))
            p.addLine(to: CGPoint(x: x + inward * size * 0.55, y: y + size))
            a.path = p.cgPath
            a.lineWidth = 4 + 1.5 * u
            a.shadowColor = s.color.cgColor
            let wave = 0.5 + 0.5 * cos((s.phase + CGFloat(k) * 0.22) * 2 * .pi)
            a.opacity = Float(0.3 + 0.7 * max(wave, s.burst))
        }
    }
}
