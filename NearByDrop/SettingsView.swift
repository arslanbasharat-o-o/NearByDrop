import Cocoa
import SwiftUI
import ServiceManagement
import NearbyShare
import UniformTypeIdentifiers

final class SettingsWindowController: NSWindowController, ObservableObject, NSTabViewDelegate {
    let model: TransferModel
    @Published var selectedTab: SettingsTab = .general {
        didSet {
            syncToolbarSelection()
        }
    }
    @Published private(set) var diagnosticReportRequest = 0
    private var tabViewController: NSTabViewController?

    init(model: TransferModel, createWindow: Bool = true) {
        self.model = model
        let window: NSWindow?
        if createWindow {
            let settingsWindow = NSWindow(
                contentRect: NSRect(origin: .zero, size: SettingsTab.general.preferredSize),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            settingsWindow.title = SettingsTab.general.pageTitle
            settingsWindow.titleVisibility = .visible
            settingsWindow.toolbarStyle = .preference
            settingsWindow.isReleasedWhenClosed = false
            settingsWindow.contentMinSize = NearbyWindowMetrics.settingsMinimumContentSize
            settingsWindow.standardWindowButton(.miniaturizeButton)?.isEnabled = false
            settingsWindow.standardWindowButton(.zoomButton)?.isEnabled = false
            settingsWindow.center()
            window = settingsWindow
        } else {
            window = nil
        }
        super.init(window: window)
        if let window {
            let tabs = SettingsTabViewController(model: model, controller: self)
            tabs.tabView.delegate = self
            self.tabViewController = tabs
            window.contentViewController = tabs
            window.setContentSize(selectedTab.preferredSize)
            window.title = selectedTab.pageTitle
        }
    }

    required init?(coder: NSCoder) { return nil }

    func showDiagnosticReport() {
        show(tab: .general)
        diagnosticReportRequest += 1
    }

    func show(tab: SettingsTab? = nil) {
        if let tab = tab {
            selectedTab = tab
        }
        syncToolbarSelection()
        if let window, window.isVisible == false {
            window.setContentSize(selectedTab.preferredSize)
            window.positionOnInteractionScreen()
        }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func syncToolbarSelection() {
        guard let tabViewController,
              let index = SettingsTab.allCases.firstIndex(of: selectedTab) else {
            window?.title = selectedTab.pageTitle
            return
        }
        if tabViewController.selectedTabViewItemIndex != index {
            tabViewController.selectedTabViewItemIndex = index
        }
        resizeWindow(for: selectedTab, animated: window?.isVisible == true)
    }

    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        guard let identifier = tabViewItem?.identifier as? String,
              let tab = SettingsTab(rawValue: identifier) else { return }
        if selectedTab != tab {
            selectedTab = tab
        }
        resizeWindow(for: tab, animated: window?.isVisible == true)
    }

    private func resizeWindow(for tab: SettingsTab, animated: Bool) {
        guard let window else { return }
        window.title = tab.pageTitle
        let targetFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: tab.preferredSize)).size
        let current = window.frame
        let updated = NSRect(
            x: current.minX,
            y: current.maxY - targetFrameSize.height,
            width: targetFrameSize.width,
            height: targetFrameSize.height
        )
        if abs(current.width - updated.width) > 0.5 || abs(current.height - updated.height) > 0.5 {
            window.setFrame(updated, display: true, animate: animated)
        }
    }
}

private final class SettingsTabViewController: NSTabViewController {
    init(model: TransferModel, controller: SettingsWindowController) {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar

        for tab in SettingsTab.allCases {
            let rootView: AnyView
            switch tab {
            case .general:
                rootView = AnyView(SettingsPaneHost(controller: controller) {
                    GeneralSettingsPane(model: model, parentWindow: controller.window)
                })
            case .appearance:
                rootView = AnyView(SettingsPaneHost(controller: controller) {
                    AppearanceSettingsPane()
                })
            case .about:
                rootView = AnyView(SettingsPaneHost(controller: controller) {
                    AboutSettingsPane()
                })
            }
            let hosting = NSHostingController(rootView: rootView)
            hosting.sizingOptions = []
            let item = NSTabViewItem(viewController: hosting)
            item.identifier = tab.rawValue
            item.label = tab.rawValue
            item.image = NSImage(systemSymbolName: tab.icon, accessibilityDescription: tab.rawValue)
            addTabViewItem(item)
        }
    }

