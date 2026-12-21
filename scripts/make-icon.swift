// Draws the app icon: the prompter stage with an amber cue line and a
// record dot. Run by scripts/make-icon.sh.
import AppKit

let out = CommandLine.arguments[1]
for (size, name) in [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"),
                     (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")] {
    let s = CGFloat(size)
    let image = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        let inset = s * 0.1
        let tile = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        let path = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
        NSGradient(colors: [NSColor(red: 0.13, green: 0.12, blue: 0.11, alpha: 1),
                            NSColor(red: 0.05, green: 0.047, blue: 0.043, alpha: 1)])!.draw(in: path, angle: -90)
        let u = tile.width / 10
        let text = NSColor(red: 0.965, green: 0.957, blue: 0.941, alpha: 1)
        let amber = NSColor(red: 0.961, green: 0.722, blue: 0.239, alpha: 1)
        func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: tile.minX + x * u, y: tile.minY + y * u, width: w * u, height: 0.62 * u),
                         xRadius: 0.31 * u, yRadius: 0.31 * u).fill()
        }
        bar(1.6, 6.2, 4.4, text)
        bar(6.3, 6.2, 2.1, amber)
        bar(1.6, 4.7, 6.8, text.withAlphaComponent(0.38))
        bar(1.6, 3.2, 5.0, text.withAlphaComponent(0.38))
        NSColor(red: 1, green: 0.357, blue: 0.31, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: tile.minX + 7.1 * u, y: tile.minY + 1.5 * u, width: 1.5 * u, height: 1.5 * u)).fill()
        return true
    }
    let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
