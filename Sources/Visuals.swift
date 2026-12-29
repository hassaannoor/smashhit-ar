// Shared look-and-feel: crystal glass, neon edges, tracking + floor grids, shatter effects.
// Cross-platform (iOS + macOS) so the look can be previewed on a Mac.

import SceneKit
import CoreGraphics
import simd
#if os(iOS)
import UIKit
typealias PColor = UIColor
#else
import AppKit
typealias PColor = NSColor
#endif

enum Visuals {

    // MARK: Crystal glass

    /// Fresnel crystal: deep blue and see-through head-on, bright icy cyan at grazing angles.
    /// Emission above 1.0 on the rims feeds the camera bloom so edges glow.
    static func glassShader(deep: V3, ice: V3, baseAlpha: Float, glow: Float) -> String {
        func f3(_ v: V3) -> String { "float3(\(v.x), \(v.y), \(v.z))" }
        return """
        #pragma transparent
        #pragma body
        float3 n = normalize(_surface.normal);
        float3 v = normalize(_surface.view);
        float ndv = abs(dot(n, v));
        float fres = pow(1.0 - ndv, 2.0);
        float3 deep = \(f3(deep));
        float3 ice = \(f3(ice));
        float a = mix(\(baseAlpha), 0.96, fres);
        _surface.transparent = float4(a, a, a, a);
        _surface.diffuse.rgb = mix(deep, ice, 0.25 + fres * 0.75);
        _surface.emission.rgb += mix(deep * 0.45, ice * \(glow), fres);
        """
    }

