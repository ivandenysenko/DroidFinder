// Builds the app icon set from a square artwork on a plain white background.
// Usage: swift scripts/make-icon.swift <artwork.png> <AppIcon.appiconset dir> [--plate]
//   Removes the white background (keeping soft, anti-aliased edges), fits the artwork into Apple's
//   1024 icon grid and writes every size macOS needs (16…512 @1x/@2x) plus Contents.json.
//   --plate puts the artwork on a white rounded-square plate (macOS 26 shows unplated icons inside a grey plate).
import AppKit

let args = CommandLine.arguments
let srcPath = args[1], outDir = args[2], plate = args.contains("--plate")
let src = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: srcPath)))!
let w = src.pixelsWide, h = src.pixelsHigh

// MARK: Background removal — flood fill of near-white pixels from the border.
var rgba = [UInt8](repeating: 0, count: w * h * 4)
for y in 0..<h { for x in 0..<w {
    let c = src.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
    let i = (y * w + x) * 4
    rgba[i] = UInt8(c.redComponent * 255); rgba[i + 1] = UInt8(c.greenComponent * 255)
    rgba[i + 2] = UInt8(c.blueComponent * 255); rgba[i + 3] = UInt8(c.alphaComponent * 255)
}}
func minc(_ p: Int) -> Int { Int(min(rgba[p * 4], rgba[p * 4 + 1], rgba[p * 4 + 2])) }
var bg = [Bool](repeating: false, count: w * h)
var stack: [Int] = []
for x in 0..<w { stack.append(x); stack.append((h - 1) * w + x) }
for y in 0..<h { stack.append(y * w); stack.append(y * w + w - 1) }
while let p = stack.popLast() {
    if bg[p] || minc(p) < 200 { continue }
    bg[p] = true
    let x = p % w, y = p / w
    if x > 0 { stack.append(p - 1) }; if x < w - 1 { stack.append(p + 1) }
    if y > 0 { stack.append(p - w) }; if y < h - 1 { stack.append(p + w) }
}
// Alpha: background is transparent; its fringe (light pixels touching the art) gets partial alpha,
// and the white mixed into those pixels is removed so no light halo remains.
for p in 0..<(w * h) where bg[p] {
    let m = Double(minc(p))
    let a = max(0, min(1, (252 - m) / 52))      // 252+ → 0, 200 → 1
    let i = p * 4
    if a < 0.02 { rgba[i + 3] = 0; continue }
    for k in 0..<3 {
        let c = (Double(rgba[i + k]) - (1 - a) * 255) / a
        rgba[i + k] = UInt8(max(0, min(255, c.rounded())))
    }
    rgba[i + 3] = UInt8(a * 255)
}
// MARK: Make the green robot stand out.
// 1. Recolour: shift yellow-green towards a deeper green, weighted by how green and saturated a pixel is,
//    so highlights and edges change smoothly (no seams).
func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
var greenish = [Bool](repeating: false, count: w * h)
for p in 0..<(w * h) where rgba[p * 4 + 3] > 0 {
    let i = p * 4
    let c = NSColor(srgbRed: CGFloat(rgba[i]) / 255, green: CGFloat(rgba[i + 1]) / 255, blue: CGFloat(rgba[i + 2]) / 255, alpha: 1)
    var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, al: CGFloat = 0
    c.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &al)
    let hw = smoothstep(0.12, 0.17, Double(hue)) * (1 - smoothstep(0.38, 0.45, Double(hue)))
    let wgt = hw * smoothstep(0.10, 0.40, Double(sat))
    if wgt > 0.5 && rgba[i + 3] > 40 { greenish[p] = true }
    guard wgt > 0.001 else { continue }
    let n = NSColor(hue: hue + CGFloat(0.035 * wgt), saturation: min(1, sat * CGFloat(1 + 0.08 * wgt)),
                    brightness: bri * CGFloat(1 - 0.12 * wgt), alpha: 1).usingColorSpace(.sRGB)!
    rgba[i] = UInt8(n.redComponent * 255); rgba[i + 1] = UInt8(n.greenComponent * 255); rgba[i + 2] = UInt8(n.blueComponent * 255)
}
// 2. Robot silhouette: green pixels grown by a few px, plus everything they enclose (eyes, highlights).
var grown = greenish
for _ in 0..<3 {
    var next = grown
    for p in 0..<(w * h) where grown[p] {
        let x = p % w, y = p / w
        if x > 0 { next[p - 1] = true }; if x < w - 1 { next[p + 1] = true }
        if y > 0 { next[p - w] = true }; if y < h - 1 { next[p + w] = true }
    }
    grown = next
}
var exterior = [Bool](repeating: false, count: w * h)
var st: [Int] = []
for x in 0..<w { st.append(x); st.append((h - 1) * w + x) }
for y in 0..<h { st.append(y * w); st.append(y * w + w - 1) }
while let p = st.popLast() {
    if exterior[p] || grown[p] { continue }
    exterior[p] = true
    let x = p % w, y = p / w
    if x > 0 { st.append(p - 1) }; if x < w - 1 { st.append(p + 1) }
    if y > 0 { st.append(p - w) }; if y < h - 1 { st.append(p + w) }
}
// Keep only the robot's own pixels (grown ring pixels that are background/folder stay out).
var robotPx = [UInt8](repeating: 0, count: w * h * 4)
for p in 0..<(w * h) where !exterior[p] {
    let i = p * 4, r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
    let folder = b > r + 40 && b > g + 10
    if folder || bg[p] && !greenish[p] && rgba[i + 3] < 40 { continue }
    for k in 0..<4 { robotPx[i + k] = rgba[i + k] }
}

