import SwiftUI
import VisionKit
import Vision

/// Scanning fills the invitation field. The user still previews the owner
/// and explicitly sends a request, just like pasting an invitation.
struct InviteScanner: View {
    @Binding var draft: String
    @Environment(\.dismiss) private var dismiss
    @State private var camera: CameraAccess = .checking

    var body: some View {
        NavigationStack {
            Group {
                switch camera {
                case .checking:
                    ProgressView()
                case .ready:
                    LiveInvitationScanner { url in
                        draft = url
                        dismiss()
                    } unavailable: {
                        camera = .unavailable
                    }
                default:
                    ContentUnavailableView("Camera unavailable", systemImage: "qrcode.viewfinder",
                                           description: Text("You can paste your friend’s invite link instead."))
                }
            }
            .navigationTitle("Scan a CurbWatch invite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .task { camera = await CameraAccess.current() }
    }
}

private struct LiveInvitationScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    let unavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                recognizesMultipleItems: false)
        context.coordinator.scan = Task { @MainActor [weak scanner] in
            await Task.yield()
            guard !Task.isCancelled, let scanner else { return }
            do { try scanner.startScanning() }
            catch { unavailable(); return }
            defer { scanner.stopScanning() }
            for await items in scanner.recognizedItems {
                guard !Task.isCancelled else { return }
                for case .barcode(let code) in items {
                    if let url = code.payloadStringValue, FriendInvitation.token(url) != nil {
                        found(url)
                        return
                    }
                }
            }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        coordinator.scan?.cancel()
        scanner.stopScanning()
    }

    final class Coordinator {
        var scan: Task<Void, Never>?
    }
}
