// Draws the app icon (an original design: a footswitch under a scope trace) and writes
// Resources/AppIcon.icns. Run from the project folder: swift scripts/make-icon.swift
import AppKit
import SwiftUI

let size: CGFloat = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824) // Apple's icon grid: 824 pt body, 100 pt margin

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray,
               locations: stops.map(\.0))!
}

func continuousRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

func circle(_ center: CGPoint, _ radius: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2), transform: nil)
}

/// Pixels per point of the size being drawn: shadows don't follow the context's scale.
var pixelScale: CGFloat = 1

extension CGContext {
    func shadow(_ dx: CGFloat = 0, _ dy: CGFloat = 0, blur: CGFloat, _ color: CGColor) {
        setShadow(offset: CGSize(width: dx * pixelScale, height: dy * pixelScale), blur: blur * pixelScale, color: color)
    }

    /// Fills `path` with a gradient running from `start` to `end`.
    func fill(_ path: CGPath, _ gradient: CGGradient, from start: CGPoint, to end: CGPoint) {
        saveGState()
        addPath(path)
        clip()
        drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }

    func fillRadial(_ path: CGPath, _ gradient: CGGradient, center: CGPoint, radius: CGFloat) {
        saveGState()
        addPath(path)
        clip()
        drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius,
                           options: [.drawsAfterEndLocation])
        restoreGState()
    }
}

