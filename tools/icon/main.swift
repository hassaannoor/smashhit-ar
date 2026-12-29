// Renders the app icon from the game's own crystal, shards and chrome ball (macOS only).
//   swiftc -O Sources/{Fracture,Visuals}.swift tools/icon/main.swift -o /tmp/icon && /tmp/icon Icon/icon_1024.png
// Cracks are random, so every run gives a slightly different icon.
import SceneKit
import AppKit
import simd

let size = 1024
let scene = SCNScene(), root = scene.rootNode

// Deep-space backdrop with a glow behind the crystal.
let ctx = Visuals.makeContext(size, size), space = CGColorSpaceCreateDeviceRGB()
let sky = CGGradient(colorsSpace: space, colors: [
    CGColor(red: 0.62, green: 0.16, blue: 0.5, alpha: 1), CGColor(red: 0.2, green: 0.06, blue: 0.36, alpha: 1),
    CGColor(red: 0.03, green: 0.02, blue: 0.12, alpha: 1)] as CFArray, locations: [0, 0.45, 1])!
let mid = CGPoint(x: 512, y: 512)
ctx.drawRadialGradient(sky, startCenter: mid, startRadius: 0, endCenter: mid, endRadius: 720, options: [.drawsAfterEndLocation])
scene.background.contents = ctx.makeImage()!

let envCtx = Visuals.makeContext(256, 128)
let env = CGGradient(colorsSpace: space, colors: [
    CGColor(red: 1, green: 1, blue: 1, alpha: 1), CGColor(red: 0.55, green: 0.6, blue: 0.8, alpha: 1),
    CGColor(red: 0.08, green: 0.04, blue: 0.16, alpha: 1), CGColor(red: 0.6, green: 0.2, blue: 0.5, alpha: 1)] as CFArray,
    locations: [0, 0.42, 0.52, 1])!
envCtx.drawLinearGradient(env, start: CGPoint(x: 0, y: 128), end: .zero, options: [])
scene.lightingEnvironment.contents = envCtx.makeImage()!
scene.lightingEnvironment.intensity = 1.0

let sun = SCNLight(); sun.type = .directional; sun.intensity = 900
let sunNode = SCNNode(); sunNode.light = sun; sunNode.eulerAngles = SCNVector3(-0.7, 0.5, 0); root.addChildNode(sunNode)

let glass = Visuals.makeGlass(deep: V3(0.0, 0.16, 0.62), ice: V3(0.05, 0.62, 0.95), baseAlpha: 0.72, glow: 0.35)
glass.writesToDepthBuffer = true   // near-solid facets read better at small sizes
glass.transparencyMode = .aOne
let edge = Visuals.neon(NSColor(red: 0.55, green: 0.95, blue: 1, alpha: 1), intensity: 0.6)

// A diamond bursting where the ball strikes its right shoulder.
let gem = ConvexMesh.octahedron(V3(0.8, 1.12, 0.8))
let impact = V3(0.3, 0.3, 0.35)
let turn = simd_quatf(angle: 0.45, axis: V3(0, 1, 0))
for piece in gem.fracture(impact: impact, direction: V3(-0.5, -0.3, -1), radial: 3, total: 10) {
    let c = piece.centroid, away = c - impact, d = simd_length(away)
    let local = piece.translated(by: -c)
    let n = SCNNode(geometry: local.geometry([glass]))
    n.simdPosition = turn.act(c + simd_normalize(away) * (0.07 + 0.15 / (0.3 + d)))
    n.simdOrientation = turn * simd_quatf(angle: .random(in: -0.16...0.16), axis: ConvexMesh.randomUnit())
    n.addChildNode(Visuals.edgeBars(local.edges, thickness: 0.02, material: edge))
    root.addChildNode(n)
}

let sphere = SCNSphere(radius: 0.27); sphere.segmentCount = 96; sphere.materials = [Visuals.chrome]
let ball = SCNNode(geometry: sphere); ball.simdPosition = V3(0.42, 0.36, 1.05); root.addChildNode(ball)

let cam = SCNCamera(); cam.fieldOfView = 34
cam.wantsHDR = true; cam.wantsExposureAdaptation = false
cam.bloomIntensity = 0.9; cam.bloomThreshold = 0.85; cam.bloomBlurRadius = 22
let camNode = SCNNode(); camNode.camera = cam; camNode.position = SCNVector3(0, 0, 5.1); root.addChildNode(camNode)

let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
r.scene = scene; r.pointOfView = camNode
let img = r.snapshot(atTime: 0, with: CGSize(width: size + 64, height: size + 64), antialiasingMode: .multisampling4X)
// Flatten: iOS icons must be opaque.
let out = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
out.draw(img.cgImage(forProposedRect: nil, context: nil, hints: nil)!, in: CGRect(x: -32, y: -32, width: size + 64, height: size + 64))   // crop the edge pixels
try! NSBitmapImageRep(cgImage: out.makeImage()!).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
