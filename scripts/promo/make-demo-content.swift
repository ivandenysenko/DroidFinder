// Generates the demo phones for the promo recording: procedural landscape photos, PDFs and text files.
// Usage: swift make-demo-content.swift <demo root>   (videos and audio are added by make-demo-content.sh)
import AppKit
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let fm = FileManager.default
var rng = SystemRandomNumberGenerator()
struct Seeded: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s }
}

func dir(_ p: String) -> URL {
    let u = root.appendingPathComponent(p)
    try? fm.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

func setDate(_ u: URL, _ d: Date) { try? fm.setAttributes([.modificationDate: d], ofItemAtPath: u.path) }

func date(_ s: String) -> Date {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; f.timeZone = .current
    return f.date(from: s)!
}

struct Palette { let skyTop, skyBottom, sun: NSColor; let layers: [NSColor]; let night: Bool; let water: Bool }
func c(_ h: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1)
}
let palettes: [Palette] = [
    Palette(skyTop: c(0x1d2b64), skyBottom: c(0xf8cdda), sun: c(0xfff1c1), layers: [c(0x8a6f9e), c(0x5b4a7a), c(0x352c52), c(0x1b1734)], night: false, water: true),
    Palette(skyTop: c(0x0b486b), skyBottom: c(0xf56217), sun: c(0xffe08a), layers: [c(0xb5533c), c(0x7c3228), c(0x47201f), c(0x1f0f12)], night: false, water: false),
    Palette(skyTop: c(0x56ccf2), skyBottom: c(0xe0f4ff), sun: c(0xffffff), layers: [c(0x7fb7a4), c(0x4f8f78), c(0x2f6650), c(0x173d2e)], night: false, water: true),
    Palette(skyTop: c(0x020111), skyBottom: c(0x20202c), sun: c(0xe8f0ff), layers: [c(0x2c3e50), c(0x1f2d3a), c(0x141e27), c(0x0a0f14)], night: true, water: false),
    Palette(skyTop: c(0x355c7d), skyBottom: c(0xf67280), sun: c(0xffd3b6), layers: [c(0xc06c84), c(0x6c5b7b), c(0x3e3a5e), c(0x1f1d33)], night: false, water: true),
    Palette(skyTop: c(0x83a4d4), skyBottom: c(0xfdfbfb), sun: c(0xfffbe6), layers: [c(0xe8e8f0), c(0xb8c4d6), c(0x7b8ca8), c(0x3e4a63)], night: false, water: false),
    Palette(skyTop: c(0x0f2027), skyBottom: c(0x2c5364), sun: c(0x9ef0c8), layers: [c(0x2d6a4f), c(0x1b4332), c(0x123026), c(0x081c15)], night: true, water: true),
    Palette(skyTop: c(0xff7e5f), skyBottom: c(0xfeb47b), sun: c(0xfff6d5), layers: [c(0xd9895b), c(0xa65d3f), c(0x6e3a2a), c(0x3a1d17)], night: false, water: false),
]

