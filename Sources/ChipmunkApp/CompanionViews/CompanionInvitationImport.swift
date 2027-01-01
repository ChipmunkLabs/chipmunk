import SwiftUI
#if os(iOS)
import AVFoundation
import Vision
import VisionKit
#endif

/// Scanning/pasting only prepares an editable invitation. The caller must
/// still require a separate Pair button and the existing encrypted,
/// fingerprint-confirmed Mac approval. Never open QR data as a URL.
struct CompanionInvitationImport: View {
    let use: (DeviceLinkInvitationPayload) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var candidate: DeviceLinkInvitationPayload?
    @State private var issue: String?
    #if os(iOS)
    @State private var scanRequested = false
    @State private var scanning = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Import a Mac invitation", systemImage: "qrcode").font(.title2.bold())
            Text("Use a current Chipmunk QR from your Mac or paste its invitation text from a trusted source. Nothing connects automatically.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let candidate {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    VStack(alignment: .leading, spacing: 10) {
                        if candidate.current(at: timeline.date) {
                            Label("Invitation ready to review", systemImage: "lock.shield")
                                .font(.headline)
                            LabeledContent("Private address", value: candidate.address)
                            LabeledContent("Forwarded port", value: String(candidate.port))
                            LabeledContent("One-time code", value: "Hidden")
                            LabeledContent("Expires", value: candidate.expires.formatted(date: .omitted, time: .shortened))
                            Button("Use details in pairing form") {
                                guard candidate.current(at: Date()) else {
                                    issue = "The invitation expired. Create a new one on the Mac."; self.candidate = nil; return
                                }
                                use(candidate)
                                self.candidate = nil
                                dismiss()
                            }.buttonStyle(CompanionPrimary()).accessibilityIdentifier("use-imported-invitation")
                            Text("Review or edit the imported details, then choose Pair. Compare the verification values on both devices.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Label("Invitation expired", systemImage: "clock.badge.exclamationmark")
                                .font(.headline)
                            Text("Create a fresh invitation on the Mac.").font(.callout).foregroundStyle(.secondary)
                        }
                        Button("Import a different invitation") {
                            self.candidate = nil; issue = nil
                        }.buttonStyle(.bordered)
                    }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
                }
            } else {
                #if os(iOS)
                if scanning {
                    CompanionInvitationQRScanner(active: phase == .active, accept: accept,
                        unavailable: scannerUnavailable)
                        .frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 13))
                    Text("Hold your current Chipmunk invitation QR in the frame. Other QR formats are ignored.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Stop scanning") { stopCamera() }.buttonStyle(.bordered)
                } else {
                    Button {
                        issue = nil
                        scanRequested = true
                    } label: {
                        Label("Scan invitation QR", systemImage: "camera.viewfinder")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.borderedProminent)
                        .disabled(scanRequested || !DataScannerViewController.isSupported)
                        .accessibilityIdentifier("scan-invitation")
                    if !DataScannerViewController.isSupported {
                        Text("Camera QR scanning is unavailable on this device. Use paste or the manual pairing form.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if scanRequested {
                        ProgressView("Checking camera permission…").font(.caption)
                    }
                }
                #endif
                PasteButton(payloadType: String.self) { values in
                    guard values.count == 1, let text = values.first else {
                        issue = "Paste one current Chipmunk invitation."; return
                    }
                    _ = accept(text)
                }.buttonStyle(.bordered).accessibilityLabel("Paste invitation text").accessibilityIdentifier("paste-invitation")
                #if os(iOS)
                Text("The scanner reads QR text only; Chipmunk does not capture, save or transmit camera images. The invitation stays in memory until you use or discard it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                #else
                Text("Pasted invitation text stays in memory until you use or discard it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                #endif
            }
            if let issue { Label(issue, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange) }
            Spacer(minLength: 0)
            Button("Back to manual pairing") { discard(); dismiss() }.buttonStyle(.bordered)
        }.padding(22).frame(maxWidth: 560)
            #if os(macOS)
            .frame(width: 510).frame(minHeight: 430)
            #endif
            #if os(iOS)
            .task(id: scanRequested) {
                guard scanRequested else { return }
                guard DataScannerViewController.isSupported else { scannerUnavailable(); return }
                let allowed: Bool
                switch AVCaptureDevice.authorizationStatus(for: .video) {
                case .authorized: allowed = true
                case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
                case .denied, .restricted: allowed = false
                @unknown default: allowed = false
                }
                guard !Task.isCancelled, scanRequested else { return }
                guard allowed else {
                    stopCamera()
                    issue = "Camera access is not allowed. Enable it in Settings if you want to scan, or use paste or manual pairing."
                    return
                }
                guard DataScannerViewController.isAvailable else { scannerUnavailable(); return }
                scanning = true
            }
            #endif
            .task(id: candidate?.expires) {
                guard let expiry = candidate?.expires else { return }
                try? await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                guard !Task.isCancelled, candidate?.expires == expiry else { return }
                candidate = nil
                issue = "This invitation expired. Create a fresh invitation on the Mac."
            }
            .onChange(of: phase) { current in
                if current == .background { discard() }
            }
            .onDisappear { discard() }
            .overlay {
                if phase != .active {
                    ZStack { Color.companionPaper.ignoresSafeArea(); CompanionMark(size: 54) }
                        .accessibilityHidden(true)
                }
            }
            .privacySensitive()
    }

    private func accept(_ text: String) -> Bool {
        do {
            let payload = try DeviceLinkInvitationPayload.decode(text)
            stopCamera()
            candidate = payload
            issue = nil
            return true
        } catch {
            // Never show or retain an arbitrary QR's input, address or secret.
            issue = error.localizedDescription
            return false
        }
    }
    private func stopCamera() {
        #if os(iOS)
        scanning = false; scanRequested = false
        #endif
    }
    private func discard() { stopCamera(); candidate = nil; issue = nil }
    #if os(iOS)
    private func scannerUnavailable() {
        stopCamera()
        issue = "QR scanning is unavailable. Use paste or the manual pairing form."
    }
    #endif
}