func draw(_ ctx: CGContext) {
    // Top-left origin, y down.
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)

    let shape = continuousRect(body, radius: 185.4)

    // Drop shadow under the body.
    ctx.saveGState()
    ctx.shadow(0, -14, blur: 34, color(0x000000, 0.45))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x1A1C21))
    ctx.fillPath()
    ctx.restoreGState()

    // Enclosure: dark anodised metal, lit from above.
    ctx.fill(shape, gradient([(0, color(0x3C414D)), (0.45, color(0x23262D)), (1, color(0x111216))]),
             from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924))
    ctx.fill(shape, gradient([(0, color(0xFFFFFF, 0.10)), (0.35, color(0xFFFFFF, 0))]),
             from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924))
    ctx.saveGState()
    ctx.addPath(continuousRect(body.insetBy(dx: 2, dy: 2), radius: 183.4))
    ctx.setStrokeColor(color(0xFFFFFF, 0.10))
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()

    // Screen with a scope trace: the editor's half of the picture.
    let screen = CGRect(x: 178, y: 178, width: 668, height: 300)
    let screenPath = continuousRect(screen, radius: 64)
    ctx.saveGState()
    ctx.shadow(0, -3, blur: 2, color(0xFFFFFF, 0.10))
    ctx.addPath(screenPath)
    ctx.setFillColor(color(0x07080B))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.fill(screenPath, gradient([(0, color(0x10202A)), (1, color(0x07080B))]),
             from: CGPoint(x: 512, y: 178), to: CGPoint(x: 512, y: 478))

    ctx.saveGState()
    ctx.addPath(screenPath)
    ctx.clip()
    // Faint graticule.
    ctx.setStrokeColor(color(0x7FD8FF, 0.07))
    ctx.setLineWidth(3)
    for i in 1..<6 {
        let x = screen.minX + screen.width * CGFloat(i) / 6
        ctx.move(to: CGPoint(x: x, y: screen.minY)); ctx.addLine(to: CGPoint(x: x, y: screen.maxY))
    }
    for i in 1..<3 {
        let y = screen.minY + screen.height * CGFloat(i) / 3
        ctx.move(to: CGPoint(x: screen.minX, y: y)); ctx.addLine(to: CGPoint(x: screen.maxX, y: y))
    }
    ctx.strokePath()

    // A plucked note: a sharp attack that rings and dies away.
    let trace = CGMutablePath()
    let left = screen.minX + 40, right = screen.maxX - 40, mid = screen.midY
    for i in 0...600 {
        let t = CGFloat(i) / 600
        let envelope = min(t * 14, 1) * exp(-2.4 * t)
        let wave = 0.85 * sin(2 * .pi * 4.5 * t) + 0.15 * sin(2 * .pi * 9 * t)
        let point = CGPoint(x: left + (right - left) * t, y: mid - 112 * envelope * wave)
        if i == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
    }
    let traceColors = gradient([(0, color(0x3BE7FF)), (0.55, color(0x7C7BFF)), (1, color(0xFF4FA3))])
    // The glow is the shadow of the whole stroke, so it's drawn as one layer (a clip would cut it off).
    for (blur, alpha) in [(CGFloat(34), CGFloat(0.9)), (10, 0.8)] {
        ctx.saveGState()
        ctx.shadow(blur: blur, color(0x6F9BFF, alpha))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(trace)
        ctx.setLineWidth(15)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        ctx.drawLinearGradient(traceColors, start: CGPoint(x: left, y: 0), end: CGPoint(x: right, y: 0), options: [])
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
    // A bright core.
    ctx.saveGState()
    ctx.addPath(trace)
    ctx.setLineWidth(4)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(color(0xFFFFFF, 0.55))
    ctx.strokePath()
    ctx.restoreGState()
    // Glass sheen on the screen.
    ctx.fill(screenPath, gradient([(0, color(0xFFFFFF, 0.09)), (0.5, color(0xFFFFFF, 0))]),
             from: CGPoint(x: 512, y: 178), to: CGPoint(x: 512, y: 478))
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(screenPath)
    ctx.setStrokeColor(color(0x000000, 0.6))
    ctx.setLineWidth(4)
    ctx.strokePath()
    ctx.restoreGState()

    // The footswitch, lit: the pedal's half of the picture.
    let center = CGPoint(x: 512, y: 700)

    // LED ring.
    ctx.saveGState()
    ctx.shadow(blur: 40, color(0xFF3B2F, 0.95))
    ctx.addPath(circle(center, 152))
    ctx.setStrokeColor(color(0xFF4A3A))
    ctx.setLineWidth(20)
    ctx.strokePath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(circle(center, 152))
    ctx.setStrokeColor(color(0xFFB4A0, 0.9))
    ctx.setLineWidth(5)
    ctx.strokePath()
    ctx.restoreGState()

    // Bezel.
    ctx.fill(circle(center, 134), gradient([(0, color(0x0B0C0F)), (1, color(0x2C3038))]),
             from: CGPoint(x: center.x, y: center.y - 134), to: CGPoint(x: center.x, y: center.y + 134))

    // Hex nut.
    let nut = CGMutablePath()
    for k in 0..<6 {
        let angle = CGFloat(k) * .pi / 3 + .pi / 6
        let point = CGPoint(x: center.x + 112 * cos(angle), y: center.y + 112 * sin(angle))
        if k == 0 { nut.move(to: point) } else { nut.addLine(to: point) }
    }
    nut.closeSubpath()
    ctx.saveGState()
    ctx.shadow(0, -10, blur: 18, color(0x000000, 0.7))
    ctx.addPath(nut)
    ctx.setFillColor(color(0x8A9099))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.fill(nut, gradient([(0, color(0xE9EDF2)), (0.5, color(0x8E959F)), (1, color(0x4A4F57))]),
             from: CGPoint(x: center.x - 80, y: center.y - 110), to: CGPoint(x: center.x + 80, y: center.y + 110))

    // Knurled collar.
    ctx.fill(circle(center, 88), gradient([(0, color(0x5A606A)), (1, color(0x202329))]),
             from: CGPoint(x: center.x, y: center.y - 88), to: CGPoint(x: center.x, y: center.y + 88))
    ctx.saveGState()
    ctx.setStrokeColor(color(0x000000, 0.35))
    ctx.setLineWidth(3)
    for k in 0..<48 {
        let angle = CGFloat(k) * 2 * .pi / 48
        ctx.move(to: CGPoint(x: center.x + 74 * cos(angle), y: center.y + 74 * sin(angle)))
        ctx.addLine(to: CGPoint(x: center.x + 88 * cos(angle), y: center.y + 88 * sin(angle)))
    }
    ctx.strokePath()
    ctx.restoreGState()

    // Domed cap.
    ctx.saveGState()
    ctx.shadow(0, -6, blur: 10, color(0x000000, 0.6))
    ctx.addPath(circle(center, 68))
    ctx.setFillColor(color(0x9BA2AC))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.fillRadial(circle(center, 68),
                   gradient([(0, color(0xFFFFFF)), (0.35, color(0xC9CED6)), (0.8, color(0x6B717B)), (1, color(0x3E434A))]),
                   center: CGPoint(x: center.x - 22, y: center.y - 26), radius: 100)
}

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
let work = fm.temporaryDirectory.appendingPathComponent("hd500x-icon-\(getpid())")
let iconset = work.appendingPathComponent("AppIcon.iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    pixelScale = CGFloat(pixels) / size
    ctx.scaleBy(x: CGFloat(pixels) / size, y: CGFloat(pixels) / size)
    draw(ctx)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try render(points * scale).write(to: iconset.appendingPathComponent(name))
    }
}
let preview = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
if let preview { try render(1024).write(to: preview) }

let resources = root.appendingPathComponent("Resources")
try fm.createDirectory(at: resources, withIntermediateDirectories: true)
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try? fm.removeItem(at: work)
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print(resources.appendingPathComponent("AppIcon.icns").path)
