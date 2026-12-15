import AVFoundation
import PhotosUI
import SentrySwift
import SwiftUI
import Vision
import VisionKit

/// Reads a plate with the camera, inside the panel (no full-screen cover, so the rail can
/// never end up above the camera). Live text from VisionKit goes through the web scanner's
/// candidate filter and its two-frame rule; the best plate seen shows as a glass chip over the
/// camera, and tapping it puts the plate in the Add form. A photo works too, read with Vision
/// on this iPhone. Where the camera can't be used (the Simulator, older iPhones, access turned
/// off) the page says so and offers a photo or typing instead.
///
/// The camera never reads the state, and nothing it sees is saved or sent.
struct PlateScanPage: View {
    let model: RiskModel
    let panel: PanelModel
    let draft: VehicleDraft
    let obstruction: PanelObstruction

    @State private var camera: CameraAccess = .checking
    @State private var tracker = PlateDetectionTracker()
    @State private var sightings: [PlateDetectionTracker.Sighting] = []
    @State private var photoItem: PhotosPickerItem?
    @State private var photoCandidates: [PlateCandidate]?
    @State private var isReadingPhoto = false
    @State private var photoFailed = false
    @State private var picks = 0
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PanelPage(obstruction: obstruction, headerVerticalInset: PanelMetrics.inset) {
            VehicleSubpageHeader(
                title: Text("Scan a Plate"),
                subtitle: Text("Video isn't saved"),
                onBack: { panel.showVehicles(.add(draft)) }
            )
        } content: {
            VStack(alignment: .leading, spacing: 16) {
                cameraArea
                if camera == .ready, !sightings.isEmpty {
                    ScanResults(title: "Seen in two frames", results: sightings.prefix(6).map(ScanResult.init), onUse: use)
                }
                photoSection
                Button {
                    panel.showVehicles(.add(draft))
                } label: {
                    Text("Type It Instead")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.soft(.large))
                Label("Check every character. O and 0, I and 1, B and 8 can look alike, and reading a plate doesn't verify a registration.", systemImage: "eye")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VehicleFootnote("Live scanning waits for the same text in two frames. Video isn't saved.")
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.3), value: sightings.map(\.plate))
            .animation(.smooth(duration: 0.3), value: camera)
        }
        // The Scan button raises the panel to full height. Coming back to this page from
        // another section leaves the panel where it is: the camera waits until it's pulled up.
        #if DEBUG
        .onAppear { if SentrySDK.isEnabled { SentrySDK.replay.pause() } }
        .onDisappear {
            if SentrySDK.isEnabled { SentrySDK.replay.resume() }
            if camera == .ready && picks == 0 && photoCandidates == nil && !photoFailed && !isReadingPhoto {
                Analytics.shared.record("plate_scan_finished", ["method": "camera", "result": "cancelled"])
            }
        }
        #endif
        .task { camera = await CameraAccess.current() }
        // Back from Settings with the camera turned on, say.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, camera != .ready, camera != .unsupported else { return }
            Task { camera = await CameraAccess.current() }
        }
        .onChange(of: photoItem) { _, item in
            if let item { read(item) }
        }
        .sensoryFeedback(.selection, trigger: picks)
        .sensoryFeedback(.impact(weight: .light), trigger: sightings.first?.plate)
    }

    // MARK: Camera

    @ViewBuilder
    private var cameraArea: some View {
        switch camera {
        case .checking:
            CameraFrame {
                ProgressView()
            }
        case .ready:
            // The camera runs only while the panel is all the way up: pulled down to look at
            // the map, it stops, so it never films or buzzes behind a collapsed panel.
            LiveScanner(
                best: sightings.first, isActive: panel.size == .full,
                onLines: observe, onUse: use, onResume: { panel.size = .full }
            ) {
                camera = .unavailable
            }
        // The notices are cards that grow with their text, not the camera's fixed frame, so
        // at large text sizes nothing (Open Settings above all) is cut off.
        case .denied:
            CameraNotice(symbol: "camera.fill", text: "Camera access is off for CurbWatch.") {
                SecondaryButton(title: "Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        case .unsupported:
            CameraNotice(symbol: "camera.badge.ellipsis", text: "Live scanning isn't available on this iPhone. Choose a photo or type the plate.") {
                EmptyView()
            }
        case .unavailable:
            CameraNotice(symbol: "camera.badge.ellipsis", text: "The camera isn't available right now. Choose a photo or type the plate.") {
                EmptyView()
            }
        }
    }

    /// One update's text: each line through the plate filter, then the two-frame tracker.
    private func observe(_ lines: [String]) {
        let recognized = lines.map { RecognizedLine(text: $0, confidence: PlateCandidateFilter.liveConfidence) }
        sightings = tracker.observe(PlateCandidateFilter.candidates(in: recognized), at: .now)
    }

    /// Puts the plate in the form and goes back to it.
    private func use(_ plate: String) {
        Analytics.shared.record("plate_scan_finished", ["method": "camera", "result": "recognized"])
        apply(plate, method: "camera")
    }

    private func apply(_ plate: String, method: String) {
        picks += 1
        draft.fill(fromScan: plate, method: method)
        panel.showVehicles(.add(draft))
    }

    // MARK: Photo

    private var photoSection: some View {
        // PhotosPicker builds its label outside the main actor: read the state first.
        let isReading = isReadingPhoto
        return VStack(alignment: .leading, spacing: 10) {
            PhotosPicker(selection: $photoItem, matching: .images) {
                HStack(spacing: 8) {
                    if isReading {
                        ProgressView()
                    } else {
                        Image(systemName: "photo")
                    }
                    Text("Choose a Photo")
                }
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.soft(.large))
            .disabled(isReadingPhoto)
            Text("Photos stay on this iPhone.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
            if photoFailed {
                Text("CurbWatch couldn't read that photo. Try another, or type the plate.")
                    .font(.footnote)
                    .foregroundStyle(VehicleStyle.warningInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            } else if let photoCandidates {
                if photoCandidates.isEmpty {
                    Text("No plate text found in that photo. A closer, straighter shot works best.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                } else {
                    ScanResults(title: "Possible plate text", results: photoCandidates.map(ScanResult.init)) { plate in
                        apply(plate, method: "photo")
                    }
                }
            }
        }
    }

    /// Reads the photo's text on this iPhone. The photo itself is never kept.
    private func read(_ item: PhotosPickerItem) {
        isReadingPhoto = true
        photoFailed = false
        Task {
            do {
                if let data = try await item.loadTransferable(type: Data.self) {
                    let lines = try await PhotoTextReader.lines(in: data)
                    photoCandidates = PlateCandidateFilter.candidates(in: lines)
                } else {
                    photoFailed = true
                }
            } catch {
                photoFailed = true
            }
            let result = photoFailed ? "failed" : photoCandidates?.isEmpty == false ? "recognized" : "no_match"
            Analytics.shared.record("plate_scan_finished", ["method": "photo", "result": result])
            isReadingPhoto = false
            photoItem = nil
        }
    }
}

// MARK: - Camera access

/// Whether the live scanner can run, asked once when the page opens (and again on coming back
/// to the app, in case the camera was turned on in Settings).
private enum CameraAccess: Equatable {
    case checking, ready, denied, unsupported, unavailable

    @MainActor
    static func current() async -> CameraAccess {
        guard DataScannerViewController.isSupported else { return .unsupported }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            Analytics.shared.record("permission_result", ["permission": "camera", "result": granted ? "granted" : "denied"])
            guard granted else { return .denied }
        case .denied:
            return .denied
        case .restricted:
            return .unavailable
        @unknown default:
            return .unavailable
        }
        return DataScannerViewController.isAvailable ? .ready : .unavailable
    }
}

// MARK: - Live scanner

/// The guide every frame shares: 84% of the width and 24% of the height, 8% from the left and
/// 38% from the top, as on the web. It's also the scanner's region of interest.
private enum ScanGuide {
    static func frame(in rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + rect.width * 0.08, y: rect.minY + rect.height * 0.38,
               width: rect.width * 0.84, height: rect.height * 0.24)
    }

    static let corner: CGFloat = 10
}

/// The camera, its guide frame, and a glass caption that becomes the best plate seen. While
/// the panel isn't all the way up the camera is stopped, dimmed, and offers to start again.
private struct LiveScanner: View {
    let best: PlateDetectionTracker.Sighting?
    /// Scanning only while true (the panel is at full height).
    let isActive: Bool
    let onLines: ([String]) -> Void
    let onUse: (String) -> Void
    /// Raises the panel, which starts the camera again.
    let onResume: () -> Void
    let onUnavailable: () -> Void

    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CameraFrame {
            GeometryReader { proxy in
                ZStack(alignment: .bottom) {
                    DataScannerView(regionSize: proxy.size, isActive: isActive, onLines: onLines, onUnavailable: onUnavailable)
                        .accessibilityElement()
                        .accessibilityLabel(isActive ? Text("Camera. Point it at a license plate.") : Text("Camera, paused"))
                    GuideDim()
                        .fill(.black.opacity(0.35), style: FillStyle(eoFill: true))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    GuideOutline()
                        .stroke(.white, lineWidth: 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    if isActive {
                        GlassEffectContainer(spacing: 12) {
                            if let best {
                                chip(best)
                            } else {
                                Text("Keep the plate number inside the frame")
                                    .font(.footnote.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .glassEffect(.regular, in: .capsule)
                                    .glassEffectID("scan", in: glass)
                            }
                        }
                        .padding(12)
                        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.2), value: best?.plate)
                    } else {
                        paused
                    }
                }
            }
        }
        .animation(.smooth(duration: 0.25), value: isActive)
    }

    /// The stopped camera, dimmed, with the way to start it again.
    private var paused: some View {
        ZStack {
            Rectangle()
                .fill(.black.opacity(0.55))
                .accessibilityHidden(true)
            Button(action: onResume) {
                Label("Resume Scanning", systemImage: "camera.viewfinder")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityHint(Text("Opens the panel all the way and starts the camera"))
        }
        .transition(.opacity)
    }

    private func chip(_ sighting: PlateDetectionTracker.Sighting) -> some View {
        Button {
            onUse(sighting.plate)
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: sighting.plate)
                    .font(.title3.monospaced().weight(.bold))
                if sighting.hasLookalikes {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .imageScale(.small)
                }
                Image(systemName: "arrow.right.circle.fill")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.accentColor).interactive(), in: .capsule)
        .glassEffectID("scan", in: glass)
        .accessibilityLabel(Text("Use plate \(Text(verbatim: sighting.plate).speechSpellsOutCharacters())"))
        .accessibilityValue(sighting.hasLookalikes ? Text("Has characters that look alike. Check it against the plate.") : Text(verbatim: ""))
    }
}

