// The half-circle the game is played in: 90 degrees to either side of where the player faced when
// they tapped to start. Nothing ever spawns outside it, so the game can be played from a chair or
// a bed. If the phone was pointing well upwards at the start (lying down), the arc tilts with it.

import simd

struct PlayArc {
    let forward: V3
    let up: V3
    var right: V3 { simd_cross(forward, up) }
    let tilted: Bool

    /// Furthest an obstacle's centre may start from `forward`. The rest of the 90 degrees leaves
    /// room for its width.
    static let limit: Float = 80 * .pi / 180
    /// Phones are usually held pointing slightly up or down; that much still counts as level.
    private static let levelPitch: Float = 25 * .pi / 180

    init(cameraForward f: V3, cameraUp u: V3) {
        // Unlike flattening `f`, this stays well defined when the phone points straight up or down.
        var h = f * u.y - u * f.y
        h.y = 0
        let heading = simd_length(h) > 0.01 ? simd_normalize(h) : V3(0, 0, -1)
        let pitch = asin(simd_clamp(f.y, -1, 1))
        tilted = pitch > PlayArc.levelPitch
        let p = tilted ? pitch : 0, y = V3(0, 1, 0)
        forward = heading * cos(p) + y * sin(p)
        up = y * cos(p) - heading * sin(p)
    }

    /// Angle of a direction from `forward`, seen along `up`. Positive is to the right.
    func angle(of d: V3) -> Float { atan2(simd_dot(d, right), simd_dot(d, forward)) }

    func direction(at angle: Float) -> V3 { forward * cos(angle) + right * sin(angle) }

    /// Picks where the next obstacle comes from. `offset` is nil for one in view, or how far from
    /// the player's gaze a hidden one should start.
    func spawnAngle(cameraForward: V3, offset: Float?) -> Float {
        let limit = PlayArc.limit
        let look = simd_clamp(angle(of: cameraForward), -limit, limit)
        var a = look
        if let offset = offset {
            // Whichever side has room inside the arc; either, if both do.
            let sides = [look - offset, look + offset].filter { abs($0) <= limit }
            a = sides.randomElement() ?? look
        }
        return simd_clamp(a + Float.random(in: -0.2...0.2), -limit, limit)
    }
}
