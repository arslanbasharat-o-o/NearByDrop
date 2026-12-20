import Cocoa
import SwiftUI
import NearbyShare

enum WorkspaceSection: String, CaseIterable, Identifiable {
    case transfers = "Transfers"
    case usb = "USB"
    case projects = "Projects"
    case recipes = "Recipes"
    case announcements = "Announcements"
    case diagnostics = "Connection Doctor"
    case general = "General"
    case appearance = "Appearance"
    case guide = "Quick Start"
    case about = "About"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .transfers: return "arrow.up.arrow.down"
        case .usb: return "cable.connector"
        case .projects: return "folder"
        case .recipes: return "slider.horizontal.3"
        case .announcements: return "bell"
        case .diagnostics: return "stethoscope"
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .guide: return "sparkles"
        case .about: return "info.circle"
        }
    }

    static let workspaceCases: [WorkspaceSection] = [.transfers, .usb, .projects, .recipes, .announcements]
    static let appCases: [WorkspaceSection] = [.diagnostics, .general, .appearance, .guide, .about]
}

final class SharingWorkspaceController: NSWindowController, NSWindowDelegate {
    let state = SharingWorkspaceState()
    private let model: TransferModel
    var hasPendingWork: Bool { state.recipes.hasPendingWork || state.choosingProjectFolder }