#if os(iOS)
private struct CompanionInvitationQRScanner: UIViewControllerRepresentable {
    let active: Bool
    let accept: (String) -> Bool
    let unavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(accept: accept, unavailable: unavailable) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced, recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true, isGuidanceEnabled: true, isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.accept = accept
        context.coordinator.unavailable = unavailable
        context.coordinator.update(controller, active: active)
    }
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.update(controller, active: false)
        controller.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var accept: (String) -> Bool
        var unavailable: () -> Void
        private var starting: Task<Void, Never>?
        private var active = false
        init(accept: @escaping (String) -> Bool, unavailable: @escaping () -> Void) {
            self.accept = accept; self.unavailable = unavailable
        }
        func update(_ controller: DataScannerViewController, active: Bool) {
            self.active = active
            guard active else {
                starting?.cancel(); starting = nil
                if controller.isScanning { controller.stopScanning() }
                return
            }
            guard !controller.isScanning, starting == nil else { return }
            starting = Task { @MainActor [weak self, weak controller] in
                // Wait for the representable to actually attach; cancel if
                // the sheet leaves the screen before the camera can start.
                for _ in 0..<12 {
                    guard !Task.isCancelled, let self, self.active, let controller else { return }
                    if controller.viewIfLoaded?.window != nil { break }
                    try? await Task.sleep(for: .milliseconds(35))
                }
                guard !Task.isCancelled, let self, self.active, let controller else { return }
                self.starting = nil
                guard controller.viewIfLoaded?.window != nil, DataScannerViewController.isAvailable else {
                    self.unavailable(); return
                }
                do { if !controller.isScanning { try controller.startScanning() } }
                catch { self.unavailable() }
            }
        }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems where active {
                if consume(item, from: dataScanner) { break }
            }
        }
        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            if active { _ = consume(item, from: dataScanner) }
        }
        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            update(dataScanner, active: false)
            unavailable()
        }
        private func consume(_ item: RecognizedItem, from controller: DataScannerViewController) -> Bool {
            guard case .barcode(let barcode) = item, let value = barcode.payloadStringValue else { return false }
            if accept(value) {
                update(controller, active: false)
                return true
            }
            return false
        }
    }
}
#endif