/// A layered-mountain landscape.
func landscape(_ p: Palette, seed: UInt64, w: Int = 2400, h: Int = 1800) -> CGImage {
    var g = Seeded(s: seed)
    func r(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &g) }
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let W = CGFloat(w), H = CGFloat(h)
    let horizon = H * CGFloat(p.water ? r(0.36, 0.44) : 0.0)
    let sky = CGGradient(colorsSpace: cs, colors: [p.skyBottom.cgColor, p.skyTop.cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: horizon), end: CGPoint(x: 0, y: H), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    if p.night {
        for _ in 0..<500 {
            let s = CGFloat(r(0.8, 3.2))
            ctx.setFillColor(NSColor.white.withAlphaComponent(r(0.3, 0.95)).cgColor)
            ctx.fillEllipse(in: CGRect(x: r(0, Double(W)), y: r(Double(H) * 0.35, Double(H)), width: s, height: s))
        }
    }
    let sun = CGPoint(x: W * CGFloat(r(0.25, 0.75)), y: horizon + (H - horizon) * CGFloat(r(0.35, 0.65)))
    let glow = CGGradient(colorsSpace: cs, colors: [p.sun.withAlphaComponent(0.9).cgColor, p.sun.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: sun, startRadius: 0, endCenter: sun, endRadius: W * 0.42, options: [])
    ctx.setFillColor(p.sun.cgColor)
    let sr = W * CGFloat(p.night ? 0.035 : 0.055)
    ctx.fillEllipse(in: CGRect(x: sun.x - sr, y: sun.y - sr, width: sr * 2, height: sr * 2))

    for (i, col) in p.layers.enumerated() {
        let base = horizon + (H - horizon) * CGFloat(0.42 - Double(i) * 0.11)
        let amp = Double(H) * (0.13 - Double(i) * 0.018)
        let waves = (0..<4).map { _ in (r(1, 6) * Double.pi * 2 / Double(W), r(0, 6.28), r(0.2, 1)) }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: horizon - 1))
        var x: CGFloat = 0
        while x <= W + 8 {
            var y = 0.0
            for (f, ph, a) in waves { y += sin(Double(x) * f + ph) * a }
            y += sin(Double(x) * 0.031 + Double(i)) * 0.06
            path.addLine(to: CGPoint(x: x, y: base + CGFloat(y / 2.4 * amp)))
            x += 8
        }
        path.addLine(to: CGPoint(x: W, y: horizon - 1))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.setFillColor(col.cgColor)
        ctx.fillPath()
    }
    if p.water {
        // Reflection: mirror the scene above the horizon, darkened.
        let above = ctx.makeImage()!.cropping(to: CGRect(x: 0, y: 0, width: w, height: h - Int(horizon)))!
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: W, height: horizon))
        ctx.translateBy(x: 0, y: horizon)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAlpha(0.75)
        ctx.draw(above, in: CGRect(x: 0, y: 0, width: W, height: H - horizon))
        ctx.restoreGState()
        ctx.setFillColor(p.layers.last!.withAlphaComponent(0.35).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: horizon))
        for _ in 0..<140 {
            ctx.setFillColor(NSColor.white.withAlphaComponent(r(0.04, 0.16)).cgColor)
            let y = r(0, Double(horizon)), lw = r(40, 260)
            ctx.fill(CGRect(x: r(0, Double(W)), y: y, width: lw, height: r(1.5, 4)))
        }
    }
    return ctx.makeImage()!
}

func writeImage(_ img: CGImage, _ url: URL, _ type: UTType = .jpeg) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
    CGImageDestinationFinalize(d)
}

func pdf(_ url: URL, title: String, lines: [String]) {
    var box = CGRect(x: 0, y: 0, width: 595, height: 842)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSColor(srgbRed: 0.16, green: 0.55, blue: 0.38, alpha: 1).setFill()
    NSRect(x: 0, y: 760, width: 595, height: 82).fill()
    (title as NSString).draw(at: NSPoint(x: 48, y: 788), withAttributes: [.font: NSFont.systemFont(ofSize: 28, weight: .bold), .foregroundColor: NSColor.white])
    var y: CGFloat = 700
    for l in lines {
        (l as NSString).draw(at: NSPoint(x: 48, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.darkGray])
        y -= 30
    }
    ctx.endPDFPage()
    ctx.closePDF()
}