/// Everything outside the guide, to dim (even-odd fill).
private struct GuideDim: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addRoundedRect(in: ScanGuide.frame(in: rect), cornerSize: CGSize(width: ScanGuide.corner, height: ScanGuide.corner), style: .continuous)
        return path
    }
}

private struct GuideOutline: Shape {
    func path(in rect: CGRect) -> Path {
        Path(roundedRect: ScanGuide.frame(in: rect), cornerRadius: ScanGuide.corner, style: .continuous)
    }
}

/// The camera's place on the page: the content's full width, 4:3, at most 360 points tall,
/// rounded like the panel's cards.
private struct CameraFrame<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Color.clear
            .aspectRatio(4 / 3, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 360)
            .overlay { content }
            .background(.fill.tertiary)
            .clipShape(.rect(cornerRadius: 22))
    }
}

/// Why the camera isn't showing, and what to do instead: a card in the camera's place, at
/// least as tall as a short camera frame and as tall as its text needs.
private struct CameraNotice<Action: View>: View {
    let symbol: String
    let text: LocalizedStringKey
    @ViewBuilder var action: Action

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            action
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 180)
        .background(.fill.tertiary, in: .rect(cornerRadius: 22))
    }
}

/// VisionKit's live text scanner. Updates come many times a second; they're sampled every
/// 0.4 s, so "two frames" means two separate looks, as on the web.
private struct DataScannerView: UIViewControllerRepresentable {
    let regionSize: CGSize
    /// Scans while true; stops the camera (and its updates) while false.
    let isActive: Bool
    let onLines: ([String]) -> Void
    let onUnavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.text()],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: true,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: false
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onLines = onLines
        context.coordinator.onUnavailable = onUnavailable
        if regionSize.width > 0, regionSize.height > 0 {
            let region = ScanGuide.frame(in: CGRect(origin: .zero, size: regionSize))
            if scanner.regionOfInterest != region { scanner.regionOfInterest = region }
        }
        if isActive {
            context.coordinator.startIfNeeded(scanner)
        } else {
            context.coordinator.pause(scanner)
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        coordinator.stop(scanner)
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onLines: ([String]) -> Void = { _ in }
        var onUnavailable: () -> Void = {}
        private var lastSample = Date.distantPast
        private var starting: Task<Void, Never>?

        /// Starts once the camera view is on screen (after this layout pass).
        func startIfNeeded(_ scanner: DataScannerViewController) {
            guard !scanner.isScanning, starting == nil else { return }
            starting = Task { @MainActor [weak self, weak scanner] in
                await Task.yield()
                defer { self?.starting = nil }
                guard !Task.isCancelled, let scanner, !scanner.isScanning else { return }
                do {
                    try scanner.startScanning()
                } catch {
                    self?.onUnavailable()
                }
            }
        }

        /// Stops the camera for now; `startIfNeeded` starts it again.
        func pause(_ scanner: DataScannerViewController) {
            starting?.cancel()
            starting = nil
            if scanner.isScanning { scanner.stopScanning() }
        }

        func stop(_ scanner: DataScannerViewController) {
            pause(scanner)
            scanner.delegate = nil
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            sample(allItems)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            sample(allItems)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            onUnavailable()
        }

        private func sample(_ items: [RecognizedItem]) {
            let now = Date.now
            guard now.timeIntervalSince(lastSample) >= 0.4 else { return }
            lastSample = now
            let lines = items.flatMap { item -> [String] in
                guard case .text(let text) = item else { return [] }
                return text.transcript.split(whereSeparator: \.isNewline).map(String.init)
            }
            if !lines.isEmpty { onLines(lines) }
        }
    }
}

