// Stages: one continuous run through a series of places in space. Each stage has its own palette
// (glass, neon, floor, screen tint) and its own mix of obstacles. After the last one the
// journey loops. Difficulty is separate: it rises with the score.

import SceneKit
import simd

/// Materials are built once per stage. Obstacles keep the palette they spawned with, so when the
/// stage changes the new colours arrive from the distance instead of everything switching at once.
final class Palette {
    let color: PColor
    let glass: SCNMaterial
    let shardGlass: SCNMaterial
    let edge: SCNMaterial
    let shardEdge: SCNMaterial
    let gemGlass: SCNMaterial
    let gemEdge: SCNMaterial
    let gemColor: PColor

    init(deep: V3, ice: V3, gem: V3) {
        func pc(_ v: V3) -> PColor { PColor(red: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: 1) }
        color = pc(ice)
        glass = Visuals.makeGlass(deep: deep, ice: ice, baseAlpha: 0.32, glow: 1.5)
        shardGlass = Visuals.makeGlass(deep: deep, ice: ice, baseAlpha: 0.42, glow: 1.5, bothSides: false)
        edge = Visuals.neon(pc(ice), intensity: 1.3)
        shardEdge = Visuals.neon(pc(ice).withAlphaComponent(0.7), intensity: 1.1)
        gemGlass = Visuals.makeGlass(deep: gem * 0.55, ice: gem, baseAlpha: 0.55, glow: 2.2)
        gemEdge = Visuals.neon(pc(gem), intensity: 2)
        gemColor = pc(gem)
    }

    var materials: [SCNMaterial] { [glass, shardGlass, edge, shardEdge, gemGlass, gemEdge] }
}

struct Stage {
    let name: String
    let palette: Palette
    /// Obstacle kinds and how many of each go into the stage's shuffled bag. Gems are added separately.
    let mix: [(Obstacle.Kind, Int)]

    static let duration: Float = 40          // seconds
    static let clearBonus = 5                // balls

    private static let violet = V3(0.72, 0.5, 1.0), gold = V3(1.0, 0.8, 0.25), mint = V3(0.35, 1.0, 0.7)

    static let all: [Stage] = [
        Stage(name: "LOW ORBIT",
              palette: Palette(deep: V3(0.02, 0.28, 0.85), ice: V3(0.5, 0.93, 1.0), gem: violet),
              mix: [(.pane, 1), (.diamond, 1), (.cluster, 1), (.tunnel, 1),
                    (.satellite, 1), (.star, 1), (.snowflake, 1), (.gyro, 1)]),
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

    /// Every stage has its own music.
    static func track(_ index: Int) -> String { "stage\(index % all.count + 1)" }

    /// 0 at the start of a run, rising with the score towards 10. Everything that makes the game
    /// harder follows from it.
    static func difficulty(score: Int) -> Float { 10 * (1 - exp(-Float(score) / 500)) }

    /// Approach speed in m/s and seconds between spawns.
    static func speed(_ difficulty: Float) -> Float { 0.38 + difficulty * 0.067 }
    static func interval(_ difficulty: Float) -> Float { 2.0 - difficulty * 0.1 }

    /// Chance that an obstacle starts outside the player's view, how far from their gaze
    /// (radians), and how many may be out there at once. PlayArc keeps all of them in front.
    static func blindChance(_ difficulty: Float) -> Float { 0.3 + difficulty * 0.03 }
    static func blindOffset(_ difficulty: Float) -> ClosedRange<Float> { 0.75...(1.1 + difficulty * 0.025) }
    static func maxBlind(_ difficulty: Float) -> Int { difficulty < 1 ? 1 : 2 }

    /// Every kind in the stage plus some gems, in random order. Drawing from a bag rather than
    /// rolling dice guarantees each kind turns up before any repeats.
    func shuffledBag() -> [Obstacle.Kind] {
        var bag = mix.flatMap { Array(repeating: $0.0, count: $0.1) }
        bag += Array(repeating: .bonus, count: max(1, bag.count / 4))
        return bag.shuffled()
    }
}
