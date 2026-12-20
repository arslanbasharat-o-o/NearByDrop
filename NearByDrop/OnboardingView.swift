import Cocoa
import SwiftUI
import AVFoundation

final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    static var current: OnboardingWindowController?

    let onFinished: () -> Void
    private var hasFinished = false

    static func showOnboarding(onFinished: @escaping () -> Void = {}) {
        if let existing = current {
            existing.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            existing.window?.makeKeyAndOrderFront(nil)
            existing.window?.makeFirstResponder(nil)
            return
        }
        let controller = OnboardingWindowController(onFinished: onFinished)
        current = controller
        controller.window?.positionOnInteractionScreen()
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.window?.makeFirstResponder(nil)
    }

    init(onFinished: @escaping () -> Void) {
        self.onFinished = onFinished
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: NearbyWindowMetrics.onboardingContentSize),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Nearby Drop"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("NearByDropOnboardingV4")
        window.setContentSize(NearbyWindowMetrics.onboardingContentSize)
        window.contentMinSize = NearbyWindowMetrics.onboardingMinimumContentSize
        window.center()
        super.init(window: window)
        window.delegate = self
        let hosting = NSHostingController(rootView: OnboardingView(onFinish: { [weak self] in
            self?.finish()
        }))
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(NearbyWindowMetrics.onboardingContentSize)
    }

    required init?(coder: NSCoder) { return nil }

    func finish(acceptedDiagnostics: Bool = true) {
        guard !hasFinished else { return }
        hasFinished = true
        UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
        if acceptedDiagnostics {
            UserDefaults.standard.set(true, forKey: "diagnosticsDisclosureSeen")
            UsageAnalytics.start()
            UsageAnalytics.recordOperational(.onboardingCompleted)
        }
        window?.orderOut(nil)
        close()
        OnboardingWindowController.current = nil
        onFinished()
    }

    func windowWillClose(_ notification: Notification) {
        finish(acceptedDiagnostics: false)
    }
}

struct OnboardingView: View {
    let onFinish: () -> Void
    var embedded: Bool = false
    @ObservedObject private var theme = ThemeManager.shared
    @State private var currentStep = 0
    @State private var cameraAllowed: Bool = false
    @State private var isPreview = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let stepCount = 7

    init(onFinish: @escaping () -> Void, embedded: Bool = false) {
        self.onFinish = onFinish
        self.embedded = embedded
    }

#if DEBUG
    init(onFinish: @escaping () -> Void, previewStep: Int) {
        self.onFinish = onFinish
        _currentStep = State(initialValue: min(max(previewStep, 0), 6))
        _isPreview = State(initialValue: true)
    }
#endif

    private var stepTitle: String {
        ["Welcome to Nearby Drop", "Send to Android", "Receive on Your Mac", "Pair with QR", "Connect with USB", "Make It Yours", "Privacy and Diagnostics"][currentStep]
    }

    private var primaryTint: Color {
        theme.isCustom ? theme.buttonFill : theme.presentationAccent
    }