    required init?(coder: NSCoder) { nil }
}

private struct SettingsPaneHost<Content: View>: View {
    @ObservedObject var controller: SettingsWindowController
    @ViewBuilder let content: () -> Content
    @State private var showingDiagnosticsPreview = false
    @State private var diagnosticsReport = ""
    @State private var diagnosticsSaveError: String?
    @State private var handledDiagnosticRequest = 0

    var body: some View {
        content()
            .nearbyThemedWindow()
            .frame(
                minWidth: NearbyWindowMetrics.settingsMinimumContentSize.width,
                minHeight: NearbyWindowMetrics.settingsMinimumContentSize.height
            )
            .sheet(isPresented: $showingDiagnosticsPreview) {
                DiagnosticsReportPreview(report: diagnosticsReport, onSave: saveDiagnosticsReport)
                    .frame(
                        minWidth: NearbyWindowMetrics.diagnosticsPreviewMinimumSize.width,
                        idealWidth: NearbyWindowMetrics.diagnosticsPreviewIdealSize.width,
                        minHeight: NearbyWindowMetrics.diagnosticsPreviewMinimumSize.height,
                        idealHeight: NearbyWindowMetrics.diagnosticsPreviewIdealSize.height
                    )
            }
            .alert("Could Not Save Report", isPresented: Binding(
                get: { diagnosticsSaveError != nil },
                set: { if !$0 { diagnosticsSaveError = nil } }
            )) {
                Button("OK", role: .cancel) { diagnosticsSaveError = nil }
            } message: {
                Text(diagnosticsSaveError ?? "Choose another location and try again.")
            }
            .onAppear {
                handlePendingDiagnosticReport(controller.diagnosticReportRequest)
            }
            .onChange(of: controller.diagnosticReportRequest) { _, request in
                handlePendingDiagnosticReport(request)
            }
    }

    private func handlePendingDiagnosticReport(_ request: Int) {
        guard controller.selectedTab == .general, request > handledDiagnosticRequest else { return }
        handledDiagnosticRequest = request
        prepareDiagnosticsPreview()
    }

    private func prepareDiagnosticsPreview() {
        do {
            diagnosticsReport = try DiagnosticsReportBuilder.makeJSON(from: controller.model.diagnosticsReportSnapshot)
            showingDiagnosticsPreview = true
        } catch {
            diagnosticsSaveError = error.localizedDescription
        }
    }

    private func saveDiagnosticsReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Nearby Drop Diagnostics.json"
        panel.title = "Export Diagnostics Report"
        panel.prompt = "Save Report"
        panel.message = "Saving creates a local file. Nearby Drop will not send this report."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                _ = try DiagnosticsReportBuilder.write(diagnosticsReport, to: url)
                showingDiagnosticsPreview = false
            } catch {
                diagnosticsSaveError = error.localizedDescription
            }
        }
    }
}

private struct DiagnosticsReportPreview: View {
    let report: String
    let onSave: () -> Void
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Preview Diagnostics Report")
                    .font(.title3.weight(.semibold))
            }

            GroupBox {
                ScrollView {
                    Text(report)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
            }

            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save Report…", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .nearbyThemedWindow(usesContainerBackground: false)
    }
}

enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general = "General"
    case appearance = "Appearance"
    case about = "About"

    var id: String { rawValue }

    var pageTitle: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .about: return "About Nearby Drop"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .about: return "info.circle"
        }
    }

    var preferredSize: NSSize {
        switch self {
        case .general: return NSSize(width: 560, height: 510)
        case .appearance: return NSSize(width: 560, height: 452)
        case .about: return NSSize(width: 560, height: 590)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: TransferModel
    @ObservedObject var controller: SettingsWindowController

    var body: some View {
        TabView(selection: $controller.selectedTab) {
            SettingsPaneHost(controller: controller) {
                GeneralSettingsPane(model: model, parentWindow: controller.window)
            }
            .tabItem { Label(SettingsTab.general.rawValue, systemImage: SettingsTab.general.icon) }
            .tag(SettingsTab.general)

            SettingsPaneHost(controller: controller) {
                AppearanceSettingsPane()
            }
            .tabItem { Label(SettingsTab.appearance.rawValue, systemImage: SettingsTab.appearance.icon) }
            .tag(SettingsTab.appearance)

            SettingsPaneHost(controller: controller) {
                AboutSettingsPane()
            }
            .tabItem { Label(SettingsTab.about.rawValue, systemImage: SettingsTab.about.icon) }
            .tag(SettingsTab.about)
        }
        .frame(
            minWidth: NearbyWindowMetrics.settingsMinimumContentSize.width,
            minHeight: NearbyWindowMetrics.settingsMinimumContentSize.height
        )
    }
}

struct GeneralSettingsPane: View {
    @ObservedObject var model: TransferModel
    var parentWindow: NSWindow? = nil
    @ObservedObject private var favorites = FavoriteRecipients.shared
    @ObservedObject private var feedback = FeedbackManager.shared
    @State private var customName: String = ""

    var body: some View {
        Form {
            Section("Device") {
                TextField("Device Name", text: $customName, prompt: Text(Host.current().localizedName ?? "This Mac"))
                    .onSubmit(saveCustomDeviceName)
                    .help("Press Return to save. Clear to use the Mac’s name.")

                LabeledContent("Download Location") {
                    HStack(spacing: 10) {
                        Text(model.downloadDirectoryDisplayPath)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
                        Button("Change…") {
                            model.chooseDownloadDirectory(relativeTo: parentWindow ?? NSApp.keyWindow)
                        }
                        .buttonStyle(.bordered)
                        .layoutPriority(1)
                    }
                }
            }

            Section {
                Toggle("Launch at Login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.toggleLaunchAtLogin(enabled: $0) }
                ))
                .disabled(!model.canManageLaunchAtLogin && !PreviewRuntime.isSwiftUIPreviews)

                Toggle("Play Transfer Sounds", isOn: $feedback.soundEnabled)
                Toggle("Trackpad Vibration", isOn: $feedback.hapticsEnabled)
            } header: {
                Text("Behavior")
            } footer: {
                if let message = model.launchAtLoginMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            .tint(ThemeManager.shared.isCustom ? ThemeManager.shared.buttonFill : ThemeManager.shared.presentationAccent)

            if !favorites.items.isEmpty {
                Section("Favorite Recipients") {
                    ForEach(favorites.items) { hint in
                        LabeledContent {
                            Button("Remove", role: .destructive) {
                                favorites.remove(hint.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } label: {
                            Label(hint.name, systemImage: "star")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            customName = model.deviceName
        }
    }

    private func saveCustomDeviceName() {
        NearbyConnectionManager.customDeviceName = customName.isEmpty ? nil : customName
    }
}

struct AppearanceSettingsPane: View {
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Form {
            Section("Theme") {
                Picker("Appearance", selection: $theme.currentTheme) {
                    ForEach([AppTheme.system, .light, .dark]) { option in
                        Label(option.rawValue, systemImage: option.icon).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10)], spacing: 10) {
                    ForEach(AppTheme.allCases.filter { $0.palette != nil }) { option in
                        themeSwatchButton(option)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 4)
            }

            Section("Controls") {
                LabeledContent("Accent Color") {
                    HStack(spacing: 6) {
                        ForEach([AccentOption.blue, .purple, .green, .orange, .pink, .graphite]) { option in
                            let isSelected = theme.presentationAccentOption == option
                            Button {
                                theme.currentAccent = option
                            } label: {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle.fill")
                                    .font(.title2)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(isSelected ? .white : option.color, option.color)
                            }
                            .buttonStyle(.borderless)
                            .help(option.rawValue)
                            .accessibilityLabel(option.rawValue)
                            .accessibilityValue(isSelected ? "Selected" : "Not selected")
                        }
                    }
                }

                LabeledContent("Menu Bar Icon") {
                    Picker("Menu Bar Icon", selection: $theme.menuBarIconStyle) {
                        ForEach(MenuBarIconStyle.allCases) { style in
                            Image(systemName: style.sfSymbol)
                                .help(style.displayName)
                                .accessibilityLabel("\(style.displayName) menu bar icon")
                                .tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)
                    .fixedSize()
                }
            }
        }
        .formStyle(.grouped)
    }

    private func themeSwatchButton(_ option: AppTheme) -> some View {
        let isSelected = theme.resolvedTheme == option
        let palette = option.palette
        return Button {
            theme.currentTheme = option
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette?.background ?? Color(nsColor: .windowBackgroundColor))
                    .frame(height: 36)
                    .overlay {
                        if palette != nil {
                            NearbyThemeArtwork(appearance: option)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let palette {
                            HStack(spacing: 4) {
                                Circle().fill(palette.accent).frame(width: 8, height: 8)
                                Circle().fill(palette.signal).frame(width: 8, height: 8)
                            }
                            .padding(6)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(isSelected ? theme.presentationAccent : Color.primary.opacity(0.14), lineWidth: isSelected ? 2 : 1)
                    )

                HStack(spacing: 4) {
                    Text(option.rawValue)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(theme.presentationAccent)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.rawValue) appearance")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
    }
}

struct AboutSettingsPane: View {
    var onOpenGuide: (() -> Void)? = nil
    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image("BrandLogo")
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 56, height: 56)
                        .clipShape(.rect(cornerRadius: 12))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Nearby Drop")
                            .font(.title2.weight(.semibold))
                        Text(AppRelease.versionDescription)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }

            Section("Software Updates") {
                AppUpdateView()
                LabeledContent("Automatic Updates") {
                    Label("Always On", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(theme.successColor)
                }
            }

            Section("Resources & Legal") {
                resourceRow("GitHub Repository", symbol: "chevron.left.forwardslash.chevron.right", url: "https://github.com/arslanbasharat-o-o/NearByDrop")
                resourceRow("Release Notes", symbol: "doc.text", url: "https://github.com/arslanbasharat-o-o/NearByDrop/releases/latest")
                resourceRow("Privacy Policy", symbol: "hand.raised", url: "https://arslanbasharat-o-o.github.io/NearByDrop/legal/privacy.html")
                resourceRow("Security Policy", symbol: "lock.shield", url: "https://arslanbasharat-o-o.github.io/NearByDrop/legal/security.html")
                resourceRow("Terms of Use · Draft", symbol: "doc.plaintext", url: "https://arslanbasharat-o-o.github.io/NearByDrop/legal/terms.html")
                resourceRow("Open-Source Licenses", symbol: "scroll", url: "https://arslanbasharat-o-o.github.io/NearByDrop/legal/licenses.html")
                if let onOpenGuide {
                    Button {
                        onOpenGuide()
                    } label: {
                        LabeledContent {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        } label: {
                            Label("Quick Start Guide", systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.plain)
                }
                resourceRow("Contact Support", symbol: "questionmark.circle", url: "https://github.com/arslanbasharat-o-o/NearByDrop/issues")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func resourceRow(_ title: String, symbol: String, url: String) -> some View {
        if let destination = URL(string: url) {
            Link(destination: destination) {
                LabeledContent {
                    Image(systemName: "arrow.up.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                } label: {
                    Label(title, systemImage: symbol)
                        .foregroundStyle(.primary)
                }
            }
        }
    }
}

#if DEBUG
#Preview("Settings · General") {
    let model = TransferModel.makePreviewFixture(tab: .receive)
    model.launchAtLogin = true
    FeedbackManager.shared.hapticsEnabled = false
    let controller = SettingsWindowController(model: model, createWindow: false)
    return FigmaCanvasPreview { SettingsView(model: model, controller: controller).frame(width: 600, height: 520) }
}
#Preview("Settings · Appearance") {
    let model = TransferModel.makePreviewFixture(tab: .receive)
    let controller = SettingsWindowController(model: model, createWindow: false)
    controller.selectedTab = .appearance
    return FigmaCanvasPreview { SettingsView(model: model, controller: controller).frame(width: 600, height: 520) }
}
#Preview("Settings · About") {
    let model = TransferModel.makePreviewFixture(tab: .receive)
    let controller = SettingsWindowController(model: model, createWindow: false)
    controller.selectedTab = .about
    return FigmaCanvasPreview { SettingsView(model: model, controller: controller).frame(width: 600, height: 520) }
}
#endif