    static func makeGlass(deep: V3, ice: V3, baseAlpha: Float, glow: Float,
                          bothSides: Bool = true) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = PColor(red: 0.3, green: 0.75, blue: 1, alpha: 1)
        m.metalness.contents = 0.0
        m.roughness.contents = 0.02
        // Two layers show the far side through the near one, at twice the drawing cost.
        m.transparencyMode = bothSides ? .dualLayer : .singleLayer
        m.writesToDepthBuffer = false
        m.shaderModifiers = [.surface: glassShader(deep: deep, ice: ice, baseAlpha: baseAlpha, glow: glow)]
        return m
    }

    static func neon(_ color: PColor, intensity: CGFloat = 1.6) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.emission.contents = color
        m.emission.intensity = intensity
        m.blendMode = .add
        m.writesToDepthBuffer = false
        return m
    }


    /// Glowing bars along edges, as one geometry (one draw call however many bars there are).
    static func barGeometry(_ bars: [(a: V3, b: V3, thickness: Float)], material: SCNMaterial) -> SCNGeometry {
        var pos: [SCNVector3] = [], idx: [Int32] = []
        pos.reserveCapacity(bars.count * 8)
        idx.reserveCapacity(bars.count * 36)
        // Corners: bit 0 = u side, bit 1 = v side, bit 2 = far end. Faces wound to point outwards.
        let faces: [[Int32]] = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
        for bar in bars {
            let d = bar.b - bar.a, len = simd_length(d)
            guard len > 1e-4 else { continue }
            let w = d / len, h = bar.thickness / 2
            let u = simd_normalize(ConvexMesh.perpendicular(w)), v = simd_cross(w, u)
            let base = Int32(pos.count)
            for c in 0..<8 {
                let end = c & 4 == 0 ? bar.a - w * h : bar.b + w * h
                pos.append(SCNVector3(end + u * (c & 1 == 0 ? -h : h) + v * (c & 2 == 0 ? -h : h)))
            }
            for f in faces { idx += [f[0], f[1], f[2], f[0], f[2], f[3]].map { base + $0 } }
        }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        g.materials = [material]
        return g
    }

    // MARK: Ball shadow

    /// A soft dark disc laid on the floor under a ball. Far cheaper than a real shadow map.
    static func ballShadow() -> SCNNode {
        let plane = SCNPlane(width: 1, height: 1)
        plane.materials = [ballShadowMaterial]
        let node = SCNNode(geometry: plane)
        node.eulerAngles.x = -.pi / 2
        node.castsShadow = false
        node.renderingOrder = -5
        return node
    }

    private static let ballShadowMaterial: SCNMaterial = {
        let s = 64, ctx = makeContext(s, s)
        let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
            CGColor(red: 0, green: 0, blue: 0, alpha: 0.75), CGColor(red: 0, green: 0, blue: 0, alpha: 0.5),
            CGColor(red: 0, green: 0, blue: 0, alpha: 0),
        ] as CFArray, locations: [0, 0.4, 1])!
        let c = CGPoint(x: s / 2, y: s / 2)
        ctx.drawRadialGradient(fade, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(s / 2), options: [])
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = ctx.makeImage()!
        m.writesToDepthBuffer = false
        return m
    }()

    // MARK: Metal ball

    static let chrome: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = PColor(white: 0.92, alpha: 1)
        m.metalness.contents = 1.0
        m.roughness.contents = 0.08
        return m
    }()

    static func ballTrail() -> SCNParticleSystem {
        let ps = SCNParticleSystem()
        ps.birthRate = 140
        ps.particleLifeSpan = 0.22
        ps.particleSize = 0.022
        ps.particleImage = sparkImage
        ps.particleColor = PColor(red: 0.8, green: 0.95, blue: 1, alpha: 0.8)
        ps.blendMode = .additive
        ps.isLightingEnabled = false
        let shrink = CAKeyframeAnimation()
        shrink.values = [1.0, 0.0]
        ps.propertyControllers = [.opacity: SCNParticlePropertyController(animation: shrink)]
        return ps
    }

    // MARK: Tracking grid (walls / surfaces being tracked)

    static let gridCell: Float = 0.2  // metres per grid square

    static let gridImage: CGImage = {
        let s = 256
        let ctx = makeContext(s, s)
        let r = CGRect(x: 0, y: 0, width: s, height: s)
        ctx.setFillColor(CGColor(red: 0.2, green: 0.85, blue: 1, alpha: 0.07))
        ctx.fill(r)
        ctx.setStrokeColor(CGColor(red: 0.35, green: 0.95, blue: 1, alpha: 0.9))
        ctx.setLineWidth(5)
        ctx.stroke(r.insetBy(dx: 2.5, dy: 2.5))
        ctx.setFillColor(CGColor(red: 0.8, green: 1, blue: 1, alpha: 1))
        for (x, y) in [(0, 0), (s, 0), (0, s), (s, s)] {
            ctx.fillEllipse(in: CGRect(x: x - 9, y: y - 9, width: 18, height: 18))
        }
        return ctx.makeImage()!
    }()

    static func gridMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = gridImage
        m.diffuse.wrapS = .repeat
        m.diffuse.wrapT = .repeat
        m.diffuse.mipFilter = .linear
        m.isDoubleSided = true
        m.writesToDepthBuffer = false
        m.blendMode = .alpha
        return m
    }

    /// Resizes a grid plane and keeps the squares a fixed real-world size.
    static func sizeGrid(_ plane: SCNPlane, width: Float, height: Float) {
        plane.width = CGFloat(width)
        plane.height = CGFloat(height)
        plane.firstMaterial?.diffuse.contentsTransform =
            SCNMatrix4(simd_float4x4(diagonal: [width / gridCell, height / gridCell, 1, 1]))
    }

    // MARK: Floor

    static let floorCells = 36
    static var floorSize: Float { Float(floorCells) * gridCell }

    /// A neon grid that fades out radially, so it reads as a pool of light on the floor.
    /// Drawn in white; the stage colour is applied through the material's `multiply`.
    static let floorImage: CGImage = {
        let s = 1152, cell = s / floorCells
        let ctx = makeContext(s, s)
        let c = CGPoint(x: s / 2, y: s / 2)
        let space = CGColorSpaceCreateDeviceRGB()
        // Soft glow pool
        let pool = CGGradient(colorsSpace: space, colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.22),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.08),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0),
        ] as CFArray, locations: [0, 0.45, 1])!
        ctx.drawRadialGradient(pool, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(s / 2), options: [])
        // Grid lines
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        ctx.setLineWidth(2)
        for i in 0...floorCells {
            let p = CGFloat(i * cell)
            ctx.move(to: CGPoint(x: p, y: 0)); ctx.addLine(to: CGPoint(x: p, y: CGFloat(s)))
            ctx.move(to: CGPoint(x: 0, y: p)); ctx.addLine(to: CGPoint(x: CGFloat(s), y: p))
        }
        ctx.strokePath()
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        for i in 0...floorCells { for j in 0...floorCells {
            ctx.fillEllipse(in: CGRect(x: i * cell - 3, y: j * cell - 3, width: 6, height: 6))
        } }
        // Radial fade-out mask
        ctx.setBlendMode(.destinationIn)
        let fade = CGGradient(colorsSpace: space, colors: [
            CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.6), CGColor(gray: 1, alpha: 0),
        ] as CFArray, locations: [0, 0.4, 1])!
        ctx.drawRadialGradient(fade, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(s / 2),
                               options: [.drawsAfterEndLocation])   // clears the corners too
        return ctx.makeImage()!
    }()

    static func floorMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = floorImage
        m.diffuse.mipFilter = .linear
        m.isDoubleSided = true
        m.writesToDepthBuffer = false
        m.blendMode = .add
        return m
    }

    // MARK: Shatter effects

    static let sparkImage: CGImage = {
        let s = 64
        let ctx = makeContext(s, s)
        let colors = [CGColor(red: 1, green: 1, blue: 1, alpha: 1),
                      CGColor(red: 0.5, green: 0.9, blue: 1, alpha: 0.5),
                      CGColor(red: 0.3, green: 0.8, blue: 1, alpha: 0)] as CFArray
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.3, 1])!
        let c = CGPoint(x: s / 2, y: s / 2)
        ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(s / 2), options: [])
        return ctx.makeImage()!
    }()

    /// A thin, sharp glass sliver used for the fine fragments.
    static let splinterImage: CGImage = {
        let w = 32, h = 64
        let ctx = makeContext(w, h)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 16, y: 62))
        path.addLine(to: CGPoint(x: 27, y: 22))
        path.addLine(to: CGPoint(x: 13, y: 2))
        path.addLine(to: CGPoint(x: 5, y: 30))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.clip()
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 1),
            CGColor(red: 0.4, green: 0.85, blue: 1, alpha: 0.7),
        ] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: 5, y: 60), end: CGPoint(x: 27, y: 4), options: [])
        return ctx.makeImage()!
    }()

    /// Fine glass splinters: tumbling, glinting, falling with gravity and bouncing off the floor.
    static func splinterBurst(count: Int, colliders: [SCNNode], color: PColor) -> SCNParticleSystem {
        let ps = SCNParticleSystem()
        ps.loops = false
        ps.emissionDuration = 0.03
        ps.birthRate = CGFloat(count) / 0.03
        ps.emitterShape = SCNSphere(radius: 0.06)
        ps.birthLocation = .volume
        ps.particleLifeSpan = 1.6
        ps.particleLifeSpanVariation = 0.6
        ps.particleVelocity = 1.8
        ps.particleVelocityVariation = 1.4
        ps.spreadingAngle = 180
        ps.particleSize = 0.014
        ps.particleSizeVariation = 0.01
        ps.particleImage = splinterImage
        ps.particleColor = color
        ps.particleAngleVariation = 180
        ps.particleAngularVelocity = 0
        ps.particleAngularVelocityVariation = 1400
        ps.blendMode = .additive
        ps.isAffectedByGravity = true
        ps.isLightingEnabled = false
        ps.colliderNodes = colliders
        ps.particleBounce = 0.35
        ps.particleFriction = 0.6
        ps.dampingFactor = 0.4
        let glint = CAKeyframeAnimation()
        glint.values = [1.0, 0.4, 1.0, 0.5, 1.0, 0.0]
        glint.keyTimes = [0, 0.15, 0.35, 0.55, 0.8, 1]
        ps.propertyControllers = [.opacity: SCNParticlePropertyController(animation: glint)]
        return ps
    }

    static func impactSparks() -> SCNParticleSystem {
        let ps = SCNParticleSystem()
        ps.loops = false
        ps.birthRate = 6000
        ps.emissionDuration = 0.02
        ps.emitterShape = SCNSphere(radius: 0.03)
        ps.birthLocation = .surface
        ps.emittingDirection = SCNVector3(0, 0, 0)
        ps.particleLifeSpan = 0.35
        ps.particleLifeSpanVariation = 0.2
        ps.particleVelocity = 3.0
        ps.particleVelocityVariation = 1.5
        ps.spreadingAngle = 180
        ps.particleSize = 0.008
        ps.particleSizeVariation = 0.005
        ps.particleImage = sparkImage
        ps.particleColor = PColor(red: 0.8, green: 0.97, blue: 1, alpha: 1)
        ps.stretchFactor = 0.04
        ps.blendMode = .additive
        ps.isAffectedByGravity = true
        ps.isLightingEnabled = false
        let fade = CAKeyframeAnimation()
        fade.values = [1.0, 0.0]
        ps.propertyControllers = [.opacity: SCNParticlePropertyController(animation: fade)]
        return ps
    }

    /// A brief camera-facing burst of light at the impact point.
    static func impactFlash(size: Float, color: PColor) -> SCNNode {
        let plane = SCNPlane(width: CGFloat(size), height: CGFloat(size))
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = sparkImage
        m.emission.contents = sparkImage
        m.emission.intensity = 2.5
        m.multiply.contents = color
        m.blendMode = .add
        m.writesToDepthBuffer = false
        plane.materials = [m]
        let node = SCNNode(geometry: plane)
        node.constraints = [SCNBillboardConstraint()]
        node.castsShadow = false
        node.scale = SCNVector3(0.3, 0.3, 0.3)
        node.runAction(.sequence([
            .group([.scale(to: 1.6, duration: 0.18), .fadeOut(duration: 0.22)]),
            .removeFromParentNode(),
        ]))
        return node
    }

    // MARK: Helpers

    static func makeContext(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
}