    init(model: TransferModel) {
        self.model = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Nearby Drop"
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        window.contentMinSize = NSSize(width: 680, height: 460)
        window.setFrameAutosaveName("NearbyDropWorkspaceV5")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let hosting = NSHostingController(
            rootView: SharingWorkspaceView(model: model, state: state, usb: model.usb)
        )
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: 860, height: 620))
    }

    required init?(coder: NSCoder) { nil }

    func show(_ section: WorkspaceSection) {
        let wasVisible = window?.isVisible ?? false
        state.section = section
        model.startSendingDiscovery()
        window?.positionOnInteractionScreen()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if !wasVisible {
            window?.makeFirstResponder(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        if model.tab != .send && !model.showingQR { model.stopSendingDiscovery() }
    }
}

final class SharingWorkspaceState: ObservableObject {
    @Published var section: WorkspaceSection? = .transfers
    @Published var choosingProjectFolder = false
    let recipes = TransferRecipeModel()
}

struct SharingWorkspaceView: View {
    @ObservedObject var model: TransferModel
    @ObservedObject var state: SharingWorkspaceState
    @ObservedObject var usb: USBModel
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var announcements = AnnouncementService.shared
    @ObservedObject var library = WorkspaceLibrary.shared
    @State private var projectName = ""
    @State private var receiverID = ""
    @State private var projectError: String?

    private var activeSection: WorkspaceSection { state.section ?? .transfers }

    var body: some View {
        NavigationSplitView {
            List(selection: $state.section) {
                Section("Sharing") {
                    ForEach(WorkspaceSection.workspaceCases) { section in
                        Label(section.rawValue, systemImage: section.symbol)
                            .badge(section == .announcements ? announcements.unreadCount : 0)
                            .tag(section)
                    }
                }
                Section("Preferences & Tools") {
                    ForEach(WorkspaceSection.appCases) { section in
                        Label(section.rawValue, systemImage: section.symbol)
                            .tag(section)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 250)
        } detail: {
            detailContent
                .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background {
                    if let palette = theme.palette {
                        palette.background.ignoresSafeArea()
                    }
                }
                .clipped()
                .navigationTitle(activeSection.rawValue)
                .toolbar { workspaceToolbar }
        }
        .nearbyThemedWindow()
        .frame(minWidth: 680, minHeight: 460)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch activeSection {
        case .transfers: transferQueue
        case .usb: usbWorkspace
        case .projects: projectsWorkspace
        case .recipes: TransferRecipesView(model: model, recipes: state.recipes)
        case .announcements: AnnouncementInbox()
        case .diagnostics:
            ConnectionDoctorView(
                model: model,
                embedded: true,
                showsReportExport: true,
                onSelectQR: {
                    model.tab = .receive
                    model.scanning = true
                    (NSApp.delegate as? AppDelegate)?.showPopover()
                },
                onSelectUSB: { state.section = .usb }
            )
        case .general:
            GeneralSettingsPane(model: model, parentWindow: NSApp.keyWindow)
        case .appearance:
            AppearanceSettingsPane()
        case .guide:
            OnboardingView(onFinish: {}, embedded: true)
        case .about:
            AboutSettingsPane(onOpenGuide: { state.section = .guide })
        }
    }

    @ToolbarContentBuilder
    private var workspaceToolbar: some ToolbarContent {
        if activeSection == .transfers {
            ToolbarItem(placement: .primaryAction) {
                if model.queuePaused {
                    Button {
                        model.runQueue()
                    } label: {
                        Label("Run Queue", systemImage: "play.fill")
                    }
                    .disabled(model.queuedSends.isEmpty)
                } else {
                    Button {
                        model.pauseQueue()
                    } label: {
                        Label("Pause Queue", systemImage: "pause.fill")
                    }
                }
            }
        } else if activeSection == .usb {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.usb.reviewMediaImport()
                } label: {
                    Label("Review Media Import", systemImage: "photo.on.rectangle.angled")
                }
                .disabled(model.usb.busy || model.sending || !model.incoming.isEmpty || model.usb.mediaImportCandidates.isEmpty)
            }
        } else if activeSection == .announcements {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await announcements.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(announcements.busy)
            }
        }

        if activeSection != .diagnostics {
            ToolbarItem(placement: .automatic) {
                Button {
                    state.section = .diagnostics
                } label: {
                    Label("Connection Doctor", systemImage: "stethoscope")
                }
            }
        }
    }

    private var transferQueue: some View {
        Form {
            if model.sending {
                Section("Current Transfer") {
                    LabeledContent("Recipient", value: model.recipient)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.outgoingStatusMessage)
                            .font(.callout)
                        ProgressView(value: model.progress)
                            .tint(theme.presentationAccent)
                        let metrics = [model.transferSpeed, model.timeRemaining].filter { !$0.isEmpty }.joined(separator: " · ")
                        if !metrics.isEmpty {
                            Text(metrics)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    Button("Cancel Current Transfer", role: .cancel, action: model.cancelSend)
                        .buttonStyle(.bordered)
                }
            } else if model.outgoingPhase == .failed {
                Section("Needs Attention") {
                    Label(model.recoveryAdvice.title, systemImage: model.recoveryAdvice.symbol)
                        .font(.headline)
                        Text(model.recoveryAdvice.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    Button("Review in Send") {
                        model.tab = .send
                        (NSApp.delegate as? AppDelegate)?.showPopover()
                    }
                    .buttonStyle(.bordered)
                }
            }

            Section("Add Sharing Job") {
                Picker("Receiver", selection: $receiverID) {
                    Text("Choose a nearby receiver").tag("")
                    ForEach(model.devices.filter { $0.id != nil && !($0.id?.hasPrefix("qr:") ?? false) }, id: \.id) { peer in
                        Text(peer.name).tag(peer.id ?? "")
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack {
                        Button("Choose Files for Queue…") {
                            if let receiver = model.devices.first(where: { $0.id == receiverID }) {
                                model.chooseQueueFiles(for: receiver)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)
                        .disabled(receiverID.isEmpty || model.preparingQueuedFiles || model.queuedSends.count >= 20)

                        if model.preparingQueuedFiles {
                            ProgressView().controlSize(.small)
                        }

                        Spacer()

                        Button("Search Again") {
                            model.stopSendingDiscovery()
                            model.startSendingDiscovery()
                        }
                        .buttonStyle(.bordered)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button("Choose Files for Queue…") {
                            if let receiver = model.devices.first(where: { $0.id == receiverID }) {
                                model.chooseQueueFiles(for: receiver)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)
                        .disabled(receiverID.isEmpty || model.preparingQueuedFiles || model.queuedSends.count >= 20)

                        HStack {
                            if model.preparingQueuedFiles {
                                ProgressView().controlSize(.small)
                            }
                            Button("Search Again") {
                                model.stopSendingDiscovery()
                                model.startSendingDiscovery()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }

            Section {
                LabeledContent("Queue Status") {
                    Text(model.queueMessage)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }

                LabeledContent("Queue Control") {
                    if model.queuePaused {
                        Button("Run Queue", action: model.runQueue)
                            .buttonStyle(.borderedProminent)
                            .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)
                            .disabled(model.queuedSends.isEmpty)
                    } else {
                        Button("Pause After Current", action: model.pauseQueue)
                            .buttonStyle(.bordered)
                    }
                }

                if model.queuedSends.isEmpty {
                    ContentUnavailableView(
                        "No Waiting Jobs",
                        systemImage: "tray"
                    )
                } else {
                    ForEach(Array(model.queuedSends.enumerated()), id: \.element.id) { index, job in
                        HStack(spacing: 10) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(job.title)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text("\(job.selection.urls.count) files → \(job.receiver.name)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            } icon: {
                                Image(systemName: "doc.on.doc")
                                    .foregroundStyle(theme.presentationAccent)
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            Button {
                                model.moveQueuedSendUp(job.id)
                            } label: {
                                Image(systemName: "arrow.up")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(index == 0)
                            .help("Move up")
                            .accessibilityLabel("Move \(job.title) up")
                            .layoutPriority(1)

                            Button("Remove", role: .cancel) {
                                model.removeQueuedSend(job.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .layoutPriority(1)
                        }
                    }
                }
            } header: {
                Text("Waiting Jobs · \(model.queuedSends.count)")
            }

            Section("Recent Completed Transfers") {
                if model.history.isEmpty {
                    Text("No completed transfers yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.history.prefix(10)) { item in
                        LabeledContent {
                            HStack(spacing: 8) {
                                Text(item.timestamp, style: .date)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                if let url = item.fileURL, FileManager.default.fileExists(atPath: url.path) {
                                    Button {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    } label: {
                                        Image(systemName: "folder")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Show in Finder")
                                    .accessibilityLabel("Show \(item.fileName) in Finder")
                                }
                            }
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.fileName)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text("\(item.direction.rawValue) · \(item.peerName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: item.direction == .incoming ? "arrow.down.circle" : "arrow.up.circle")
                                    .foregroundStyle(theme.presentationAccent)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var usbWorkspace: some View {
        if usb.mediaImportPreview {
            MediaImportReview(model: model, usb: usb)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if let summary = model.usb.mediaImportSummary {
                    GroupBox {
                        Label(summary, systemImage: "checkmark.circle")
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                }
                USBView(
                    usb: model.usb,
                    files: model.urls,
                    chooseFiles: model.chooseFiles,
                    horizontalPadding: NearbyWindowMetrics.workspacePadding,
                    topPadding: NearbyWindowMetrics.workspacePadding,
                    bottomPadding: NearbyWindowMetrics.workspacePadding,
                    showsInlineSearch: false
                )
                .searchable(text: $usb.folderQuery, prompt: "Filter this folder")
            }
        }
    }

    private var projectsWorkspace: some View {
        Form {
            Section("Project Drop") {
                HStack(spacing: 10) {
                    TextField("New Project Name", text: $projectName, prompt: Text("e.g. Client Photos"))
                    Button("Create Folder…", action: chooseProjectParent)
                        .buttonStyle(.borderedProminent)
                        .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)
                        .disabled(projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.canChangeProject || state.choosingProjectFolder)
                }
                if let error = projectError ?? library.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(theme.errorColor)
                        .textSelection(.enabled)
                }
                if let error = model.projectSessionError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(theme.errorColor)
                }
            }

            if let active = model.activeProject {
                Section("Active Session") {
                    LabeledContent {
                        Button("End Session", action: model.endProject)
                            .buttonStyle(.bordered)
                            .disabled(!model.canChangeProject)
                    } label: {
                        Label("Receiving into \(active.name)", systemImage: "folder.fill")
                    }
                }
            }

            if library.projects.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No Projects Yet",
                        systemImage: "folder.badge.plus"
                    )
                }
            } else {
                ForEach(library.projects) { project in
                    Section {
                        let projectReceipts = library.receipts.filter { $0.projectID == project.id }.prefix(20)
                        if projectReceipts.isEmpty {
                            Text("No recorded transfers in this project yet.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(projectReceipts) { receipt in
                                LabeledContent {
                                    if let url = receipt.url {
                                        Button("Show") {
                                            NSWorkspace.shared.activateFileViewerSelecting([url])
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(receipt.name)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(receipt.detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text(project.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("Use for Receiving") {
                                model.beginProject(project)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!model.canChangeProject || model.activeProject?.id == project.id)
                            .layoutPriority(1)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func chooseProjectParent() {
        guard model.canChangeProject else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Create project here"
        state.choosingProjectFolder = true
        panel.presentForInteraction { response in
            state.choosingProjectFolder = false
            guard response == .OK, let parent = panel.url else { return }
            do {
                let project = try library.create(name: projectName, in: parent)
                projectName = ""
                projectError = nil
                model.beginProject(project)
            } catch {
                projectError = error.localizedDescription
            }
        }
    }
}

struct TransferRecipesView: View {
    @ObservedObject var model: TransferModel
    @ObservedObject var recipes: TransferRecipeModel
    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        Form {
            Section("Recipe") {
                Picker("Recipe", selection: $recipes.recipe) {
                    ForEach(TransferRecipe.allCases) { recipe in
                        Text(recipe.rawValue).tag(recipe)
                    }
                }
                .disabled(recipes.busy)
            }

            Section("Photos") {
                LabeledContent("Selected Photos", value: "\(recipes.inputs.count)")

                HStack {
                    Button("Choose Photos…", action: recipes.choosePhotos)
                        .buttonStyle(.bordered)
                        .disabled(recipes.busy)
                    Spacer()
                    if recipes.busy {
                        ProgressView().controlSize(.small)
                        Button("Cancel", role: .cancel, action: recipes.cancel)
                            .buttonStyle(.bordered)
                    } else {
                        Button("Prepare Copies", action: recipes.prepare)
                            .buttonStyle(.borderedProminent)
                            .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)
                            .disabled(recipes.inputs.isEmpty)
                    }
                }

                if !recipes.message.isEmpty {
                    Text(recipes.message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            if !recipes.outputs.isEmpty {
                Section("Prepared Copies") {
                    ForEach(recipes.outputs, id: \.self) { url in
                        LabeledContent {
                            Button("Preview") {
                                NSWorkspace.shared.open(url)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } label: {
                            Label(url.lastPathComponent, systemImage: "doc")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    HStack {
                        Button("Discard Copies", role: .destructive, action: recipes.clearOutput)
                            .buttonStyle(.bordered)
                        Spacer()
                        Button("Choose Receiver") {
                            model.stageRecipeFiles(recipes.outputs)
                            recipes.markStaged()
                            (NSApp.delegate as? AppDelegate)?.showPopover()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)
                        .disabled(model.sending || model.usb.busy || model.preparingFiles)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct MediaImportReview: View {
    @ObservedObject var model: TransferModel
    @ObservedObject var usb: USBModel
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review Media Import")
                .font(.title3.weight(.semibold))

            List(usb.mediaImportCandidates, selection: $usb.mediaImportSelection) { item in
                HStack {
                    Label(item.name, systemImage: fileIconInfo(for: item.name, isFolder: false).icon)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: item.size), countStyle: .file))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .tag(item.id)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))

            HStack {
                Text("\(usb.mediaImportSelection.count) selected")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Back", role: .cancel) { usb.mediaImportPreview = false }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("Import Selected") {
                    usb.importReviewedMedia()
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)
                .disabled(usb.mediaImportSelection.isEmpty || usb.busy || model.sending || !model.incoming.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct AnnouncementInbox: View {
    @ObservedObject private var announcements = AnnouncementService.shared
    @ObservedObject private var theme = ThemeManager.shared
    @AppStorage("announcementAlertsEnabled") private var alerts = false
    @AppStorage("transferNotificationsEnabled") private var transferAlerts = true

    var body: some View {
        Form {
            Section("Notifications") {
                Toggle("Show macOS Alerts for Announcements", isOn: $alerts)
                    .onChange(of: alerts) { _, enabled in
                        if enabled { announcements.requestAlertPermission() }
                    }
                Toggle("Show Transfer Completion Alerts", isOn: $transferAlerts)
                    .onChange(of: transferAlerts) { _, enabled in
                        if enabled { announcements.requestAlertPermission() }
                    }
            }
            .tint(theme.isCustom ? theme.buttonFill : theme.presentationAccent)

            Section("Inbox") {
                LabeledContent("Status") {
                    Text(announcements.status)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }

                LabeledContent("Inbox Updates") {
                    Button("Refresh") {
                        Task { await announcements.refresh() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(announcements.busy)
                }

                if announcements.visibleMessages.isEmpty {
                    ContentUnavailableView(
                        "No Current Announcements",
                        systemImage: "bell.slash"
                    )
                } else {
                    ForEach(announcements.visibleMessages) { message in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(message.title)
                                    .font(.headline)
                                Spacer()
                                if !announcements.readIDs.contains(message.id) {
                                    Text("Unread")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(theme.presentationAccent)
                                }
                            }
                            Text(message.body)
                                .font(.body)
                                .textSelection(.enabled)
                            HStack {
                                Text(message.publishedAt, style: .date)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Mark Read") {
                                    announcements.markRead(message.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(announcements.readIDs.contains(message.id))

                                if let link = message.link {
                                    Button("Read More") {
                                        announcements.markRead(message.id)
                                        NSWorkspace.shared.open(link)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            if !PreviewRuntime.isSwiftUIPreviews {
                await announcements.refresh()
            }
        }
    }
}
