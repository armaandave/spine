import AVFoundation
import SwiftUI
import Vision
import VisionKit

/// Reads a book's ISBN from its barcode or the copyright page, or takes it typed when there's no camera to use.
struct BookScannerView: View {
    private enum Camera {
        case asking, ready, denied, unavailable
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var camera = Camera.asking
    @State private var isTyping = false
    @State private var typedISBN = ""
    @State private var foundOtherBarcode = false
    @FocusState private var isFieldFocused: Bool
    let viewModel: BookEditionViewModel
    let title: String
    let onSaved: () -> Void
    let onOpenBook: (MediaRef) -> Void

    private var isLooking: Bool { viewModel.lookup == .looking }
    private var showsCamera: Bool { camera == .ready && !isTyping }

    var body: some View {
        NavigationStack {
            Group {
                switch camera {
                case .asking:
                    Color.black.ignoresSafeArea()
                case .ready where !isTyping:
                    cameraPage
                default:
                    typingPage
                }
            }
            .navigationTitle("Scan book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                if camera != .asking, !showsCamera {
                    ToolbarItem(placement: .confirmationAction) {
                        if isLooking {
                            ProgressView()
                        } else {
                            Button(role: .confirm) { lookUpTyped() }
                                .disabled(BookISBN.normalized(typedISBN) == nil)
                                .accessibilityLabel("Look up")
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { await askForCamera() }
        .alert("Couldn't look it up", isPresented: showsFailure, presenting: failure) { failure in
            Button("Try again") { lookUp(failure.isbn, again: true) }
            Button("Cancel", role: .cancel) { viewModel.scanAgain() }
        } message: { failure in
            Text(failure.message)
        }
        .alert(otherBook?.book.title ?? "", isPresented: showsOtherBook, presenting: otherBook) { found in
            Button("Open that book") {
                viewModel.scanAgain()
                onOpenBook(found.book.ref)
            }
            Button("Use for \(title)") { use(found.edition) }
            Button("Scan again", role: .cancel) { viewModel.scanAgain() }
        } message: { _ in
            Text("This copy isn't \(title).")
        }
        .sensoryFeedback(.impact, trigger: isLooking) { _, looking in looking }
    }

    // MARK: The camera

    private var cameraPage: some View {
        BookScannerCamera(isScanning: viewModel.lookup == .none) { isbn in
            foundOtherBarcode = false
            lookUp(isbn)
        } onOtherBarcode: {
            foundOtherBarcode = true
        } onUnavailable: {
            camera = .unavailable
        }
        .ignoresSafeArea()
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.9), lineWidth: 3)
                .frame(width: 290, height: 180)
                .overlay { if isLooking { ProgressView().controlSize(.large).tint(.white) } }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 16) {
                Text(foundOtherBarcode
                    ? "That barcode isn't an ISBN. Try inside the cover, or the copyright page."
                    : "Barcode on the back, or ISBN on the copyright page")
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                Button("Type ISBN") {
                    isTyping = true
                    isFieldFocused = true
                }
                .font(.headline)
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(isLooking)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }

    /// Settings can turn the camera off, and a simulator has none.
    private func askForCamera() async {
        guard camera == .asking else { return }
        guard DataScannerViewController.isSupported else {
            camera = .unavailable
            isFieldFocused = true
            return
        }
        let isAllowed = await AVCaptureDevice.requestAccess(for: .video)
        camera = isAllowed ? (DataScannerViewController.isAvailable ? .ready : .unavailable) : .denied
        if camera == .unavailable { isFieldFocused = true }
    }

    // MARK: Typing

    private var typingPage: some View {
        Form {
            Section {
                TextField("ISBN", text: $typedISBN)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .monospacedDigit()
                    .focused($isFieldFocused)
                    .onSubmit(lookUpTyped)
                    .disabled(isLooking)
                    .accessibilityIdentifier("scan.isbn")
            } footer: {
                Text(typingNote)
            }
            if camera == .denied {
                Section {
                    Button("Allow the camera in Settings") {
                        if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                    }
                }
            } else if camera == .ready {
                Section {
                    Button("Use the camera", systemImage: "barcode.viewfinder") { isTyping = false }
                }
            }
        }
    }

    private var typingNote: String {
        let typed = typedISBN.filter { $0.isNumber || $0 == "X" || $0 == "x" }.count
        if typed == 13 || (typed == 10 && !typedISBN.hasPrefix("97")), BookISBN.normalized(typedISBN) == nil {
            return "That number isn't an ISBN. Check its digits."
        }
        let place = "It's above the barcode, or on the copyright page."
        return camera == .unavailable ? "The camera isn't available here. \(place)" : place
    }

    // MARK: Looking it up

    private func lookUpTyped() {
        guard let isbn = BookISBN.normalized(typedISBN) else { return }
        lookUp(isbn)
    }

    private func lookUp(_ isbn: String, again: Bool = false) {
        if again { viewModel.scanAgain() }
        guard viewModel.lookup == .none else { return }
        Task { end(await viewModel.lookUp(isbn)) }
    }

    private func use(_ edition: BookEdition) {
        viewModel.scanAgain()
        Task { end(await viewModel.use(edition, isbn: edition.isbn13 ?? edition.isbn10 ?? "")) }
    }

    private func end(_ end: BookEditionViewModel.ScanEnd) {
        switch end {
        case .saved: onSaved()
        case .needsPages: dismiss()
        case .stay: break
        }
    }

    private var failure: (isbn: String, message: String)? {
        if case let .failed(isbn, message) = viewModel.lookup { (isbn, message) } else { nil }
    }

    private var otherBook: (edition: BookEdition, book: BookScanResult.Book)? {
        if case let .otherBook(edition, book) = viewModel.lookup { (edition, book) } else { nil }
    }

    /// Every button says what happens next, so the alert closing by itself changes nothing.
    private var showsFailure: Binding<Bool> { Binding(get: { failure != nil }, set: { _ in }) }
    private var showsOtherBook: Binding<Bool> { Binding(get: { otherBook != nil }, set: { _ in }) }
}

/// The live camera, reading barcodes and printed text.
private struct BookScannerCamera: UIViewControllerRepresentable {
    let isScanning: Bool
    let onISBN: (String) -> Void
    let onOtherBarcode: () -> Void
    let onUnavailable: () -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean13]), .text()],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isGuidanceEnabled: false,
            isHighlightingEnabled: false
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.camera = self
        if isScanning, !scanner.isScanning {
            do { try scanner.startScanning() } catch { Task { onUnavailable() } }
        } else if !isScanning, scanner.isScanning {
            scanner.stopScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator _: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(camera: self) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var camera: BookScannerCamera

        init(camera: BookScannerCamera) { self.camera = camera }

        func dataScanner(_: DataScannerViewController, didAdd _: [RecognizedItem], allItems: [RecognizedItem]) {
            read(allItems)
        }

        func dataScanner(_: DataScannerViewController, didUpdate _: [RecognizedItem], allItems: [RecognizedItem]) {
            read(allItems)
        }

        func dataScanner(
            _: DataScannerViewController,
            becameUnavailableWithError _: DataScannerViewController.ScanningUnavailable
        ) {
            camera.onUnavailable()
        }

        /// The barcode first: a copyright page can name several copies, and the barcode is this one's.
        private func read(_ items: [RecognizedItem]) {
            guard camera.isScanning else { return }
            var barcodes: [String] = []
            var texts: [String] = []
            for item in items {
                switch item {
                case let .barcode(barcode): barcode.payloadStringValue.map { barcodes.append($0) }
                case let .text(text): texts.append(text.transcript)
                @unknown default: break
                }
            }
            if let isbn = barcodes.lazy.compactMap(BookISBN.normalized).first
                ?? texts.lazy.compactMap(BookISBN.find).first {
                camera.onISBN(isbn)
            } else if !barcodes.isEmpty {
                camera.onOtherBarcode()
            }
        }
    }
}
