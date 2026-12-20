import Cocoa
import SwiftUI
import NearbyShare
import Network
import AVFoundation
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

final class ConnectionPathEvidence: ObservableObject {
    @Published private(set) var summary = "Checking the Mac’s network path…"
    @Published private(set) var available: Bool?
    private let monitor = NWPathMonitor()
    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                self?.available = path.status == .satisfied
                let transport = path.usesInterfaceType(.wifi) ? "Wi-Fi" : path.usesInterfaceType(.wiredEthernet) ? "Ethernet" : "a network interface"
                self?.summary = path.status == .satisfied ? "macOS reports an available path via \(transport)." : "macOS does not currently report an available network path."
            }
        }
        monitor.start(queue: DispatchQueue(label: "NearbyDrop.ConnectionDoctor"))
    }
    deinit { monitor.cancel() }
}

struct ConnectionDoctorView: View {
    @ObservedObject var model: TransferModel
    var embedded: Bool = false
    var showsReportExport: Bool = false
    var onClose: (() -> Void)? = nil
    var onSelectQR: (() -> Void)? = nil
    var onSelectUSB: (() -> Void)? = nil
    @ObservedObject private var theme = ThemeManager.shared
    @StateObject private var path = ConnectionPathEvidence()
    @Environment(\.dismiss) private var dismiss
    @State private var saveError: String?

