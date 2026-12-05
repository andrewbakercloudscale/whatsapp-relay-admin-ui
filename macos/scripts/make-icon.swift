// Draws the app icon (green tile, white chat bubble) into a 1024px PNG.
// usage: swift make-icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
    let inset = rect.insetBy(dx: 100, dy: 100)
    let tile = NSBezierPath(roundedRect: inset, xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(srgbRed: 0.20, green: 0.86, blue: 0.45, alpha: 1),
               ending: NSColor(srgbRed: 0.05, green: 0.60, blue: 0.30, alpha: 1))?.draw(in: tile, angle: -90)
    let config = NSImage.SymbolConfiguration(pointSize: 470, weight: .semibold)
        .applying(.init(paletteColors: [NSColor(srgbRed: 0.05, green: 0.60, blue: 0.30, alpha: 1), .white]))
    if let symbol = NSImage(systemSymbolName: "checkmark.message.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let s = symbol.size
        symbol.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
    }
    return true
}
guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