// MARK: Phone 1 — Pixel 9 Pro
let p1 = "phone1"
for d in ["Alarms", "Android/data", "Android/media", "Notifications", "Podcasts", "Recordings", "Ringtones", "Movies", "Music", "Documents", "Download", "Pictures/Screenshots", "DCIM/Camera"] {
    _ = dir("\(p1)/\(d)")
}
let thumbs = dir("thumbs")
let cam = dir("\(p1)/DCIM/Camera")
var day = date("2026-11-02 08:14")
for i in 0..<18 {
    let pal = palettes[i % palettes.count]
    let img = landscape(pal, seed: UInt64(1000 + i * 7919))
    let name = String(format: "PXL_202611%02d_%02d%02d%02d%03d.jpg", 2 + i * 2 % 28, 7 + i % 12, (i * 13) % 60, (i * 29) % 60, (i * 137) % 1000)
    let u = cam.appendingPathComponent(name)
    writeImage(img, u)
    setDate(u, day)
    day = day.addingTimeInterval(Double(60 * 60 * 24 + i * 3700))
    if i < 3 {   // stills for the videos made by the shell script
        writeImage(img, root.appendingPathComponent("video-src-\(i).jpg"))
    }
}
for (i, n) in ["Screenshot_20261203-091522.png", "Screenshot_20261207-184105.png", "Screenshot_20261211-120944.png"].enumerated() {
    let u = root.appendingPathComponent("\(p1)/Pictures/Screenshots/\(n)")
    writeImage(landscape(palettes[(i + 3) % palettes.count], seed: UInt64(77 + i), w: 1080, h: 2400), u, .png)
    setDate(u, date("2026-12-0\(3 + i * 3) 09:15"))
}
let dl = dir("\(p1)/Download")
pdf(dl.appendingPathComponent("Boarding pass.pdf"), title: "Boarding Pass", lines: ["Passenger: Demo User", "Flight: DF 2026", "Gate: B12   Seat: 14A", "Boarding: 07:40"])
pdf(dl.appendingPathComponent("Invoice November.pdf"), title: "Invoice #1126", lines: ["Design work — 12 h", "Illustrations — 6 h", "", "Total: €1,440.00"])
pdf(dl.appendingPathComponent("Lisbon itinerary.pdf"), title: "Lisbon Trip", lines: ["Day 1 — Alfama & Tram 28", "Day 2 — Belém & Pastéis", "Day 3 — Sintra", "Day 4 — LX Factory"])
writeImage(landscape(palettes[6], seed: 4242), dl.appendingPathComponent("aurora-wallpaper.jpg"))
writeImage(landscape(palettes[1], seed: 4343), dl.appendingPathComponent("desert-sunset.jpg"))
let docs = dir("\(p1)/Documents")
try! "Groceries\n- oat milk\n- avocados\n- coffee beans\n- lemons\n".write(to: docs.appendingPathComponent("Shopping list.txt"), atomically: true, encoding: .utf8)
try! "# Travel checklist\n\n- [x] Passport\n- [x] Charger\n- [ ] Camera batteries\n- [ ] Book hotel in Porto\n".write(to: docs.appendingPathComponent("Travel checklist.md"), atomically: true, encoding: .utf8)
try! "Month,Rent,Food,Transport,Fun\nJan,900,320,60,150\nFeb,900,290,55,120\nMar,900,350,70,200\n".write(to: docs.appendingPathComponent("Budget 2027.csv"), atomically: true, encoding: .utf8)
pdf(docs.appendingPathComponent("Recipes.pdf"), title: "Weekend Recipes", lines: ["Shakshuka", "Banana bread", "Mushroom risotto", "Lemon tart"])

// MARK: Phone 2 — Pixel 8
let p2 = "phone2"
for d in ["Alarms", "Android/data", "Documents", "Download", "Movies", "Music", "Pictures", "DCIM/Camera", "Notifications", "Ringtones"] {
    _ = dir("\(p2)/\(d)")
}
for i in 0..<5 {
    let u = root.appendingPathComponent("\(p2)/DCIM/Camera/PXL_202612\(String(format: "%02d", 1 + i * 2))_1012\(i).jpg")
    writeImage(landscape(palettes[(i + 5) % palettes.count], seed: UInt64(9000 + i * 31)), u)
    setDate(u, date("2026-12-\(String(format: "%02d", 1 + i * 2)) 10:12"))
}
pdf(root.appendingPathComponent("\(p2)/Download/Concert tickets.pdf"), title: "Concert Tickets", lines: ["2 × Standing", "Doors 19:00"])

// MARK: Mac side
_ = dir("mac/Downloads")
let up = dir("mac/Upload")
pdf(up.appendingPathComponent("Presentation.pdf"), title: "Quarterly Review", lines: ["Highlights", "Roadmap", "Q&A"])
writeImage(landscape(palettes[4], seed: 5150), up.appendingPathComponent("Family photo.jpg"))
_ = thumbs
print("ok")
