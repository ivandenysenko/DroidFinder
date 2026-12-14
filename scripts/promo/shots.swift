// Promo screenshots (1080×1350, 4:5) from the recorded demo frames: headline + a cropped, framed piece of the app.
// Usage: swift shots.swift <work dir with frames/> <out dir> [en]   (Ukrainian captions by default)
import AppKit

let work = CommandLine.arguments[1], outDir = CommandLine.arguments[2]
let english = CommandLine.arguments.count > 3 && CommandLine.arguments[3] == "en"
/// English captions (the Ukrainian text is the key).
let en: [String: String] = [
    "ЯК У FINDER": "LIKE FINDER", "Твій Android\nпрямо на Mac": "Your Android,\nright on your Mac", "Сітка з мініатюрами фото й відео або список": "Thumbnails for photos and videos, or a list",
    "КАБЕЛЬ АБО WI-FI": "CABLE OR WI-FI", "Підключай\nяк зручно": "Connect\nyour way", "USB через ADB чи MTP, бездротово через ADB": "USB via ADB or MTP, wireless via ADB",
    "Пробіл — і фото\nна весь екран": "Press Space for\na full-size preview", "Перегляд без копіювання на Mac": "No need to copy it to the Mac first",
    "ПОШУК": "SEARCH", "Пошук по всьому\nтелефону": "Search the\nwhole phone", "Знаходить файли разом із підпапками": "Finds files in every subfolder",
    "MAC ⇄ ТЕЛЕФОН": "MAC ⇄ PHONE", "Копіювання\nв обидва боки": "Copy files\nboth ways", "З прогресом, швидкістю і скасуванням": "With progress, speed and cancel",
    "КІЛЬКА ТЕЛЕФОНІВ": "SEVERAL PHONES", "Кожен телефон —\nу своєму вікні": "Every phone in\nits own window", "Скільки підключиш, стільки й відкриєш": "Connect as many as you like",
    "ТЕЛЕФОН → ТЕЛЕФОН": "PHONE → PHONE", "Перекидай файли\nміж телефонами": "Move files\nbetween phones", "⌘X в одному вікні, ⌘V в іншому": "⌘X in one window, ⌘V in the other",
    "АВТОЗАПУСК": "AUTO-OPEN", "Встромив кабель —\nвін уже відкритий": "Plug it in —\nit opens by itself", "Тихо чекає у фоні й відкривається сам": "Waits quietly in the background",
]
func t(_ s: String) -> String { english ? (en[s] ?? s) : s }
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
let W = 1080, H = 1350
let green = NSColor(srgbRed: 0.24, green: 0.86, blue: 0.52, alpha: 1)

struct Shot {
    let name, frame: String; let crop: CGRect; let eyebrow, title, sub: String
    var bleed: CGFloat = 0                       // card width that runs off the right edge
    var extra: (frame: String, crop: CGRect, width: CGFloat)? = nil   // second card, overlapping bottom-right
}
let shots = [
    Shot(name: "1-finder", frame: "s2/0079", crop: CGRect(x: 140, y: 75, width: 1160, height: 925),
         eyebrow: "ЯК У FINDER", title: "Твій Android\nпрямо на Mac", sub: "Сітка з мініатюрами фото й відео або список"),
    Shot(name: "2-connect", frame: "c1/0124", crop: CGRect(x: 580, y: 180, width: 760, height: 580),
         eyebrow: "КАБЕЛЬ АБО WI-FI", title: "Підключай\nяк зручно", sub: "USB через ADB чи MTP, бездротово через ADB",
         extra: (frame: "c1/0034", crop: CGRect(x: 1180, y: 740, width: 610, height: 268), width: 600)),
    Shot(name: "3-quicklook", frame: "s2/0124", crop: CGRect(x: 240, y: 0, width: 1440, height: 1040),
         eyebrow: "QUICK LOOK", title: "Пробіл — і фото\nна весь екран", sub: "Перегляд без копіювання на Mac"),
    Shot(name: "4-search", frame: "s3/0400", crop: CGRect(x: 440, y: 75, width: 1345, height: 600),
         eyebrow: "ПОШУК", title: "Пошук по всьому\nтелефону", sub: "Знаходить файли разом із підпапками", bleed: 1240),
    Shot(name: "5-transfers", frame: "s4/0100", crop: CGRect(x: 400, y: 340, width: 1385, height: 660),
         eyebrow: "MAC ⇄ ТЕЛЕФОН", title: "Копіювання\nв обидва боки", sub: "З прогресом, швидкістю і скасуванням", bleed: 1240),
    Shot(name: "6-phones", frame: "s5/0070", crop: CGRect(x: 140, y: 75, width: 820, height: 700),
         eyebrow: "КІЛЬКА ТЕЛЕФОНІВ", title: "Кожен телефон —\nу своєму вікні", sub: "Скільки підключиш, стільки й відкриєш"),
    Shot(name: "7-phone-to-phone", frame: "s6/0085", crop: CGRect(x: 560, y: 55, width: 1360, height: 990),
         eyebrow: "ТЕЛЕФОН → ТЕЛЕФОН", title: "Перекидай файли\nміж телефонами", sub: "⌘X в одному вікні, ⌘V в іншому"),
    Shot(name: "8-auto-open", frame: "c1/0190", crop: CGRect(x: 615, y: 205, width: 700, height: 640),
         eyebrow: "АВТОЗАПУСК", title: "Встромив кабель —\nвін уже відкритий", sub: "Тихо чекає у фоні й відкривається сам"),
]

