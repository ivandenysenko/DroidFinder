// Edits the recorded takes into the promo: beat-timed cuts, eased camera moves, crossfades and animated captions.
// Usage: swift -O compose.swift <work dir with frames/sN/0001.jpg…> <out.mov> [en|uk]
import AppKit
import AVFoundation

let work = CommandLine.arguments[1], outPath = CommandLine.arguments[2]
let lang = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "en"
/// Caption text for the chosen language (English is the key).
let uk: [String: String] = [
    "PLUG & PLAY": "ПІДКЛЮЧИВ І ПРАЦЮЄШ", "Your Android, on your Mac.": "Твій Android — на твоєму Mac.",
    "FAMILIAR": "ЗНАЙОМО", "Browse it like Finder.": "Гортай, як у Finder.",
    "THUMBNAILS": "МІНІАТЮРИ", "Every photo at a glance.": "Усі фото з першого погляду.",
    "QUICK LOOK": "QUICK LOOK", "Tap Space. See it big.": "Пробіл — і видно все.",
    "SEARCH": "ПОШУК", "Find anything. Instantly.": "Знайде що завгодно. Миттєво.",
    "MAC ⇄ PHONE": "MAC ⇄ ТЕЛЕФОН", "Copy both ways. Fast.": "Копіюй в обидва боки.",
    "MULTI-PHONE": "КІЛЬКА ТЕЛЕФОНІВ", "Two phones? Two windows.": "Два телефони? Два вікна.",
    "PHONE TO PHONE": "ТЕЛЕФОН → ТЕЛЕФОН", "Move files between phones.": "Файли з телефона на телефон.",
    "USB  ·  WI-FI": "КАБЕЛЬ  ·  WI-FI",
    "Android files, the Mac way.": "Файли з Android — як рідні на Mac.",
]
func tr(_ s: String) -> String { lang == "uk" ? (uk[s] ?? s) : s }
let W = 1920, H = 1080, FPS = 30.0
let bar = 60.0 / 110.0 * 4          // 110 BPM, 4/4
let xfade = 0.28
let green = NSColor(srgbRed: 0.24, green: 0.86, blue: 0.52, alpha: 1)   // Android-ish green

struct Key { let t, z, x, y: Double }   // t: 0…1 of the scene; zoom; focus point in the 1920×1080 take
struct Scene {
    let take: String; let from: Double; let to: Double   // seconds in the recorded take
    let bars: Double
    let cam: [Key]
    let eyebrow: String; let headline: String
    var end = false
    var top = false     // caption at the top (when the action is at the bottom)
}

let scenes: [Scene] = [
    Scene(take: "s1", from: 0.4, to: 2.9, bars: 2, cam: [Key(t: 0, z: 1.32, x: 960, y: 560), Key(t: 0.42, z: 1.30, x: 960, y: 560), Key(t: 1, z: 1.04, x: 960, y: 540)],
          eyebrow: "PLUG & PLAY", headline: "Your Android, on your Mac."),
    Scene(take: "s1", from: 2.9, to: 5.86, bars: 2, cam: [Key(t: 0, z: 1.04, x: 960, y: 540), Key(t: 1, z: 1.24, x: 780, y: 420)],
          eyebrow: "FAMILIAR", headline: "Browse it like Finder."),
    Scene(take: "s2", from: 1.2, to: 3.45, bars: 2, cam: [Key(t: 0, z: 1.0, x: 960, y: 540), Key(t: 1, z: 1.3, x: 1010, y: 420)],
          eyebrow: "THUMBNAILS", headline: "Every photo at a glance."),
    Scene(take: "s2", from: 3.45, to: 5.5, bars: 2, cam: [Key(t: 0, z: 1.08, x: 960, y: 480), Key(t: 1, z: 1.0, x: 960, y: 540)],
          eyebrow: "QUICK LOOK", headline: "Tap Space. See it big."),
    Scene(take: "s3", from: 8.3, to: 14.9, bars: 3, cam: [Key(t: 0, z: 1.02, x: 960, y: 540), Key(t: 0.28, z: 1.5, x: 1420, y: 250),
                                                           Key(t: 0.62, z: 1.38, x: 1000, y: 320), Key(t: 1, z: 1.12, x: 960, y: 480)],
          eyebrow: "SEARCH", headline: "Find anything. Instantly."),
    Scene(take: "s4", from: 1.6, to: 8.8, bars: 3, cam: [Key(t: 0, z: 1.05, x: 960, y: 480), Key(t: 0.35, z: 1.32, x: 1010, y: 800), Key(t: 1, z: 1.22, x: 980, y: 760)],
          eyebrow: "MAC ⇄ PHONE", headline: "Copy both ways. Fast.", top: true),
    Scene(take: "s5", from: 0.2, to: 3.62, bars: 2, cam: [Key(t: 0, z: 1.65, x: 440, y: 320), Key(t: 0.7, z: 1.6, x: 440, y: 330), Key(t: 1, z: 1.3, x: 640, y: 420)],
          eyebrow: "MULTI-PHONE", headline: "Two phones? Two windows."),
    Scene(take: "s6", from: 0.0, to: 4.2, bars: 2, cam: [Key(t: 0, z: 1.0, x: 960, y: 540), Key(t: 1, z: 1.2, x: 960, y: 700)],
          eyebrow: "PHONE TO PHONE", headline: "Move files between phones.", top: true),
    Scene(take: "s2", from: 2.6, to: 2.6, bars: 3, cam: [Key(t: 0, z: 1.16, x: 960, y: 520), Key(t: 1, z: 1.0, x: 960, y: 540)],
          eyebrow: "", headline: "", end: true),
]
let tail = 1.0
let starts: [Double] = scenes.indices.map { i in scenes[..<i].reduce(0) { $0 + $1.bars * bar } }
let total = (starts.last ?? 0) + scenes.last!.bars * bar + tail

