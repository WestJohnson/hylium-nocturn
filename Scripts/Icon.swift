import AppKit

// Load the sidebar master only for the Blood edition. Redraw its vectors at
// each backing scale instead of reusing a cached 240px representation.
private enum Hylium {
    static let crest: NSImage = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Resources/Hylium.svg")
        guard let image = NSImage(contentsOf: url) else { fatalError("Cannot load \(url.path)") }
        image.cacheMode = .never
        return image
    }()
}

// Top-left coordinates on the 1024px master. Quartz shadows use device pixels.
func drawHylium(in ctx: CGContext, pixels: Int) {
    let scale = CGFloat(pixels) / 1024
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)

    func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }
    func gradient(_ colors: [CGColor]) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    }
    func sweep(_ colors: [Int], from: CGPoint, to: CGPoint) {
        ctx.drawLinearGradient(gradient(colors.map { color($0) }), start: from, end: to,
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    func light(_ point: CGPoint, _ radius: CGFloat, _ rgb: Int, _ strength: CGFloat) {
        let ramp = gradient([color(rgb, strength), color(rgb, strength * 0.32), color(rgb, 0)])
        ctx.drawRadialGradient(ramp, startCenter: point, startRadius: 0, endCenter: point, endRadius: radius, options: [])
    }
    func clip(_ path: CGPath) {
        ctx.addPath(path)
        ctx.clip()
    }
    func shadow(_ path: CGPath, drop: CGFloat, blur: CGFloat, opacity: CGFloat) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -drop * scale), blur: blur * scale, color: color(0x030106, opacity))
        ctx.setFillColor(color(0x0b090e))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // A continuous corner carries the highlight smoothly into the shoulders.
    let tile = CGMutablePath()
    tile.move(to: CGPoint(x: 368, y: 96))
    tile.addLine(to: CGPoint(x: 656, y: 96))
    tile.addCurve(to: CGPoint(x: 928, y: 368), control1: CGPoint(x: 865, y: 96), control2: CGPoint(x: 928, y: 159))
    tile.addLine(to: CGPoint(x: 928, y: 656))
    tile.addCurve(to: CGPoint(x: 656, y: 928), control1: CGPoint(x: 928, y: 865), control2: CGPoint(x: 865, y: 928))
    tile.addLine(to: CGPoint(x: 368, y: 928))
    tile.addCurve(to: CGPoint(x: 96, y: 656), control1: CGPoint(x: 159, y: 928), control2: CGPoint(x: 96, y: 865))
    tile.addLine(to: CGPoint(x: 96, y: 368))
    tile.addCurve(to: CGPoint(x: 368, y: 96), control1: CGPoint(x: 96, y: 159), control2: CGPoint(x: 159, y: 96))
    tile.closeSubpath()
    shadow(tile, drop: 18, blur: 30, opacity: 0.42)
    clip(tile)
    sweep([0x251e2b, 0x100d16, 0x07060b], from: CGPoint(x: 340, y: 96), to: CGPoint(x: 640, y: 928))
    light(CGPoint(x: 215, y: 135), 430, 0x9289a8, 0.25)
    light(CGPoint(x: 800, y: 830), 480, 0x87203c, 0.18)

    // A backlit eclipse behind the shoulders, fading into the obsidian below.
    let moon = CGPoint(x: 512, y: 464)
    let corona = gradient([color(0xf21a46, 0.51), color(0xb10733, 0.19), color(0x880525, 0.07), color(0x730321, 0)])
    ctx.drawRadialGradient(corona, startCenter: moon, startRadius: 281,
                           endCenter: moon, endRadius: 404, options: [])
    ctx.saveGState()
    let disc = CGRect(x: 230, y: 182, width: 564, height: 564)
    clip(CGPath(ellipseIn: disc, transform: nil))
    sweep([0x87102c, 0x380d20, 0x140a13, 0x09070e], from: CGPoint(x: 512, y: 182), to: CGPoint(x: 512, y: 560))
    ctx.setLineWidth(7)
    ctx.setStrokeColor(color(0xff5a66, 0.72))
    ctx.strokeEllipse(in: disc)
    ctx.restoreGState()
    ctx.drawLinearGradient(gradient([color(0x0b080f, 0), color(0x0b080f, 0.96)]),
                           start: CGPoint(x: 512, y: 390), end: CGPoint(x: 512, y: 755), options: [.drawsAfterEndLocation])
    light(CGPoint(x: 512, y: 686), 212, 0xd70632, 0.37)

    // Polished lip: cool skylight at the top, reflected garnet along the base.
    ctx.saveGState()
    ctx.setLineWidth(max(11, 1 / scale))
    ctx.addPath(tile)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    sweep([0x867482, 0x322c3b, 0x201922, 0x503240], from: CGPoint(x: 430, y: 96), to: CGPoint(x: 590, y: 928))
    light(CGPoint(x: 237, y: 112), 195, 0xfdf6ff, 0.84)
    light(CGPoint(x: 858, y: 825), 270, 0xfe5578, 0.53)
    ctx.restoreGState()

    // AppKit draws upright with its native bottom-left origin. Cast one shadow
    // from the silhouette, not one per polished facet of the SVG.
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setShadow(offset: CGSize(width: 0, height: -13 * scale), blur: 17 * scale, color: color(0x030106, 0.94))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    Hylium.crest.draw(in: NSRect(x: 140, y: 202, width: 744, height: 620), from: .zero, operation: .sourceOver, fraction: 1)
    ctx.endTransparencyLayer()
}

let pastel = CommandLine.arguments.contains("--pastel")
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = points * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: CGFloat(n)/1024, y: CGFloat(n)/1024)
        if pastel {
            drawHylium(in: ctx, pixels: n)
        } else {
            let shape = NSBezierPath(roundedRect: NSRect(x: 84, y: 84, width: 856, height: 856), xRadius: 200, yRadius: 200)
            NSGradient(starting: NSColor(srgbRed: 0.20, green: 0.18, blue: 0.155, alpha: 1),
                       ending: NSColor(srgbRed: 0.085, green: 0.078, blue: 0.07, alpha: 1))!.draw(in: shape, angle: -90)
            NSColor(srgbRed: 0.40, green: 0.34, blue: 0.29, alpha: 1).setStroke()
            shape.lineWidth = 7
            shape.stroke()
            let shades: [NSColor] = [
                NSColor(srgbRed: 0.91, green: 0.55, blue: 0.36, alpha: 1),
                NSColor(srgbRed: 1, green: 0.655, blue: 0.475, alpha: 1),
                NSColor(srgbRed: 1, green: 0.816, blue: 0.612, alpha: 1)
            ]
            for (i, height) in [0.44, 0.72, 1.0].enumerated() {
                let x = 199 + CGFloat(i) * 0.31 * 626
                let top = 267 + 490 * height
                let tilt = 626 * 0.18 * height
                let bar = NSBezierPath()
                bar.move(to: NSPoint(x: x, y: 267))
                bar.line(to: NSPoint(x: x + 125, y: 267))
                bar.line(to: NSPoint(x: x + 125 + tilt, y: top))
                bar.line(to: NSPoint(x: x + tilt, y: top))
                bar.close()
                shades[i].setFill()
                bar.fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        let file = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(file))
    }
}