func background(_ ctx: CGContext) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.07, green: 0.09, blue: 0.20, alpha: 1),
                                                CGColor(srgbRed: 0.10, green: 0.06, blue: 0.22, alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])
    for (x, y, r, c) in [(0.1, 0.95, 0.9, CGColor(srgbRed: 0.20, green: 0.75, blue: 0.45, alpha: 0.30)),
                         (0.95, 0.1, 0.9, CGColor(srgbRed: 0.30, green: 0.40, blue: 1.0, alpha: 0.32))] {
        let rg = CGGradient(colorsSpace: cs, colors: [c, c.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
        let p = CGPoint(x: CGFloat(x) * CGFloat(W), y: CGFloat(y) * CGFloat(H))
        ctx.drawRadialGradient(rg, startCenter: p, startRadius: 0, endCenter: p, endRadius: CGFloat(r) * CGFloat(W), options: [])
    }
}

func font(_ n: String, _ s: CGFloat) -> NSFont {
    let w: NSFont.Weight = n.hasSuffix("Heavy") ? .heavy : n.hasSuffix("DemiBold") ? .semibold : .medium
    return .systemFont(ofSize: s, weight: w)
}

for s in shots {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = g
    let ctx = g.cgContext
    background(ctx)

    // Text block at the top.
    let left: CGFloat = 76
    NSAttributedString(string: t(s.eyebrow), attributes: [.font: font("AvenirNext-DemiBold", 30), .foregroundColor: green, .kern: 5])
        .draw(at: NSPoint(x: left, y: CGFloat(H) - 128))
    let para = NSMutableParagraphStyle(); para.lineHeightMultiple = 0.92
    let title = NSAttributedString(string: t(s.title), attributes: [.font: font("AvenirNext-Heavy", 82), .foregroundColor: NSColor.white,
                                                                 .kern: -1.5, .paragraphStyle: para])
    let tsz = title.boundingRect(with: NSSize(width: 960, height: 400), options: [.usesLineFragmentOrigin])
    title.draw(with: NSRect(x: left, y: CGFloat(H) - 150 - tsz.height, width: 960, height: tsz.height), options: [.usesLineFragmentOrigin])
    let subY = CGFloat(H) - 150 - tsz.height - 62
    NSAttributedString(string: t(s.sub), attributes: [.font: font("AvenirNext-Medium", 32), .foregroundColor: NSColor.white.withAlphaComponent(0.72)])
        .draw(at: NSPoint(x: left, y: subY))

    // App crop as a rounded card.
    func card(_ frame: String, _ crop: CGRect, _ rect: CGRect) {
        let src = NSImage(contentsOfFile: "\(work)/frames/\(frame).jpg")!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let img = src.cropping(to: crop)!
        let path = CGPath(roundedRect: rect, cornerWidth: 22, cornerHeight: 22, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 60, color: NSColor.black.withAlphaComponent(0.6).cgColor)
        ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(img, in: rect)
        ctx.restoreGState()
        ctx.addPath(path); ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor); ctx.setLineWidth(2); ctx.strokePath()
    }
    let availTop = subY - 56, availBottom: CGFloat = 70, maxW: CGFloat = 960
    if let e = s.extra {
        // Main card top-left, second card overlapping bottom-right.
        let ew = e.width, eh = e.crop.height * ew / e.crop.width
        let mw: CGFloat = 860, mh = s.crop.height * mw / s.crop.width
        card(s.frame, s.crop, CGRect(x: left - 20, y: availTop - mh, width: mw, height: mh))
        card(e.frame, e.crop, CGRect(x: CGFloat(W) - 40 - ew, y: availBottom, width: ew, height: eh))
    } else {
        let scale = s.bleed > 0 ? min(s.bleed / s.crop.width, (availTop - availBottom) / s.crop.height)
                                : min(maxW / s.crop.width, (availTop - availBottom) / s.crop.height)
        let cw = s.crop.width * scale, ch = s.crop.height * scale
        card(s.frame, s.crop, CGRect(x: s.bleed > 0 ? left : (CGFloat(W) - cw) / 2, y: availBottom + (availTop - availBottom - ch) / 2, width: cw, height: ch))
    }

    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(outDir)/\(s.name).png"))
}
print("ok")