// MARK: - Photo

/// Reads a still photo's text with Vision, on this iPhone.
private enum PhotoTextReader {
    static func lines(in data: Data) async throws -> [RecognizedLine] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let observations = try await request.perform(on: data)
        return observations.compactMap { observation in
            observation.topCandidates(1).first.map { RecognizedLine(text: $0.string, confidence: Double($0.confidence) * 100) }
        }
    }
}

// MARK: - Results

/// A plate the scanner offers, from a live sighting or a photo candidate.
private struct ScanResult: Identifiable {
    let plate: String
    let hasLookalikes: Bool
    var id: String { plate }

    init(_ sighting: PlateDetectionTracker.Sighting) {
        plate = sighting.plate
        hasLookalikes = sighting.hasLookalikes
    }

    init(_ candidate: PlateCandidate) {
        plate = candidate.plate
        hasLookalikes = candidate.hasLookalikes
    }
}

/// The plates to choose from, each putting itself in the form.
private struct ScanResults: View {
    let title: LocalizedStringKey
    let results: [ScanResult]
    let onUse: (String) -> Void

    var body: some View {
        RowGroup(title: title, items: results) { result in
            Button {
                onUse(result.plate)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: result.hasLookalikes ? "exclamationmark.triangle.fill" : "text.viewfinder")
                        .foregroundStyle(result.hasLookalikes ? AnyShapeStyle(VehicleStyle.warningInk) : AnyShapeStyle(.tint))
                        .frame(width: 10)
                    Text(verbatim: result.plate)
                        .font(.body.monospaced().weight(.bold))
                    Spacer(minLength: 8)
                    Text("Use")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Use plate \(Text(verbatim: result.plate).speechSpellsOutCharacters())"))
            .accessibilityValue(result.hasLookalikes ? Text("Has characters that look alike. Check it against the plate.") : Text(verbatim: ""))
            .accessibilityAddTraits(.isButton)
        }
    }
}
