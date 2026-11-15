// Shared look-and-feel: glass blocks, glowing edges, tracking grid, shatter sparks.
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

    // MARK: Glass

    /// Fresnel glass: nearly clear when looked at head-on, bright and reflective at grazing angles.
    static let glassSurfaceShader = """
    #pragma transparent
    #pragma body
    float3 n = normalize(_surface.normal);
    float3 v = normalize(_surface.view);
    float ndv = abs(dot(n, v));
    float fres = pow(1.0 - ndv, 2.2);
    float a = mix(0.18, 0.92, fres);
    _surface.transparent = float4(a, a, a, a);
    _surface.emission.rgb += float3(0.45, 0.8, 1.0) * fres * 0.45;
    """

    static func glassMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = PColor(red: 0.6, green: 0.85, blue: 0.95, alpha: 1)
        m.metalness.contents = 0.0
        m.roughness.contents = 0.03
        m.transparencyMode = .dualLayer
        m.writesToDepthBuffer = false
        m.shaderModifiers = [.surface: glassSurfaceShader]
        return m
    }

    static let edgeMaterial: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = PColor(red: 0.85, green: 0.97, blue: 1.0, alpha: 0.85)
        m.blendMode = .add
        m.writesToDepthBuffer = false
        return m
    }()

    /// A glass block (box) with bright edges, centered at the node's origin.
    static func glassBlock(width w: Float, height h: Float, depth d: Float) -> SCNNode {
        let box = SCNBox(width: CGFloat(w), height: CGFloat(h), length: CGFloat(d), chamferRadius: 0.006)
        box.materials = [glassMaterial()]
        let node = SCNNode(geometry: box)
        node.addChildNode(edgeFrame(width: w, height: h, depth: d))
        return node
    }

    static func edgeFrame(width w: Float, height h: Float, depth d: Float, thickness e: Float = 0.005) -> SCNNode {
        let frame = SCNNode()
        let hx = w / 2, hy = h / 2, hz = d / 2
        func bar(_ sx: Float, _ sy: Float, _ sz: Float, _ p: SIMD3<Float>) {
            let g = SCNBox(width: CGFloat(sx), height: CGFloat(sy), length: CGFloat(sz), chamferRadius: 0)
            g.materials = [edgeMaterial]
            let n = SCNNode(geometry: g)
            n.simdPosition = p
            frame.addChildNode(n)
        }
        for y in [-hy, hy] { for z in [-hz, hz] { bar(w, e, e, [0, y, z]) } }
        for x in [-hx, hx] { for z in [-hz, hz] { bar(e, h, e, [x, 0, z]) } }
        for x in [-hx, hx] { for y in [-hy, hy] { bar(e, e, d, [x, y, 0]) } }
        return frame
    }

    // MARK: Tracking grid

    static let gridCell: Float = 0.2  // metres per grid square

    static let gridImage: CGImage = {
        let s = 256
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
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

    // MARK: Sparks

    static let sparkImage: CGImage = {
        let s = 64
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colors = [CGColor(red: 1, green: 1, blue: 1, alpha: 1),
                      CGColor(red: 0.5, green: 0.9, blue: 1, alpha: 0.5),
                      CGColor(red: 0.3, green: 0.8, blue: 1, alpha: 0)] as CFArray
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.3, 1])!
        let c = CGPoint(x: s / 2, y: s / 2)
        ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(s / 2), options: [])
        return ctx.makeImage()!
    }()

    static func shatterSparks(in shape: SCNGeometry) -> SCNParticleSystem {
        let ps = SCNParticleSystem()
        ps.loops = false
        ps.birthRate = 3000
        ps.emissionDuration = 0.04
        ps.emitterShape = shape
        ps.birthLocation = .volume
        ps.particleLifeSpan = 0.6
        ps.particleLifeSpanVariation = 0.4
        ps.particleVelocity = 1.4
        ps.particleVelocityVariation = 1.0
        ps.spreadingAngle = 180
        ps.particleSize = 0.012
        ps.particleSizeVariation = 0.008
        ps.particleImage = sparkImage
        ps.particleColor = PColor(red: 0.75, green: 0.95, blue: 1, alpha: 1)
        ps.blendMode = .additive
        ps.isAffectedByGravity = true
        ps.isLightingEnabled = false
        let fade = CAKeyframeAnimation()
        fade.values = [1.0, 1.0, 0.0]
        fade.keyTimes = [0, 0.6, 1]
        ps.propertyControllers = [.opacity: SCNParticlePropertyController(animation: fade)]
        return ps
    }
}