// Premultiplied CGImage of the cut-out.
var pm = rgba
for p in 0..<(w * h) { let a = Double(pm[p * 4 + 3]) / 255; for k in 0..<3 { pm[p * 4 + k] = UInt8(Double(pm[p * 4 + k]) * a) } }
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let cut = CGContext(data: &pm, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
for p in 0..<(w * h) { let a = Double(robotPx[p * 4 + 3]) / 255; for k in 0..<3 { robotPx[p * 4 + k] = UInt8(Double(robotPx[p * 4 + k]) * a) } }
let robotCut = CGContext(data: &robotPx, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!

// Bounding box of the visible art.
var minX = w, minY = h, maxX = 0, maxY = 0
for y in 0..<h { for x in 0..<w where rgba[(y * w + x) * 4 + 3] > 8 {
    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
}}
let box = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)   // top-left origin
let art = cut.cropping(to: box)!
let robotArt = robotCut.cropping(to: box)!
if ProcessInfo.processInfo.environment["ICON_DEBUG"] != nil {
    try! NSBitmapImageRep(cgImage: robotArt).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(outDir)/../robot-layer.png"))
}

// MARK: Master 1024 icon on Apple's grid.
func master() -> CGImage {
    let S = 1024
    let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    var area = CGRect(x: 100, y: 100, width: 824, height: 824)          // icon body per the macOS template
    if plate {
        let path = CGPath(roundedRect: area, cornerWidth: 185, cornerHeight: 185, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.30))
        ctx.addPath(path); ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState(); ctx.addPath(path); ctx.clip()
        let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                                                    CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
        ctx.restoreGState()
        area = area.insetBy(dx: 104, dy: 104)
    }
    // Fit the art into the area, centred, with a soft drop shadow like system folder icons.
    let s = min(area.width / box.width, area.height / box.height)
    let dw = box.width * s, dh = box.height * s
    let r = CGRect(x: area.midX - dw / 2, y: area.midY - dh / 2 - (plate ? 6 : 0), width: dw, height: dh)
    ctx.setShadow(offset: CGSize(width: 0, height: plate ? -6 : -12), blur: plate ? 14 : 24, color: CGColor(gray: 0, alpha: 0.28))
    ctx.draw(art, in: r)
    // Robot again on top, with a dark-green glow so it separates from the white plate and the blue folder.
    ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 14, color: CGColor(srgbRed: 0.04, green: 0.26, blue: 0.06, alpha: 0.9))
    ctx.draw(robotArt, in: r)
    ctx.setShadow(offset: .zero, blur: 4, color: CGColor(srgbRed: 0.04, green: 0.26, blue: 0.06, alpha: 0.8))   // crisp rim
    ctx.draw(robotArt, in: r)
    return ctx.makeImage()!
}
let big = master()

// MARK: Export all sizes.
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
func png(_ img: CGImage, _ px: Int, _ name: String) {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: px, height: px))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
}
var images: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        png(big, pt * scale, name)
        images.append(#"    { "idiom" : "mac", "size" : "\#(pt)x\#(pt)", "scale" : "\#(scale)x", "filename" : "\#(name)" }"#)
    }
}
let json = "{\n  \"images\" : [\n" + images.joined(separator: ",\n") + "\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
try! json.write(toFile: "\(outDir)/Contents.json", atomically: true, encoding: .utf8)
print("ok", box)
