// Stages: one continuous run through a series of places in space. Each stage has its own palette
// (glass, neon, floor, screen tint) and its own mix of obstacles. After the last one the
// journey loops, faster each time.

import SceneKit
import simd

/// Materials are built once per stage. Obstacles keep the palette they spawned with, so when the
/// stage changes the new colours arrive from the distance instead of everything switching at once.
final class Palette {
    let color: PColor
    let glass: SCNMaterial
    let edge: SCNMaterial
    let shardEdge: SCNMaterial
    let gemGlass: SCNMaterial
    let gemEdge: SCNMaterial
    let gemColor: PColor

    init(deep: V3, ice: V3, gem: V3) {
        func pc(_ v: V3) -> PColor { PColor(red: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: 1) }
        color = pc(ice)
        glass = Visuals.makeGlass(deep: deep, ice: ice, baseAlpha: 0.32, glow: 1.5)
        edge = Visuals.neon(pc(ice), intensity: 1.3)
        shardEdge = Visuals.neon(pc(ice).withAlphaComponent(0.7), intensity: 1.1)
        gemGlass = Visuals.makeGlass(deep: gem * 0.55, ice: gem, baseAlpha: 0.55, glow: 2.2)
        gemEdge = Visuals.neon(pc(gem), intensity: 2)
        gemColor = pc(gem)
    }

    var materials: [SCNMaterial] { [glass, edge, shardEdge, gemGlass, gemEdge] }
}

struct Stage {
    let name: String
    let palette: Palette
    /// Obstacle kinds and their relative weights. Gems are mixed in separately.
    let mix: [(Obstacle.Kind, Float)]

    static let duration: Float = 40          // seconds
    static let clearBonus = 5                // balls

    private static let violet = V3(0.72, 0.5, 1.0), gold = V3(1.0, 0.8, 0.25), mint = V3(0.35, 1.0, 0.7)

    static let all: [Stage] = [
        Stage(name: "LOW ORBIT",
              palette: Palette(deep: V3(0.02, 0.28, 0.85), ice: V3(0.5, 0.93, 1.0), gem: violet),
              mix: [(.satellite, 2), (.star, 2), (.snowflake, 2), (.gyro, 2), (.diamond, 1)]),
        Stage(name: "SAKURA NEBULA",
              palette: Palette(deep: V3(0.75, 0.05, 0.38), ice: V3(1.0, 0.62, 0.82), gem: mint),
              mix: [(.cluster, 2), (.rotor, 2), (.diamond, 1)]),
        Stage(name: "JADE AURORA",
              palette: Palette(deep: V3(0.0, 0.42, 0.25), ice: V3(0.45, 1.0, 0.72), gem: gold),
              mix: [(.pillars, 2), (.pendulum, 2), (.pane, 1)]),
        Stage(name: "SATURN GATE",
              palette: Palette(deep: V3(0.6, 0.3, 0.0), ice: V3(1.0, 0.82, 0.4), gem: violet),
              mix: [(.orbit, 2), (.tunnel, 2), (.rotor, 1)]),
        Stage(name: "VIOLET VOID",
              palette: Palette(deep: V3(0.28, 0.05, 0.8), ice: V3(0.78, 0.62, 1.0), gem: gold),
              mix: [(.lattice, 2), (.pendulum, 2), (.cluster, 1)]),
        Stage(name: "WHITE DWARF",
              palette: Palette(deep: V3(0.3, 0.42, 0.6), ice: V3(0.92, 0.97, 1.0), gem: violet),
              mix: [(.lattice, 1), (.pillars, 1), (.orbit, 1), (.tunnel, 1), (.rotor, 1), (.cluster, 1)]),
    ]

    /// Stage for an ever-increasing index: loops forever.
    static func at(_ index: Int) -> Stage { all[index % all.count] }

    /// Approach speed in m/s and seconds between spawns, by stage index and progress through it (0–1).
    static func speed(index: Int, progress: Float) -> Float { min(0.38 + (Float(index) + progress) * 0.07, 1.05) }
    static func interval(index: Int, progress: Float) -> Float { max(1.0, 2.0 - (Float(index) + progress) * 0.12) }

    /// Chance that an obstacle comes from outside the player's view, how far round it may start
    /// (radians from straight ahead), and how many may be out there at once.
    static func blindChance(index: Int) -> Float { min(0.35 + Float(index) * 0.05, 0.6) }
    static func blindAngle(index: Int) -> ClosedRange<Float> { 0.75...min(1.2 + Float(index) * 0.2, 2.2) }
    static func maxBlind(index: Int) -> Int { index == 0 ? 1 : 2 }

    func makeObstacle() -> Obstacle {
        if Float.random(in: 0...1) < 0.2 { return Obstacle.make(.bonus, palette) }
        var r = Float.random(in: 0..<mix.reduce(0) { $0 + $1.1 })
        for (kind, weight) in mix {
            if r < weight { return Obstacle.make(kind, palette) }
            r -= weight
        }
        return Obstacle.make(mix[0].0, palette)
    }
}
