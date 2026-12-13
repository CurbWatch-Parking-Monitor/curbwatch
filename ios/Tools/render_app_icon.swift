// Renders the placeholder CurbWatch app icon (1024×1024, opaque PNG).
// Usage:  swift ios/Tools/render_app_icon.swift ios/CurbWatch/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import AppKit
import SwiftUI

struct AppIconArt: View {
    private let fill = 0.68
    private let mint = Color(red: 0.20, green: 0.86, blue: 0.70)
    private let amber = Color(red: 1.00, green: 0.66, blue: 0.12)
    private let red = Color(red: 1.00, green: 0.30, blue: 0.36)

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.06, green: 0.10, blue: 0.25), Color(red: 0.12, green: 0.25, blue: 0.62)],
                startPoint: .top, endPoint: .bottom
            )
            RadialGradient(colors: [.white.opacity(0.20), .clear], center: UnitPoint(x: 0.5, y: 0.2), startRadius: 0, endRadius: 620)
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(.white.opacity(0.14), style: StrokeStyle(lineWidth: 96, lineCap: .round))
                .rotationEffect(.degrees(135))
                .frame(width: 640, height: 640)
            Circle()
                .trim(from: 0, to: 0.75 * fill)
                .stroke(
                    AngularGradient(colors: [mint, amber, red], center: .center, startAngle: .zero, endAngle: .degrees(270 * fill)),
                    style: StrokeStyle(lineWidth: 96, lineCap: .round)
                )
                .rotationEffect(.degrees(135))
                .frame(width: 640, height: 640)
                .shadow(color: amber.opacity(0.5), radius: 30)
            Image(systemName: "car.fill")
                .font(.system(size: 230, weight: .semibold))
                .foregroundStyle(.white)
                .offset(y: 20)
        }
        .frame(width: 1024, height: 1024)
    }
}

MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: AppIconArt())
    renderer.scale = 1
    guard let image = renderer.cgImage,
          let context = CGContext(
              data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
          )
    else { fatalError("Could not render the icon") }
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    print("Wrote \(CommandLine.arguments[1])")
}
