import AppKit
import Foundation

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"
let size: CGFloat = 1024

func makeIcon() -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    guard let context = NSGraphicsContext.current else {
        image.unlockFocus()
        return image
    }
    context.imageInterpolation = .high

    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: size, height: size).fill()

    let inset: CGFloat = 68
    let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius: CGFloat = 205
    let background = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.24, green: 0.24, blue: 0.26, alpha: 1),
        NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.08, alpha: 1),
    ])!
    gradient.draw(in: background, angle: -90)

    NSColor(calibratedWhite: 1.0, alpha: 0.10).setStroke()
    background.lineWidth = 5
    background.stroke()

    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let font = NSFont.systemFont(ofSize: 585, weight: .bold)
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(calibratedWhite: 0.97, alpha: 1),
        .paragraphStyle: paragraph,
    ]
    let text = NSAttributedString(string: "#", attributes: attributes)
    let textSize = text.size()
    text.draw(in: NSRect(x: (size - textSize.width) / 2,
                         y: (size - textSize.height) / 2 + 12,
                         width: textSize.width,
                         height: textSize.height))

    image.unlockFocus()
    return image
}

let image = makeIcon()
guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fputs("make-icon: png failed\n", stderr)
    exit(1)
}
do {
    try png.write(to: URL(fileURLWithPath: output))
} catch {
    fputs("make-icon: \(error)\n", stderr)
    exit(1)
}
