// From ios/: swift Tools/render_app_icon.swift
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let catalog = root.appendingPathComponent("CurbWatch/Resources/Assets.xcassets/AppIcon.appiconset")

for (source, filename) in [("4_light", "AppIcon.png"), ("1_dark", "AppIcon-Dark.png")] {
    let url = root.appendingPathComponent("Support/Branding/curbwatch_icon_\(source).svg")
    // iOS applies the corner mask. Extend the SVG's background gradient to the full square.
    let svg = try String(contentsOf: url, encoding: .utf8)
        .replacingOccurrences(of: #" rx="228" ry="228""#, with: "")
    guard let art = NSImage(data: Data(svg.utf8)),
          let context = CGContext(
              data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
          )
    else { fatalError("Could not render \(url.lastPathComponent)") }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    art.draw(in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    NSGraphicsContext.restoreGraphicsState()

    guard let image = context.makeImage(),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { fatalError("Could not encode \(filename)") }
    try png.write(to: catalog.appendingPathComponent(filename), options: .atomic)
    print("Wrote \(filename)")
}
