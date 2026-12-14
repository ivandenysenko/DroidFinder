// Renders the promo's title cards and caption overlays (1920×1080 PNG).
// Usage: swift cards.swift <out dir>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let W = 1920, H = 1080
let green = NSColor(srgbRed: 0.24, green: 0.86, blue: 0.52, alpha: 1)

func render(_ name: String, opaque: Bool, _ draw: (CGContext) -> Void) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = g
    if opaque { background(g.cgContext) }
    draw(g.cgContext)
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
}

/// Same backdrop as the in-app recorder.
func background(_ ctx: CGContext) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.07, green: 0.09, blue: 0.20, alpha: 1),
                                                CGColor(srgbRed: 0.10, green: 0.06, blue: 0.22, alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: W, y: H), options: [])
    for (x, y, r, c) in [(0.18, 0.85, 0.55, CGColor(srgbRed: 0.20, green: 0.75, blue: 0.45, alpha: 0.30)),
                         (0.85, 0.15, 0.60, CGColor(srgbRed: 0.30, green: 0.40, blue: 1.0, alpha: 0.30))] {
        let rg = CGGradient(colorsSpace: cs, colors: [c, c.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
        let p = CGPoint(x: CGFloat(x) * CGFloat(W), y: CGFloat(y) * CGFloat(H))
        ctx.drawRadialGradient(rg, startCenter: p, startRadius: 0, endCenter: p, endRadius: CGFloat(r) * CGFloat(W), options: [])
    }
}

func text(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor = .white, centerY: CGFloat, kern: CGFloat = 0) {
    let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .kern: kern]
    let str = NSAttributedString(string: s, attributes: a)
    let sz = str.size()
    str.draw(at: NSPoint(x: (CGFloat(W) - sz.width) / 2, y: centerY - sz.height / 2))
}

/// App emblem: a rounded tile with a phone and a folder.
func emblem(center: CGPoint, size: CGFloat) {
    let r = NSRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
    let tile = NSBezierPath(roundedRect: r, xRadius: size * 0.23, yRadius: size * 0.23)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowBlurRadius = 40; sh.shadowOffset = NSSize(width: 0, height: -14); sh.shadowColor = NSColor.black.withAlphaComponent(0.5); sh.set()
    NSGradient(starting: NSColor(srgbRed: 0.20, green: 0.80, blue: 0.50, alpha: 1), ending: NSColor(srgbRed: 0.10, green: 0.45, blue: 0.75, alpha: 1))!
        .draw(in: tile, angle: -60)
    NSGraphicsContext.restoreGraphicsState()
    let cfg = NSImage.SymbolConfiguration(pointSize: size * 0.40, weight: .medium).applying(.init(paletteColors: [.white]))
    if let folder = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        folder.draw(in: NSRect(x: r.minX + size * 0.14, y: r.minY + size * 0.20, width: folder.size.width, height: folder.size.height),
                    from: .zero, operation: .sourceOver, fraction: 0.95)
    }
    let pcfg = NSImage.SymbolConfiguration(pointSize: size * 0.34, weight: .semibold).applying(.init(paletteColors: [NSColor(srgbRed: 0.08, green: 0.12, blue: 0.22, alpha: 1)]))
    if let phone = NSImage(systemSymbolName: "smartphone", accessibilityDescription: nil)?.withSymbolConfiguration(pcfg) {
        phone.draw(in: NSRect(x: r.maxX - size * 0.18 - phone.size.width, y: r.minY + size * 0.30, width: phone.size.width, height: phone.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1)
    }
}

render("intro", opaque: true) { _ in
    emblem(center: CGPoint(x: W / 2, y: 650), size: 220)
    text("DroidFinder", size: 112, weight: .bold, centerY: 430, kern: -1)
    text("Your Android phone, Finder-style on your Mac", size: 40, weight: .regular, color: NSColor.white.withAlphaComponent(0.75), centerY: 330)
}

render("outro", opaque: true) { _ in
    emblem(center: CGPoint(x: W / 2, y: 720), size: 170)
    text("DroidFinder", size: 104, weight: .bold, centerY: 540, kern: -1)
    text("USB · Wi-Fi · MTP   —   several phones at once", size: 38, weight: .medium, color: green, centerY: 445)
    text("A native macOS app for your Android phones", size: 32, weight: .regular, color: NSColor.white.withAlphaComponent(0.7), centerY: 380)
}

let captions = [
    "Browse your Android phone like Finder",
    "Thumbnails for photos and videos · Quick Look with Space",
    "Search the whole phone in a second",
    "Copy to and from your Mac with live progress",
    "Several phones at once — each in its own window",
    "Move files from phone to phone",
]
for (i, c) in captions.enumerated() {
    render("cap\(i + 1)", opaque: false) { ctx in
        let font = NSFont.systemFont(ofSize: 38, weight: .semibold)
        let str = NSAttributedString(string: c, attributes: [.font: font, .foregroundColor: NSColor.white])
        let sz = str.size()
        let pill = NSRect(x: (CGFloat(W) - sz.width) / 2 - 38, y: 26, width: sz.width + 76, height: 74)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowBlurRadius = 24; sh.shadowOffset = NSSize(width: 0, height: -6); sh.shadowColor = NSColor.black.withAlphaComponent(0.55); sh.set()
        NSColor(srgbRed: 0.06, green: 0.07, blue: 0.13, alpha: 0.88).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 37, yRadius: 37).fill()
        NSGraphicsContext.restoreGraphicsState()
        green.setFill()
        NSBezierPath(ovalIn: NSRect(x: pill.minX + 22, y: pill.midY - 6, width: 12, height: 12)).fill()
        str.draw(at: NSPoint(x: pill.minX + 46, y: pill.midY - sz.height / 2))
        _ = ctx
    }
}
print("ok")
