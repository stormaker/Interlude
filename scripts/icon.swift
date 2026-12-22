import AppKit

// Canonical artwork lives in design/Interlude-icon.svg; all icon sizes derive from it.
let arguments = CommandLine.arguments
if arguments.count < 2 {
    fputs("Usage: swift scripts/icon.swift <output.iconset> [source.svg]\n", stderr)
    exit(64)
}
let destination = URL(fileURLWithPath: arguments[1], isDirectory: true)
let source = arguments.count > 2
    ? URL(fileURLWithPath: arguments[2])
    : URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("design/Interlude-icon.svg")
guard let artwork = NSImage(contentsOf: source), artwork.isValid else {
    fputs("Could not load SVG artwork: \(source.path)\n", stderr)
    exit(65)
}
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for size in [16, 32, 64, 128, 256, 512, 1024] {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Could not allocate icon bitmap at \(size)px")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let bounds = NSRect(x: 0, y: 0, width: size, height: size)
    NSColor.clear.setFill()
    bounds.fill(using: .copy)
    artwork.draw(in: bounds, from: NSRect(origin: .zero, size: artwork.size),
        operation: .sourceOver, fraction: 1, respectFlipped: false,
        hints: [.interpolation: NSImageInterpolation.high])
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Could not encode icon bitmap at \(size)px")
    }
    // The rounded corner must remain transparent, while the central glyph is opaque.
    guard let corner = bitmap.colorAt(x: 0, y: 0), corner.alphaComponent < 0.01,
          let center = bitmap.colorAt(x: size / 2, y: size / 2), center.alphaComponent > 0.99 else {
        fatalError("Unexpected SVG alpha bounds at \(size)px")
    }
    if size <= 512 {
        try png.write(to: destination.appendingPathComponent("icon_\(size)x\(size).png"), options: .atomic)
    }
    if size >= 32 {
        try png.write(to: destination.appendingPathComponent("icon_\(size / 2)x\(size / 2)@2x.png"), options: .atomic)
    }
}
print("Rendered SVG icon: \(source.lastPathComponent) → \(destination.path)")
