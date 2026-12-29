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

    static func makeGlass(deep: V3, ice: V3, baseAlpha: Float, glow: Float) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = PColor(red: 0.3, green: 0.75, blue: 1, alpha: 1)
        m.metalness.contents = 0.0
        m.roughness.contents = 0.02
        m.transparencyMode = .dualLayer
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


    /// Glowing bars along the given edges, merged into a single node.
    static func edgeBars(_ edges: [(V3, V3)], thickness e: Float, material: SCNMaterial) -> SCNNode {
        let root = SCNNode()
        for (a, b) in edges {
            let len = simd_distance(a, b)
            guard len > 1e-4 else { continue }
            let g = SCNBox(width: CGFloat(e), height: CGFloat(e), length: CGFloat(len + e), chamferRadius: 0)
            g.materials = [material]
            let n = SCNNode(geometry: g)
            n.simdPosition = (a + b) / 2
            n.simdOrientation = simd_quatf(from: V3(0, 0, 1), to: (b - a) / len)
            root.addChildNode(n)
        }
        let flat = root.flattenedClone()
        flat.castsShadow = false
        return flat
    }

    /// Glass does not write depth, so SceneKit leaves it out of shadow maps. This invisible twin
    /// casts the shadow instead; it is drawn last so its depth hides nothing.
    static func shadowCaster(for geometry: SCNGeometry) -> SCNNode {
        let g = geometry.copy() as! SCNGeometry
        g.materials = [shadowOnlyCaster]
        let node = SCNNode(geometry: g)
        node.castsShadow = true
        node.renderingOrder = 1000
        return node
    }

    private static let shadowOnlyCaster: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.colorBufferWriteMask = []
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
