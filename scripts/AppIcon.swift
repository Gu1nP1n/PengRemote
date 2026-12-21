import AppKit
import QuartzCore

// Leave the web icon square. Only Finder and the app bundle need the macOS mask.
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
guard let image = NSImage(contentsOf: source),
      let artwork = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
else { fatalError("Cannot load app artwork") }

let canvas = NSRect(x: 0, y: 0, width: 1024, height: 1024)
let root = CALayer()
root.frame = canvas
let tile = CALayer()
tile.frame = canvas.insetBy(dx: 100, dy: 100)
tile.contents = artwork
tile.cornerRadius = 185
tile.cornerCurve = .continuous
tile.masksToBounds = true
tile.borderWidth = 3
tile.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
root.addSublayer(tile)
root.shadowColor = NSColor.black.cgColor
root.shadowOpacity = 0.22
root.shadowOffset = CGSize(width: 0, height: -10)
root.shadowRadius = 13

for side in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = side * scale
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        let factor = CGFloat(pixels) / canvas.width
        context.scaleBy(x: factor, y: factor)
        root.render(in: context)
        let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
        let suffix = scale == 1 ? "" : "@2x"
        let file = "icon_\(side)x\(side)\(suffix).png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(file))
    }
}