    private var primaryTint: Color {
        theme.isCustom ? theme.buttonFill : theme.presentationAccent
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if model.outgoingPhase == .failed {
                    Section("Recommended Action") {
                        Label(model.recoveryAdvice.title, systemImage: model.recoveryAdvice.symbol)
                            .font(.headline)
                        Text(model.recoveryAdvice.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if model.recoveryAdvice.reviewFiles {
                            Button("Review Selected Files") {
                                model.reviewFailedSelection()
                                close()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(primaryTint)
                        } else if model.canRetryFailedOutgoing && model.retryPeerIsNearby {
                            Button("Retry Transfer") {
                                model.retryFailedOutgoing()
                                close()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(primaryTint)
                        }
                    }
                }

                Section("Status") {
                    Label(path.summary, systemImage: path.available == true ? "checkmark.circle.fill" : "network")
                    Label(
                        model.receivingPaused ? "Receiving is paused." : "Receiving is enabled.",
                        systemImage: model.receivingPaused ? "pause.circle" : "antenna.radiowaves.left.and.right"
                    )
                    Label(
                        "\(model.devices.count) nearby receiver\(model.devices.count == 1 ? "" : "s") discovered.",
                        systemImage: "laptopcomputer.and.iphone"
                    )
                }

                if model.outgoingPhase == .waitingForReceiver {
                    Section("Approval") {
                        Label("Compare the PIN on both devices, then accept on the receiver.", systemImage: "person.crop.circle.badge.checkmark")
                    }
                }

                if let failure = model.lastTransferError {
                    Section("Last Error") {
                        Text(failure)
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                }

                Section("Actions") {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            doctorActionButtons
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Button("Search Again") {
                                    model.stopSendingDiscovery()
                                    model.startSendingDiscovery()
                                }
                                .buttonStyle(.bordered)
                                Button("Copy Snapshot") {
                                    if let report = try? DiagnosticsReportBuilder.makeJSON(from: model.diagnosticsReportSnapshot) {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(report, forType: .string)
                                    }
                                }
                                .buttonStyle(.bordered)
                            }
                            if model.receivingPaused {
                                Button("Resume Receiving") { model.setReceivingPaused(false) }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }

                    if showsReportExport {
                        Button("Export Diagnostic Report…") {
                            exportDiagnosticsReport()
                        }
                        .buttonStyle(.bordered)
                    }

                    DisclosureGroup("Technical Details") {
                        Text("Receiving: \(model.diagnosticsReportSnapshot.networkState.rawValue)\nOutgoing stage: \(model.outgoingPhase.rawValue)\nLast error: \(model.diagnosticsReportSnapshot.lastErrorCategory?.rawValue ?? "none")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(theme.isCustom || embedded ? .hidden : .automatic)

            if onClose != nil || onSelectQR != nil || onSelectUSB != nil {
                Divider()

                HStack(spacing: 8) {
                    if let onClose {
                        Button("Back", action: onClose)
                            .buttonStyle(.bordered)
                    }
                    Button("Use QR") {
                        if let onSelectQR {
                            onSelectQR()
                        } else {
                            model.tab = .receive
                            model.scanning = true
                            close()
                            NotificationCenter.default.post(name: .didFinishChoosingFiles, object: nil)
                        }
                    }
                    .buttonStyle(.bordered)

                    Button("Use USB") {
                        if let onSelectUSB {
                            onSelectUSB()
                        } else {
                            model.tab = .usb
                            close()
                            NotificationCenter.default.post(name: .didFinishChoosingFiles, object: nil)
                        }
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    if !showsReportExport && onClose == nil {
                        Button("Done", action: close)
                            .buttonStyle(.borderedProminent)
                            .tint(primaryTint)
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(.horizontal, NearbyWindowMetrics.workspacePadding)
                .padding(.vertical, 12)
            }
        }
        .alert("Could Not Save Report", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "Choose another location and try again.")
        }
        .onAppear {
            model.startSendingDiscovery()
            UsageAnalytics.recordOperational(.troubleshootingUsed)
        }
        .onExitCommand(perform: close)
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    @ViewBuilder
    private var doctorActionButtons: some View {
        if model.receivingPaused {
            Button("Resume Receiving") { model.setReceivingPaused(false) }
                .buttonStyle(.bordered)
        }
        Button("Search Again") {
            model.stopSendingDiscovery()
            model.startSendingDiscovery()
        }
        .buttonStyle(.bordered)
        Spacer()
        Button("Copy Snapshot") {
            if let report = try? DiagnosticsReportBuilder.makeJSON(from: model.diagnosticsReportSnapshot) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report, forType: .string)
            }
        }
        .buttonStyle(.bordered)
    }

    private func exportDiagnosticsReport() {
        do {
            let report = try DiagnosticsReportBuilder.makeJSON(from: model.diagnosticsReportSnapshot)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "Nearby Drop Diagnostics.json"
            panel.title = "Export Diagnostics Report"
            panel.prompt = "Save Report"
            panel.presentForInteraction { response in
                guard response == .OK, let url = panel.url else { return }
                do {
                    _ = try DiagnosticsReportBuilder.write(report, to: url)
                } catch {
                    saveError = error.localizedDescription
                }
            }
        } catch {
            saveError = error.localizedDescription
        }
    }
}

struct TextSharingView: View {
    let onShare: (String, Bool) throws -> Void
    var embedded: Bool = false
    var onClose: (() -> Void)? = nil
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isLink = false
    @State private var error: String?

    private var primaryTint: Color {
        theme.isCustom ? theme.buttonFill : theme.presentationAccent
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Send Text or a Link")
                .font(.title3.weight(.semibold))

            Toggle("This is a web link", isOn: $isLink)
                .tint(primaryTint)

            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: embedded ? 96 : 130, maxHeight: embedded ? .infinity : 150)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
                .accessibilityLabel(isLink ? "Web link to share" : "Text to share")

            HStack {
                Button("Paste") {
                    text = NSPasteboard.general.string(forType: .string) ?? ""
                }
                .buttonStyle(.bordered)
                Text("\(text.utf8.count) / 65,536 bytes")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(theme.errorColor)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Cancel", role: .cancel, action: close)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose Receiver") {
                    do { try onShare(text, isLink); close() } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
                .tint(primaryTint)
                .disabled(text.isEmpty || text.utf8.count > 65_536)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(embedded ? NearbyWindowMetrics.popoverPadding : NearbyWindowMetrics.sheetPadding)
        .frame(maxWidth: .infinity, maxHeight: embedded ? .infinity : nil, alignment: .topLeading)
        .modifier(OptionalFixedWidth(width: embedded ? nil : 460))
    }
}

struct ScreenshotSharingView: View {
    let onShare: (Data) throws -> Void
    var embedded: Bool = false
    var onClose: (() -> Void)? = nil
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var displays: [SCDisplay] = []
    @State private var selectedDisplay: CGDirectDisplayID = 0
    @State private var image: NSImage?
    @State private var png: Data?
    @State private var busy = false
    @State private var preparation: Task<Void, Never>?
    @State private var error: String?

    private var primaryTint: Color {
        theme.isCustom ? theme.buttonFill : theme.presentationAccent
    }

    private func close() {
        preparation?.cancel()
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Screenshot to Device")
                .font(.title3.weight(.semibold))

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Button("Choose a Screen…") { loadDisplays() }
                            .buttonStyle(.bordered)
                            .disabled(busy)
                        Button("Choose Image…") { chooseImage() }
                            .buttonStyle(.bordered)
                            .disabled(busy)
                    }

                    if !displays.isEmpty {
                        Picker("Display", selection: $selectedDisplay) {
                            ForEach(Array(displays.enumerated()), id: \.element.displayID) { index, display in
                                Text("Display \(index + 1) · \(display.width) × \(display.height)").tag(display.displayID)
                            }
                        }
                        Button("Capture Selected Display") { capture() }
                            .buttonStyle(.bordered)
                            .disabled(busy)
                    }

                    if let image {
                        GroupBox {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: embedded ? 160 : 220)
                                .accessibilityLabel("Screenshot preview")
                        }
                    } else if !busy {
                        GroupBox {
                            ContentUnavailableView(
                                "No Screenshot Selected",
                                systemImage: "camera.viewfinder"
                            )
                            .frame(maxWidth: .infinity, minHeight: embedded ? 132 : 96)
                        }
                    }

                    if busy { ProgressView("Preparing screenshot…") }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(theme.errorColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)

            HStack {
                Button("Cancel", role: .cancel, action: close)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose Receiver") {
                    guard let png else { return }
                    do { try onShare(png); close() } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
                .tint(primaryTint)
                .disabled(png == nil || busy)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(embedded ? NearbyWindowMetrics.popoverPadding : NearbyWindowMetrics.sheetPadding)
        .frame(maxWidth: .infinity, maxHeight: embedded ? .infinity : nil, alignment: .topLeading)
        .modifier(OptionalFixedWidth(width: embedded ? nil : 460))
        .onDisappear { preparation?.cancel() }
    }

    private func loadDisplays() {
        busy = true; error = nil
        preparation = Task { @MainActor in
            defer { busy = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                displays = content.displays
                selectedDisplay = displays.first?.displayID ?? 0
                if displays.isEmpty { error = "No capturable displays were returned. You can choose an existing screenshot instead." }
            } catch { if !Task.isCancelled { self.error = "Screen capture access is unavailable. Review Screen & System Audio Recording in System Settings, or choose an existing image." } }
        }
    }
    private func capture() {
        guard let display = displays.first(where: { $0.displayID == selectedDisplay }) else { return }
        busy = true; error = nil
        preparation = Task { @MainActor in
            defer { busy = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                let excluded = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
                let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
                let configuration = SCStreamConfiguration()
                let scale = min(1, 4096.0 / Double(max(display.width, display.height)))
                configuration.width = max(1, Int(Double(display.width) * scale))
                configuration.height = max(1, Int(Double(display.height) * scale))
                configuration.showsCursor = false
                let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                try Task.checkCancellation()
                let rep = NSBitmapImageRep(cgImage: cgImage)
                guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileReadCorruptFile) }
                guard data.count <= 50 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                image = NSImage(cgImage: cgImage, size: .zero); png = data
            } catch { if !Task.isCancelled { self.error = "Could not capture this display. Try choosing an existing screenshot." } }
        }
    }
    private func chooseImage() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.png, .jpeg, .heic]; panel.allowsMultipleSelection = false
        panel.presentForInteraction { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey])
                guard (values.fileSize ?? Int.max) <= 50 * 1024 * 1024,
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 4096,
                        kCGImageSourceCreateThumbnailWithTransform: true
                      ] as CFDictionary),
                      let data = NSBitmapImageRep(cgImage: thumbnail).representation(using: .png, properties: [:]),
                      data.count <= 50 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                image = NSImage(cgImage: thumbnail, size: .zero); png = data; error = nil
            } catch { self.error = "Choose a readable image smaller than 50 MB." }
        }
    }
}

private struct OptionalFixedWidth: ViewModifier {
    let width: CGFloat?
    func body(content: Content) -> some View {
        if let width {
            content.frame(width: width).nearbyThemedWindow(usesContainerBackground: false)
        } else {
            content
        }
    }
}