// MARK: Easing

func smooth(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
func easeOut(_ x: Double) -> Double { let t = min(1, max(0, x)); return 1 - pow(1 - t, 3) }
func camera(_ s: Scene, _ u: Double) -> Key {
    let k = s.cam
    if u <= k[0].t { return k[0] }
    for i in 1..<k.count where u <= k[i].t {
        let a = k[i - 1], b = k[i], p = smooth((u - a.t) / (b.t - a.t))
        return Key(t: u, z: a.z + (b.z - a.z) * p, x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p)
    }
    return k.last!
}

// MARK: Frames

var cache: [String: CGImage] = [:]
func frame(_ take: String, _ t: Double) -> CGImage {
    let dir = "\(work)/frames/\(take)"
    let count = (try? FileManager.default.contentsOfDirectory(atPath: dir).count) ?? 1
    let i = min(count, max(1, Int(t * FPS) + 1))
    let p = String(format: "%@/%04d.jpg", dir, i)
    if let c = cache[p] { return c }
    if cache.count > 120 { cache.removeAll() }
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    cache[p] = img
    return img
}

// MARK: Drawing

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func font(_ name: String, _ size: CGFloat) -> NSFont {
    if lang == "uk" {
        let w: NSFont.Weight = name.hasSuffix("Heavy") ? .heavy : name.hasSuffix("DemiBold") ? .semibold : .medium
        return .systemFont(ofSize: size * (name.hasSuffix("Heavy") ? 0.94 : 1), weight: w)
    }
    return NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: .heavy)
}

func drawShot(_ ctx: CGContext, _ s: Scene, _ local: Double, alpha: CGFloat, bump: Double) {
    let dur = s.bars * bar
    let u = local / dur
    let srcT = s.from + (s.to - s.from) * min(1, max(0, u))
    let img = frame(s.take, srcT)
    var c = camera(s, u)
    c = Key(t: u, z: c.z * (1 + bump), x: c.x, y: c.y)
    let vw = Double(W) / c.z, vh = Double(H) / c.z
    let x0 = min(max(0, c.x - vw / 2), Double(W) - vw), y0 = min(max(0, c.y - vh / 2), Double(H) - vh)
    // Source rect (top-left coords) → draw the whole image scaled so that rect fills the canvas.
    let sx = Double(W) / vw
    let dst = CGRect(x: -x0 * sx, y: -(Double(H) - (y0 + vh)) * sx, width: Double(img.width) * sx * Double(W) / Double(img.width),
                     height: Double(img.height) * sx * Double(H) / Double(img.height))
    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.interpolationQuality = .high
    ctx.draw(img, in: dst)
    ctx.restoreGState()
}

func text(_ s: String, _ f: NSFont, _ color: NSColor, kern: CGFloat = 0) -> NSAttributedString {
    NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: color, .kern: kern])
}

