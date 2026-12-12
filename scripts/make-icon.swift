#!/usr/bin/env swift
// Renders Resources/AppIcon.icns and docs/icon.png from original HeadPilot vector artwork.
// (No SF Symbols — Apple's license doesn't allow them in app icons.)
// Usage: swift scripts/make-icon.swift [repo-root]
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func draw(in s: CGFloat) {
    let inset = s * 100 / 1024
    let tile = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = tile.width * 0.225
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)

    // Deep obsidian-to-indigo studio background with drop shadow
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0x000000, 0.42)
    shadow.shadowBlurRadius = s * 0.028
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.014)
    shadow.set()
    color(0x0F1326).setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    tilePath.addClip()
    NSGradient(colors: [color(0x16214A), color(0x1E1B4B), color(0x111322)])?.draw(in: tile, angle: -55)

    // Subtle glowing radial aurora behind the headset/cursor
    if let glow = NSGradient(colors: [color(0x38BDF8, 0.26), color(0x6366F1, 0.14), color(0x0F1326, 0.0)]) {
        let center = NSPoint(x: tile.minX + tile.width * 0.42, y: tile.minY + tile.height * 0.56)
        glow.draw(fromCenter: center, radius: 0, toCenter: center, radius: tile.width * 0.62, options: [])
    }
    // Soft top glass sheen
    NSGradient(colors: [color(0xFFFFFF, 0.14), color(0xFFFFFF, 0.0)])?
        .draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Crisp hairline inner border
    tilePath.lineWidth = max(1, s * 0.004)
    color(0xFFFFFF, 0.12).setStroke()
    tilePath.stroke()

    let u = tile.width
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: tile.minX + x * u, y: tile.minY + y * u) }

    // Motion orbital arcs symbolizing 3-axis head tracking
    for (idx, (rad, alpha, width, start, end)) in [
        (0.30, 0.72, 0.024, 118.0, 232.0),
        (0.39, 0.36, 0.018, 128.0, 222.0),
    ].enumerated() {
        let arc = NSBezierPath()
        let center = p(0.45, 0.54)
        arc.appendArc(withCenter: center, radius: rad * u, startAngle: start, endAngle: end)
        arc.lineWidth = width * u
        arc.lineCapStyle = .round
        (idx == 0 ? color(0x38BDF8, alpha) : color(0x818CF8, alpha)).setStroke()
        arc.stroke()
    }

    let objectShadow = NSShadow()
    objectShadow.shadowColor = color(0x050714, 0.58)
    objectShadow.shadowBlurRadius = s * 0.036
    objectShadow.shadowOffset = NSSize(width: 0, height: -s * 0.018)

    // Sleek stemless XM5-style earbud silhouette
    // Memory-foam eartip angled left/inward
    let tipRect = NSRect(x: p(0.16, 0.43).x, y: p(0.16, 0.43).y, width: 0.17 * u, height: 0.15 * u)
    let tipPath = NSBezierPath(ovalIn: tipRect)
    NSGraphicsContext.saveGraphicsState()
    objectShadow.set()
    NSGradient(colors: [color(0x3B3E4A), color(0x1E2028)])?.draw(in: tipPath, angle: -70)
    NSGraphicsContext.restoreGraphicsState()

    // Ergonomic stemless charcoal acoustic shell
    let shellRect = NSRect(x: p(0.24, 0.33).x, y: p(0.24, 0.33).y, width: 0.42 * u, height: 0.38 * u)
    let shellPath = NSBezierPath(roundedRect: shellRect, xRadius: 0.19 * u, yRadius: 0.19 * u)
    NSGraphicsContext.saveGraphicsState()
    objectShadow.set()
    NSGradient(colors: [color(0x434754), color(0x23262F), color(0x16181F)])?.draw(in: shellPath, angle: -65)
    NSGraphicsContext.restoreGraphicsState()

    shellPath.lineWidth = max(1, 0.008 * u)
    color(0xFFFFFF, 0.14).setStroke()
    shellPath.stroke()

    // Chamfered outer matte touch pad
    let faceRect = NSRect(x: p(0.32, 0.38).x, y: p(0.32, 0.38).y, width: 0.27 * u, height: 0.28 * u)
    let facePath = NSBezierPath(ovalIn: faceRect)
    NSGradient(colors: [color(0x2B2E38), color(0x181A22)])?.draw(in: facePath, angle: -65)
    facePath.lineWidth = 0.012 * u
    color(0xC7B299, 0.85).setStroke() // subtle warm champagne/titanium ring
    facePath.stroke()

    // Acoustic vent pill
    let ventRect = NSRect(x: p(0.415, 0.56).x, y: p(0.415, 0.56).y, width: 0.08 * u, height: 0.024 * u)
    let vent = NSBezierPath(roundedRect: ventRect, xRadius: 0.012 * u, yRadius: 0.012 * u)
    color(0xC7B299, 0.9).setFill()
    vent.fill()

    // Crisp pointer arrow overlapping bottom-right corner of the earbud
    let ax: CGFloat = 0.54
    let ay: CGFloat = 0.46
    let sc: CGFloat = 0.33
    func a(_ x: CGFloat, _ y: CGFloat) -> NSPoint { p(ax + x * sc, ay - y * sc) }
    let arrow = NSBezierPath()
    arrow.move(to: a(0, 0))
    arrow.line(to: a(0, 1.0))
    arrow.line(to: a(0.26, 0.78))
    arrow.line(to: a(0.43, 1.15))
    arrow.line(to: a(0.60, 1.08))
    arrow.line(to: a(0.43, 0.71))
    arrow.line(to: a(0.75, 0.71))
    arrow.close()
    arrow.lineJoinStyle = .round

    NSGraphicsContext.saveGraphicsState()
    objectShadow.set()
    color(0xFFFFFF).setFill()
    arrow.fill()
    NSGraphicsContext.restoreGraphicsState()
    arrow.lineWidth = 0.022 * u
    color(0x0F1326).setStroke()
    arrow.stroke()
}

func render(_ px: Int) throws -> Data {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "MakeIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(in: CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "MakeIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    return png
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let docs = root.appendingPathComponent("docs")
try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
try render(512).write(to: docs.appendingPathComponent("icon.png"))

let out = root.appendingPathComponent("Resources/AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "Wrote \(out.path)" : "iconutil failed")
exit(task.terminationStatus)
