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

final class ConnectionDoctorWindowController: NSWindowController, NSWindowDelegate {
    private let model: TransferModel

    init(model: TransferModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Connection Doctor"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 440, height: 360)
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: ConnectionDoctorView(model: model, onClose: { [weak self] in self?.close() }))
    }

    required init?(coder: NSCoder) { nil }

    func show() {
        model.startSendingDiscovery()
        UsageAnalytics.recordOperational(.troubleshootingUsed)
        window?.positionOnInteractionScreen()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if model.tab != .send && !model.showingQR { model.stopSendingDiscovery() }
    }
}

struct ConnectionDoctorView: View {
    @ObservedObject var model: TransferModel
    var onClose: (() -> Void)? = nil
    @ObservedObject private var theme = ThemeManager.shared
    @StateObject private var path = ConnectionPathEvidence()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
        ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            Label("Connection Doctor", systemImage: "stethoscope").font(NearbyTypography.pageTitle)
            Text("Find the next useful step, using what this Mac can actually observe.").foregroundStyle(theme.secondaryText)
            VStack(alignment: .leading, spacing: 12) {
                Label(path.summary, systemImage: path.available == true ? "checkmark.circle" : "network")
                Label(model.receivingPaused ? "Receiving is paused on this Mac." : "Receiving is enabled on this Mac.", systemImage: model.receivingPaused ? "pause.circle" : "antenna.radiowaves.left.and.right")
                Label("\(model.devices.count) recipients discovered in the current session.", systemImage: "laptopcomputer.and.iphone")
                Text("On the other device, open Quick Share, make it visible, and check its connection to a reachable local network.").foregroundStyle(theme.secondaryText)
            }.padding(14).nearbyCardSurface()
            DisclosureGroup("Technical details and limits") {
                Text("Receiving state: \(model.diagnosticsReportSnapshot.networkState.rawValue). Outgoing stage: \(model.outgoingPhase.rawValue). Last error category: \(model.diagnosticsReportSnapshot.lastErrorCategory?.rawValue ?? "none").\n\nA usable network path does not prove that both devices share a reachable network. macOS does not expose a reliable public permission-granted query for local-network access here. This tool cannot inspect the phone’s Quick Share settings, verify its client compatibility, or diagnose the router from this snapshot. Wi-Fi and Ethernet paths may both be valid.")
                    .font(NearbyTypography.supporting).foregroundStyle(theme.secondaryText).textSelection(.enabled).padding(.top, 6)
            }
            HStack {
                if model.receivingPaused {
                    Button("Resume Receiving") { model.setReceivingPaused(false) }.buttonStyle(.nearbySecondary)
                }
                Button("Search Again") { model.stopSendingDiscovery(); model.startSendingDiscovery() }.buttonStyle(.nearbySecondary)
            }
            Text("QR pairing still needs its supported network connection. USB needs an unlocked phone in File transfer mode.")
                .font(NearbyTypography.supporting).foregroundStyle(theme.secondaryText)
        }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
        }
        Divider()
        HStack {
            Button("Use QR") {
                model.tab = .receive
                model.scanning = true
                close()
                NotificationCenter.default.post(name: .didFinishChoosingFiles, object: nil)
            }.buttonStyle(.nearbySecondary)
            Button("Use USB") {
                model.tab = .usb
                close()
                NotificationCenter.default.post(name: .didFinishChoosingFiles, object: nil)
            }.buttonStyle(.nearbySecondary)
            Spacer()
            Button("Done", action: close).buttonStyle(.nearbyPrimary).keyboardShortcut(.defaultAction)
        }.padding(16)
        }.frame(minWidth: 440, minHeight: 360).nearbyThemedWindow()
        .onExitCommand(perform: close)
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }
}

struct TextSharingView: View {
    let onShare: (String, Bool) throws -> Void
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isLink = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send Text or a Link").font(NearbyTypography.pageTitle)
            Text("The receiver gets a UTF-8 .txt file. Native text/link payload interoperability has not been verified.")
                .foregroundStyle(theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            Toggle("This is a web link", isOn: $isLink)
            TextEditor(text: $text).font(.body).frame(height: 150).nearbyControlSurface()
                .accessibilityLabel(isLink ? "Web link to share" : "Text to share")
            HStack {
                Button("Paste") { text = NSPasteboard.general.string(forType: .string) ?? "" }.buttonStyle(.nearbySecondary)
                Text("\(text.utf8.count) / 65,536 bytes").font(NearbyTypography.supporting).foregroundStyle(theme.secondaryText)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(theme.errorColor) }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.nearbySecondary).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose Receiver") {
                    do { try onShare(text, isLink); dismiss() } catch { self.error = error.localizedDescription }
                }.buttonStyle(.nearbyPrimary).disabled(text.isEmpty || text.utf8.count > 65_536)
            }
        }.padding(22).frame(width: 490).nearbyThemedWindow()
    }
}

struct ScreenshotSharingView: View {
    let onShare: (Data) throws -> Void
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var displays: [SCDisplay] = []
    @State private var selectedDisplay: CGDirectDisplayID = 0
    @State private var image: NSImage?
    @State private var png: Data?
    @State private var busy = false
    @State private var preparation: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Screenshot to Device").font(NearbyTypography.pageTitle)
            Text("Capture one display after granting macOS permission, or choose an existing image. Review it before sharing.")
                .foregroundStyle(theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Choose a Screen…") { loadDisplays() }.buttonStyle(.nearbySecondary).disabled(busy)
                Button("Choose Image…") { chooseImage() }.buttonStyle(.nearbySecondary).disabled(busy)
            }
            if !displays.isEmpty {
                Picker("Display", selection: $selectedDisplay) {
                    ForEach(Array(displays.enumerated()), id: \.element.displayID) { index, display in
                        Text("Display \(index + 1) · \(display.width) × \(display.height)").tag(display.displayID)
                    }
                }
                Button("Capture Selected Display") { capture() }.buttonStyle(.nearbySecondary).disabled(busy)
            }
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 220)
                    .accessibilityLabel("Screenshot preview; review for private information")
                Text("Check for private information. Nothing is sent until you choose a receiver and start the transfer.")
                    .font(NearbyTypography.supporting).foregroundStyle(theme.secondaryText)
            }
            Text("Images are scaled to at most 4,096 pixels per side.").font(NearbyTypography.supporting).foregroundStyle(theme.secondaryText)
            if busy { ProgressView("Preparing screenshot…") }
            if let error { Text(error).foregroundStyle(theme.errorColor).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Cancel", role: .cancel) { preparation?.cancel(); dismiss() }
                    .buttonStyle(.nearbySecondary).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose Receiver") {
                    guard let png else { return }
                    do { try onShare(png); dismiss() } catch { self.error = error.localizedDescription }
                }.buttonStyle(.nearbyPrimary).disabled(png == nil || busy)
            }
        }.padding(22).frame(width: 540).nearbyThemedWindow()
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
        panel.begin { response in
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
