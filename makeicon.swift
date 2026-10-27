import AppKit

// Draws the Archive Explorer icon: a blue→indigo squircle with a white
// "archive box + zipper" glyph, and writes a full .iconset, then .icns.

func drawIcon(_ px: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: px, height: px))
    image.lockFocus()
    guard let ctx = NSGraphicsContext.current?.cgContext else { image.unlockFocus(); return image }
    _ = ctx

    let rect = CGRect(x: 0, y: 0, width: px, height: px)
    // Apple-style rounded square (full bleed; macOS shows it as a squircle).
    let corner = px * 0.2237
    let bg = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)
    bg.addClip()

    // Vertical gradient background.
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.36, green: 0.52, blue: 0.98, alpha: 1), // #5B85FA
        NSColor(calibratedRed: 0.39, green: 0.40, blue: 0.95, alpha: 1), // #6366F1
    ])
    grad?.draw(in: rect, angle: -90)

    // White archive box, centered, slightly tall.
    let bw = px * 0.46, bh = px * 0.54
    let box = CGRect(x: (px - bw) / 2, y: (px - bh) / 2, width: bw, height: bh)
    let boxCorner = px * 0.05
    NSColor.white.setFill()
    NSBezierPath(roundedRect: box, xRadius: boxCorner, yRadius: boxCorner).fill()

    // Lid seam across the top third.
    let seamY = box.maxY - bh * 0.30
    let seam = NSBezierPath()
    seam.move(to: CGPoint(x: box.minX, y: seamY))
    seam.line(to: CGPoint(x: box.maxX, y: seamY))
    NSColor(calibratedWhite: 0.80, alpha: 1).setStroke()
    seam.lineWidth = px * 0.012
    seam.stroke()

    // Zipper: a vertical track down the centre with teeth, plus a pull tab.
    let cx = box.midX
    let trackTop = seamY - px * 0.01
    let trackBottom = box.minY + bh * 0.12
    let track = NSBezierPath()
    track.move(to: CGPoint(x: cx, y: trackTop))
    track.line(to: CGPoint(x: cx, y: trackBottom))
    let blue = NSColor(calibratedRed: 0.39, green: 0.40, blue: 0.95, alpha: 1)
    blue.setStroke()
    track.lineWidth = px * 0.018
    track.stroke()

    // Teeth.
    let toothW = px * 0.03
    blue.setFill()
    var ty = trackTop - px * 0.02
    while ty > trackBottom {
        NSBezierPath(rect: CGRect(x: cx - toothW, y: ty, width: toothW, height: px * 0.008)).fill()
        NSBezierPath(rect: CGRect(x: cx, y: ty - px * 0.015, width: toothW, height: px * 0.008)).fill()
        ty -= px * 0.045
    }

    // Pull tab near the top of the track.
    let tabW = px * 0.07, tabH = px * 0.11
    let tab = CGRect(x: cx - tabW / 2, y: trackTop - tabH, width: tabW, height: tabH)
    blue.setFill()
    NSBezierPath(roundedRect: tab, xRadius: px * 0.02, yRadius: px * 0.02).fill()
    NSColor.white.setFill()
    let hole = CGRect(x: cx - px * 0.012, y: trackTop - tabH * 0.55, width: px * 0.024, height: tabH * 0.4)
    NSBezierPath(roundedRect: hole, xRadius: px * 0.012, yRadius: px * 0.012).fill()

    image.unlockFocus()
    return image
}

func savePNG(_ image: NSImage, _ px: Int, to url: URL) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])!.write(to: url)
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: "AppIcon.iconset")
try? fm.createDirectory(at: iconset, withIntermediateDirectories: true)
let sizes: [(name: String, px: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for s in sizes {
    savePNG(drawIcon(CGFloat(s.px)), s.px, to: iconset.appendingPathComponent(s.name + ".png"))
}
print("iconset written")