func drawCaption(_ ctx: CGContext, _ s: Scene, _ local: Double) {
    let dur = s.bars * bar
    let out = 1 - smooth((local - (dur - 0.35)) / 0.3)
    guard out > 0, !s.headline.isEmpty else { return }
    let inA = smooth(local / 0.35)
    // Scrim for legibility.
    let scrim = CGGradient(colorsSpace: cs, colors: [CGColor(gray: 0, alpha: (s.top ? 0.82 : 0.62) * inA * out), CGColor(gray: 0, alpha: 0)] as CFArray, locations: [0, 1])!
    if s.top { ctx.drawLinearGradient(scrim, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: H - 480), options: []) }
    else { ctx.drawLinearGradient(scrim, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 430), options: []) }
    let left: CGFloat = 112, base: CGFloat = s.top ? CGFloat(H) - 236 : 104
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    // Accent bar grows upward.
    let barH = CGFloat(easeOut((local - 0.05) / 0.5)) * 150
    green.withAlphaComponent(out).setFill()
    NSBezierPath(roundedRect: NSRect(x: left - 34, y: base - 14, width: 9, height: barH), xRadius: 4.5, yRadius: 4.5).fill()
    // Eyebrow slides in from the left.
    let e = easeOut((local - 0.12) / 0.4)
    text(tr(s.eyebrow), font("AvenirNext-DemiBold", 30), green.withAlphaComponent(CGFloat(e * out)), kern: 6)
        .draw(at: NSPoint(x: left - CGFloat(1 - e) * 40, y: base + 104))
    // Headline: words rise in one after another.
    let hf = font("AvenirNext-Heavy", 86)
    let shadow = NSShadow(); shadow.shadowBlurRadius = 18; shadow.shadowOffset = NSSize(width: 0, height: -3)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.45 * out)
    var x = left
    for (i, w) in tr(s.headline).split(separator: " ").enumerated() {
        let p = easeOut((local - 0.24 - Double(i) * 0.075) / 0.45)
        let str = NSMutableAttributedString(attributedString: text(String(w) + " ", hf, NSColor.white.withAlphaComponent(CGFloat(p * out)), kern: -1.5))
        str.addAttribute(.shadow, value: shadow, range: NSRange(location: 0, length: str.length))
        str.draw(at: NSPoint(x: x, y: base - CGFloat(1 - p) * 38 + CGFloat(1 - out) * 16))
        x += str.size().width
    }
    NSGraphicsContext.restoreGraphicsState()
}

func drawEndTitle(_ ctx: CGContext, _ local: Double) {
    let a = smooth((local - 0.1) / 0.6)
    ctx.setFillColor(CGColor(srgbRed: 0.03, green: 0.04, blue: 0.09, alpha: 0.72 * a))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    func centered(_ s: NSAttributedString, _ y: CGFloat, _ p: Double) {
        let sz = s.size()
        let m = NSMutableAttributedString(attributedString: s)
        m.addAttribute(.foregroundColor, value: (s.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor).withAlphaComponent(CGFloat(p)),
                       range: NSRange(location: 0, length: m.length))
        m.draw(at: NSPoint(x: (CGFloat(W) - sz.width) / 2, y: y - sz.height / 2 - CGFloat(1 - p) * 30))
    }
    centered(text(tr("USB  ·  WI-FI"), font("AvenirNext-DemiBold", 30), green, kern: 7), 690, easeOut((local - 0.35) / 0.5))
    centered(text("DroidFinder", font("AvenirNext-Heavy", 168), .white, kern: -4), 560, easeOut((local - 0.5) / 0.6))
    centered(text(tr("Android files, the Mac way."), font("AvenirNext-Medium", 50), NSColor.white.withAlphaComponent(0.82)), 420, easeOut((local - 0.8) / 0.6))
    NSGraphicsContext.restoreGraphicsState()
}

// MARK: Render

try? FileManager.default.removeItem(atPath: outPath)
let writer = try! AVAssetWriter(outputURL: URL(fileURLWithPath: outPath), fileType: .mov)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 24_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
])
writer.add(input)
writer.startWriting()
writer.startSession(atSourceTime: .zero)
let background = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(URL(fileURLWithPath: "\(work)/frames/s1/0001.jpg") as CFURL, nil)!, 0, nil)!

let frames = Int(total * FPS)
for f in 0..<frames {
    let t = Double(f) / FPS
    while !input.isReadyForMoreMediaData { usleep(2000) }
    var pb: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: W, height: H, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb!),
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    // Backdrop from the take itself (its corner is pure background), so zooms never show black.
    ctx.draw(background, in: CGRect(x: 0, y: 0, width: W, height: H))
    let i = max(0, (starts.lastIndex { $0 <= t }) ?? 0)
    let s = scenes[i], local = t - starts[i]
    let inX = i > 0 ? smooth(local / xfade) : 1
    if i > 0 && inX < 1 {
        let p = scenes[i - 1]
        drawShot(ctx, p, local + p.bars * bar, alpha: 1, bump: 0)
    }
    drawShot(ctx, s, local, alpha: CGFloat(inX), bump: i > 0 ? 0.035 * (1 - easeOut(local / 0.5)) : 0)
    if s.end { drawEndTitle(ctx, local) } else { drawCaption(ctx, s, local) }
    // Fade from/to black.
    let fadeIn = smooth(t / 0.5), fadeOut = smooth((total - t) / 1.0)
    let black = 1 - min(fadeIn, fadeOut)
    if black > 0 { ctx.setFillColor(CGColor(gray: 0, alpha: black)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H)) }
    CVPixelBufferUnlockBaseAddress(pb!, [])
    adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30))
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
print(String(format: "ok %.2f s, %d frames", total, frames))
