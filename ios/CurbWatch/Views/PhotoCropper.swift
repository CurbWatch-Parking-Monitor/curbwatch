import ImageIO
import SwiftUI

struct ProfilePhoto: Identifiable {
    let id = UUID()
    let image: CGImage

    /// Downsample and apply orientation before previewing a potentially large phone photo.
    @concurrent static func read(_ data: Data) async -> Self? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return Self(image: image)
    }

    /// Express the preview and exported image in the same unit square.
    func frame(zoom: CGFloat, offset: CGSize) -> CGRect {
        let scale = max(1, zoom) / CGFloat(min(image.width, image.height))
        let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        return CGRect(x: min(0, max(1 - width, (1 - width) / 2 + offset.width)),
                      y: min(0, max(1 - height, (1 - height) / 2 + offset.height)),
                      width: width, height: height)
    }

    @MainActor func jpeg(frame: CGRect) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format)
        return renderer.jpegData(withCompressionQuality: 0.86) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
            UIImage(cgImage: image).draw(in: frame.applying(.init(scaleX: 512, y: 512)))
        }
    }
}

struct PhotoCropper: View {
    let photo: ProfilePhoto
    let onUse: (Data) -> Void
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var drag: CGSize = .zero
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                GeometryReader { proxy in
                    let side = min(proxy.size.width, proxy.size.height)
                    let frame = photo.frame(zoom: zoom, offset: moved(by: drag, side: side))
                    Image(decorative: photo.image, scale: 1)
                        .resizable()
                        .frame(width: side * frame.width, height: side * frame.height)
                        .position(x: frame.midX * side, y: frame.midY * side)
                        .frame(width: side, height: side)
                        .clipShape(.circle)
                        .contentShape(.circle)
                        .gesture(DragGesture(minimumDistance: 0)
                            .updating($drag) { value, state, _ in state = value.translation }
                            .onEnded { value in
                                let clamped = photo.frame(zoom: zoom, offset: moved(by: value.translation, side: side))
                                offset = CGSize(width: clamped.midX - 0.5, height: clamped.midY - 0.5)
                            })
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
                .frame(maxHeight: 340)
                Text("Drag to position your photo.").foregroundStyle(.secondary)
                HStack {
                    Image(systemName: "minus.magnifyingglass")
                    Slider(value: $zoom, in: 1...3).accessibilityLabel("Zoom")
                    Image(systemName: "plus.magnifyingglass")
                }
            }
            .frame(maxWidth: 360)
            .padding(24)
            .navigationTitle("Adjust photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use photo") {
                        onUse(photo.jpeg(frame: photo.frame(zoom: zoom, offset: offset)))
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func moved(by translation: CGSize, side: CGFloat) -> CGSize {
        CGSize(width: offset.width + translation.width / max(1, side),
               height: offset.height + translation.height / max(1, side))
    }
}
