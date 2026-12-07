import AppKit
import Foundation

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "dmg-background.png"
let width = 660
let height = 420

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                 pixelsWide: width,
                                 pixelsHigh: height,
                                 bitsPerSample: 8,
                                 samplesPerPixel: 4,
                                 hasAlpha: true,
                                 isPlanar: false,
                                 colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0,
                                 bitsPerPixel: 0) else {
    fputs("dmg-background: bitmap failed\n", stderr)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let rect = NSRect(x: 0, y: 0, width: width, height: height)
let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.16, green: 0.16, blue: 0.17, alpha: 1),
    NSColor(calibratedRed: 0.055, green: 0.055, blue: 0.06, alpha: 1),
])!
gradient.draw(in: rect, angle: -90)

// Subtle hashtag watermark.
let watermark = NSAttributedString(string: "#", attributes: [
    .font: NSFont.systemFont(ofSize: 300, weight: .bold),
    .foregroundColor: NSColor(calibratedWhite: 1.0, alpha: 0.035),
])
let watermarkSize = watermark.size()
watermark.draw(in: NSRect(x: (CGFloat(width) - watermarkSize.width) / 2,
                          y: (CGFloat(height) - watermarkSize.height) / 2 - 20,
                          width: watermarkSize.width,
                          height: watermarkSize.height))

func drawCentered(_ text: String, y: CGFloat, font: NSFont, color: NSColor) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let string = NSAttributedString(string: text, attributes: [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: paragraph,
    ])
    let size = string.size()
    string.draw(in: NSRect(x: (CGFloat(width) - size.width) / 2,
                           y: y,
                           width: size.width,
                           height: size.height))
}

drawCentered("Установка Smersh", y: 350,
             font: NSFont.systemFont(ofSize: 25, weight: .semibold),
             color: NSColor(calibratedWhite: 0.96, alpha: 1))
drawCentered("Перетащите приложение в папку Applications", y: 322,
             font: NSFont.systemFont(ofSize: 14, weight: .regular),
             color: NSColor(calibratedWhite: 0.72, alpha: 1))

// Arrow between the app icon and the Applications alias.
let arrowY: CGFloat = 190
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 270, y: arrowY))
arrow.line(to: NSPoint(x: 385, y: arrowY))
arrow.lineWidth = 3
NSColor(calibratedWhite: 1.0, alpha: 0.28).setStroke()
arrow.stroke()

let head = NSBezierPath()
head.move(to: NSPoint(x: 385, y: arrowY))
head.line(to: NSPoint(x: 368, y: arrowY + 8))
head.line(to: NSPoint(x: 368, y: arrowY - 8))
head.close()
NSColor(calibratedWhite: 1.0, alpha: 0.28).setFill()
head.fill()

drawCentered("⌥⌘R — начать или остановить диктовку", y: 28,
             font: NSFont.systemFont(ofSize: 13, weight: .regular),
             color: NSColor(calibratedWhite: 0.62, alpha: 1))

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("dmg-background: png failed\n", stderr)
    exit(1)
}
do {
    try png.write(to: URL(fileURLWithPath: output))
} catch {
    fputs("dmg-background: \(error)\n", stderr)
    exit(1)
}