    private var edgePadding: CGFloat {
        embedded ? NearbyWindowMetrics.workspacePadding : NearbyWindowMetrics.onboardingPadding
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(stepTitle)
                        .font(.title.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Text("Step \(currentStep + 1) of \(stepCount)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                ProgressView(value: Double(currentStep + 1), total: Double(stepCount))
                    .progressViewStyle(.linear)
                    .tint(theme.presentationAccent)
                    .accessibilityLabel("Onboarding progress")
                    .accessibilityValue("Step \(currentStep + 1) of \(stepCount)")
            }
            .padding(.horizontal, edgePadding)
            .padding(.top, 20)
            .padding(.bottom, 14)

            Divider()

            CenteredScrollView(alignment: .center, horizontalPadding: edgePadding, verticalPadding: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    stepContent
                }
                .frame(maxWidth: embedded ? 620 : .infinity, alignment: .leading)
            }

            Divider()

            HStack(spacing: 12) {
                if currentStep > 0 {
                    Button("Back") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { currentStep -= 1 }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                }

                Spacer()

                if currentStep < stepCount - 1 {
                    Button("Skip to Privacy") {
                        currentStep = stepCount - 1
                    }
                    .buttonStyle(.borderless)
                }

                Button(footerActionTitle) {
                    if currentStep == stepCount - 1 {
                        if embedded {
                            currentStep = 0
                        } else {
                            onFinish()
                        }
                    } else {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { currentStep += 1 }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(primaryTint)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, edgePadding)
            .padding(.vertical, 14)
        }
        .modifier(OnboardingWindowChrome(embedded: embedded))
        .onAppear {
            checkPermissions()
        }
    }

    private var footerActionTitle: String {
        if currentStep == stepCount - 1 {
            return embedded ? "Start Over" : "Get Started"
        }
        return "Continue"
    }

    @ViewBuilder
    private var stepContent: some View {
        switch currentStep {
        case 0:
            welcomeContent
        case 1:
            onboardingFeatureBox(
                icon: "paperplane.fill",
                title: "Choose Files, Then a Nearby Receiver",
                detail: "Open Quick Share on the receiving device and make it discoverable. Choose files in Send, select the device, and confirm the transfer there. Both devices need a reachable local network."
            )
        case 2:
            onboardingFeatureBox(
                icon: "arrow.down.circle.fill",
                title: "Stay Visible, Stay in Control",
                detail: "Keep receiving enabled on your Mac. Select this Mac in Quick Share on the other device. Review the incoming request and accept or decline it. Favorites never bypass approval."
            )
        case 3:
            cameraPermissionContent
        case 4:
            wirelessAndUSBContent
        case 5:
            appearanceStepContent
        default:
            diagnosticsCard
        }
    }

    private var welcomeContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Image("BrandLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .clipShape(.rect(cornerRadius: 14))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Nearby Drop")
                        .font(.title2.weight(.semibold))
                    Text("Quick Share between your Mac and compatible Android or Windows clients, plus Android USB file management.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Menu Bar Transfers")
                                .font(.headline)
                            Text("Drop files on the menu bar icon or open Send, Receive, and Transfers anytime.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "arrow.up.arrow.down")
                            .foregroundStyle(theme.presentationAccent)
                    }
                    Divider()
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sharing Workspace")
                                .font(.headline)
                            Text("Queue sends, manage project folders, prepare photo recipes, and browse USB storage.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "sidebar.left")
                            .foregroundStyle(theme.presentationAccent)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func onboardingFeatureBox(icon: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                HStack(spacing: 14) {
                    Image(systemName: icon)
                        .font(.system(size: 32))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(theme.presentationAccent)
                        .frame(width: 48, height: 48)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(6)
            }

            Text(detail)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var wirelessAndUSBContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "wifi")
                            .font(.title)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(theme.presentationAccent)
                        Text("Wireless")
                            .font(.headline)
                        Text("Local network Quick Share over Wi-Fi or Ethernet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "cable.connector")
                            .font(.title)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(theme.presentationAccent)
                        Text("USB")
                            .font(.headline)
                        Text("Browse and import files from Android MTP storage.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }

            Text("Use a data cable, unlock the phone, and choose File transfer / Android Auto on Android. Open USB in Nearby Drop to browse, upload, or download. USB is a separate workflow; it does not resume an interrupted wireless transfer.")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var appearanceStepContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Standard Appearance", selection: $theme.currentTheme) {
                ForEach([AppTheme.system, .light, .dark]) { option in
                    Label(option.rawValue, systemImage: option.icon).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .tint(primaryTint)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                ForEach(AppTheme.allCases.filter { $0.palette != nil }) { appearance in
                    let isSelected = theme.resolvedTheme == appearance
                    let palette = appearance.palette
                    Button {
                        theme.currentTheme = appearance
                    } label: {
                        GroupBox {
                            HStack(spacing: 10) {
                                Image(systemName: appearance.icon)
                                    .font(.title3)
                                    .foregroundStyle(palette?.accent ?? .accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(appearance.rawValue)
                                        .font(.callout.weight(isSelected ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                    Text(appearance.colorScheme == .light ? "Light" : "Dark")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(theme.presentationAccent)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(theme.presentationAccent, lineWidth: 2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isSelected ? "Selected" : "Not selected")
                }
            }
            .padding(2)
        }
    }

    private var cameraPermissionContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                HStack(spacing: 14) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 36))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(theme.presentationAccent)
                        .frame(width: 56, height: 56)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Camera Access")
                            .font(.headline)
                        Text("Used only to scan pairing QR codes.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(6)
            }

            cameraPermissionAction
                .frame(maxWidth: .infinity)
        }
    }

    private var diagnosticsCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Label("Automatic Diagnostic Reports", systemImage: "chart.bar.doc.horizontal")
                    .font(.headline)

                Text("This build sends reports automatically after setup. There is no in-app switch. Reports include app and macOS versions, Mac hardware model, this Mac’s name, and nearby device name and type after successful wireless transfers. No file names or contents.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                DisclosureGroup("Timing and Installation Details") {
                    Text("Reports also record first launch and app opens, using a random installation ID and hour-rounded timestamps. Operational reports add transfer starts/outcomes, retries, USB operations, error categories, bucketed sizes/counts/timings and queue depth, with minute-rounded timestamps. Reports are retained for 90 days; up to 200 pending reports can remain on this Mac for seven days.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var cameraPermissionAction: some View {
        if isPreview {
            Button {
            } label: {
                Label(cameraAllowed ? "Camera Is Enabled" : "Enable Camera…", systemImage: "camera")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(primaryTint)
            .controlSize(.large)
            .disabled(cameraAllowed)
        } else if cameraAllowed {
            Label("Camera access allowed", systemImage: "checkmark.circle.fill")
                .foregroundStyle(theme.successColor)
        } else if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            Button(action: requestCamera) {
                Label("Allow Camera…", systemImage: "camera")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        } else if AVCaptureDevice.authorizationStatus(for: .video) == .denied {
            Button("Open Camera Settings") {
                guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else { return }
                NSWorkspace.shared.open(url)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        } else {
            EmptyView()
        }
    }

    private func checkPermissions() {
        guard !isPreview else { return }
        cameraAllowed = (AVCaptureDevice.authorizationStatus(for: .video) == .authorized)
    }

    private func requestCamera() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                self.cameraAllowed = granted
            }
        }
    }
}

#if DEBUG
#Preview("Onboarding · Welcome") {
    FigmaCanvasPreview { OnboardingView(onFinish: {}, previewStep: 0) }
}
#Preview("Onboarding · Wireless and USB") {
    FigmaCanvasPreview { OnboardingView(onFinish: {}, previewStep: 4) }
}
#Preview("Onboarding · Camera permission") {
    FigmaCanvasPreview { OnboardingView(onFinish: {}, previewStep: 3) }
}
#endif

private struct OnboardingWindowChrome: ViewModifier {
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            content
                .frame(
                    minWidth: NearbyWindowMetrics.onboardingMinimumContentSize.width,
                    minHeight: NearbyWindowMetrics.onboardingMinimumContentSize.height,
                    alignment: .topLeading
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .nearbyThemedWindow()
        }
    }
}
