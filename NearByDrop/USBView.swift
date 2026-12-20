import SwiftUI
import NearbyShare

typealias USBItem = FolderEntry

func fileIconInfo(for name: String, isFolder: Bool) -> (icon: String, color: Color) {
    if isFolder {
        return ("folder.fill", .blue)
    }
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "jpg", "jpeg", "png", "heic", "gif", "webp", "bmp", "raw", "dng":
        return ("photo.fill", .purple)
    case "mp4", "mov", "m4v", "mkv", "avi", "webm", "3gp":
        return ("film.fill", .orange)
    case "mp3", "m4a", "wav", "flac", "aac", "ogg":
        return ("music.note", .pink)
    case "pdf":
        return ("doc.richtext.fill", .red)
    case "txt", "rtf", "md", "csv", "log":
        return ("doc.text.fill", .gray)
    case "zip", "tar", "gz", "rar", "7z":
        return ("archivebox.fill", .brown)
    case "apk":
        return ("app.badge.fill", .green)
    case "doc", "docx", "pages", "xls", "xlsx", "numbers", "ppt", "pptx", "key":
        return ("doc.fill", .blue)
    default:
        return ("doc", .secondary)
    }
}

final class USBModel: ObservableObject {
    @Published var devices: [(id: String, name: String)] = []
    @Published var storages: [(id: UInt32, name: String)] = []
    @Published var storage: UInt32 = 0
    @Published var items: [USBItem] = []
    @Published var folderQuery = ""
    @Published var folderSort: FolderSort = .name
    var visibleItems: [USBItem] { folderSort.listing(items, matching: folderQuery) }
    @Published var path: [(id: UInt32, name: String)] = []
    @Published var deviceName = ""
    @Published var busy = false
    @Published var transferring = false {
        didSet { if oldValue && !transferring { finishOperational(.completed) } }
    }
    private var operationalContext: OperationContext?
    @Published var progress = 0.0
    @Published var message = ""
    @Published var error: String?
    @Published var lastDownloadedURL: URL? = nil
    @Published var lastTransferredItems: [USBItem] = []
    @Published var selectedItemIds: Set<UInt32> = []
    @Published var isChoosingFiles = false
    @Published var mediaImportPreview = false
    @Published var mediaImportSelection: Set<UInt32> = []
    @Published private(set) var mediaImportSummary: String?
    var mediaImportCandidates: [USBItem] { items.filter { !$0.folder && MediaImportSource.isMedia($0.name) } }

    func reviewMediaImport() {
        guard !busy, !mediaImportCandidates.isEmpty else { return }
        mediaImportSelection = Set(mediaImportCandidates.map(\.id))
        mediaImportPreview = true
    }

    func importReviewedMedia() {
        guard !busy, !deviceName.isEmpty else { return }
        let selected = mediaImportCandidates.filter { mediaImportSelection.contains($0.id) }
        guard !selected.isEmpty else { return }
        let context = deviceName + "/" + String(storage) + "/" + path.map(\.name).joined(separator: "/")
        let sources = selected.map { MediaImportSource(id: $0.id, name: $0.name, bytes: $0.size, key: context + "/" + $0.name) }
        let destination = NearbyConnectionManager.downloadDirectory
        mediaImportPreview = false
        prepareTransfer("Reading and verifying selected media…", items: selected)
        queue.async {
            let result = Result {
                let directory = try WorkspaceFiles.privateDirectory("Media Imports")
                return try MediaImporter.run(sources: sources, destination: destination,
                    ledgerFile: directory.appendingPathComponent("receipts.json"),
                    cancelled: { self.bridge.cancelRequested },
                    fetch: { item, scratch in try self.bridge.download(item.id, name: item.name, directory: scratch) })
            }
            DispatchQueue.main.async {
                switch result {
                case .failure(let error): self.fail(error)
                case .success(let summary):
                    if summary.cancelled { self.finishOperational(.cancelled, error: .cancelled) }
                    else if summary.error != nil { self.finishOperational(.failed, error: .fileAccess) }
                    self.busy = false; self.transferring = false
                    self.mediaImportSummary = summary.message; self.message = summary.message
                    self.error = summary.error
                    self.lastDownloadedURL = summary.saved.last
                    if let project = (NSApp.delegate as? AppDelegate)?.model.activeProject {
                        for url in summary.saved {
                            WorkspaceLibrary.shared.record(projectID: project.id, name: url.lastPathComponent,
                                detail: "USB media import", url: url)
                        }
                    }
                }
            }
        }
    }

    private let bridge = NDUSBTransfer()
    private let queue = DispatchQueue(label: "NearByDrop.USB", qos: .userInitiated)
    private var scopedUploadURLs: [URL] = []
    private var visitedFolders: Set<UInt32> = []
#if DEBUG
    var isPreviewFixture = false
#endif
    private var discoveryGeneration = UUID()
    var parent: UInt32 { path.last?.id ?? UInt32.max }

    deinit {
        scopedUploadURLs.forEach { $0.stopAccessingSecurityScopedResource() }
    }

    func toggleSelection(_ id: UInt32) {
        if selectedItemIds.contains(id) {
            selectedItemIds.remove(id)
        } else {
            selectedItemIds.insert(id)
        }
    }

    func selectAll() {
        selectedItemIds = Set(visibleItems.map(\.id))
    }

    func deselectAll() {
        selectedItemIds.removeAll()
    }

    func refresh() {
#if DEBUG
        guard !isPreviewFixture else { return }
#endif
        guard !busy else { return }
        if !deviceName.isEmpty { load(); return }
        busy = true; error = nil; message = "Looking for USB devices…"
        let generation = UUID()
        discoveryGeneration = generation
        selectedItemIds.removeAll()
        lastDownloadedURL = nil
        queue.async {
            self.bridge.close()
            do {
                let values = try self.bridge.devices()
                let devices = values.compactMap { value -> (id: String, name: String)? in
                    guard let id = value["id"] as? String, let name = value["name"] as? String else { return nil }; return (id, name)
                }
                DispatchQueue.main.async {
                    guard self.discoveryGeneration == generation else { return }
                    self.devices = devices; self.deviceName = ""; self.items = []; self.storages = []; self.storage = 0; self.path = []; self.busy = false; self.message = ""
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.discoveryGeneration == generation else { return }
                    self.fail(error)
                }
            }
        }
    }

    func cancelDiscovery() {
        guard deviceName.isEmpty, busy, !transferring else { return }
        discoveryGeneration = UUID()
        busy = false
        message = ""
    }

    func connect(_ id: String, name: String) {
        guard !busy else { return }
        deviceName = ""; storages = []; storage = 0; items = []; path = []
        busy = true; error = nil; message = "Opening \(name)…"
        selectedItemIds.removeAll()
        lastDownloadedURL = nil
        queue.async {
            do {
                let values = try self.bridge.openDevice(id)
                let storages = values.compactMap { value -> (id: UInt32, name: String)? in
                    guard let id = value["id"] as? NSNumber, let name = value["name"] as? String else { return nil }; return (id.uint32Value, name)
                }
                DispatchQueue.main.async {
                    self.storages = storages; self.deviceName = name; self.path = []; self.busy = false; self.message = ""
                    if let first = storages.first { self.storage = first.id; self.load() }
                    else { self.error = "No storage is available. Unlock your phone and choose File Transfer." }
                }
            } catch { self.fail(error) }
        }
    }

    func load() {
        guard !busy, storage != 0 else { return }
        busy = true; error = nil
        folderQuery = ""
        selectedItemIds.removeAll()
        lastDownloadedURL = nil
        let storage = storage, parent = parent
        queue.async {
            do {
                let values = try self.bridge.files(inStorage: storage, parent: parent)
                let items = values.compactMap { value -> USBItem? in
                    guard let id = value["id"] as? NSNumber, let name = value["name"] as? String else { return nil }
                    return USBItem(id: id.uint32Value, name: name, size: (value["size"] as? NSNumber)?.uint64Value ?? 0, folder: (value["folder"] as? NSNumber)?.boolValue ?? false)
                }.sorted { $0.folder != $1.folder ? $0.folder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                DispatchQueue.main.async { self.items = items; self.busy = false }
            } catch { self.fail(error) }
        }
    }

    func enter(_ item: USBItem) {
        guard !busy else { return }
        selectedItemIds.removeAll()
        path.append((item.id, item.name))
        load()
    }

    func back() {
        guard !busy else { return }
        selectedItemIds.removeAll()
        if !path.isEmpty { path.removeLast() }
        load()
    }

    func jumpToRoot() {
        guard !busy, !path.isEmpty else { return }
        selectedItemIds.removeAll()
        path.removeAll()
        load()
    }

    func jumpTo(index: Int) {
        guard !busy, index >= 0, index < path.count - 1 else { return }
        selectedItemIds.removeAll()
        path = Array(path.prefix(index + 1))
        load()
    }

    private func prepareTransfer(_ message: String, items: [USBItem] = [], direction: TransferDirection = .incoming) {
        operationalContext = OperationContext(method: .usb, direction: direction, fileCount: items.isEmpty ? -1 : items.count, bytes: -1)
        operationalContext?.advance(to: .transferring)
        UsageAnalytics.recordOperational(.usbStarted, context: operationalContext)
        busy = true; transferring = true; error = nil; progress = 0; self.message = message
        lastTransferredItems = items
        visitedFolders.removeAll()
        bridge.cancelRequested = false
        var lastUpdate = DispatchTime.now()
        bridge.progress = { [weak self] progress in
            let now = DispatchTime.now()
            guard progress >= 1 || now > lastUpdate + .milliseconds(100) else { return }
            lastUpdate = now
            DispatchQueue.main.async { self?.progress = progress }
        }
    }

    func upload(_ urls: [URL], to targetParent: UInt32? = nil) {
        guard !busy, storage != 0, !urls.isEmpty else { return }
        let storage = storage
        let parent = targetParent ?? self.parent
        scopedUploadURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        var accessibleURLs: [URL] = []
        var acquiredScopes: [URL] = []
        for url in urls {
            if url.startAccessingSecurityScopedResource() {
                acquiredScopes.append(url)
            }
            guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path) else {
                acquiredScopes.forEach { $0.stopAccessingSecurityScopedResource() }
                error = "Could not access one or more selected files. Choose them again and retry."
                return
            }
            accessibleURLs.append(url)
        }
        scopedUploadURLs = acquiredScopes
        prepareTransfer("Sending \(urls.count) file\(urls.count == 1 ? "" : "s")…", direction: .outgoing)
        queue.async {
            defer {
                DispatchQueue.main.async {
                    self.scopedUploadURLs.forEach { $0.stopAccessingSecurityScopedResource() }
                    self.scopedUploadURLs.removeAll()
                }
            }
            var sent = 0
            do {
                for url in accessibleURLs {
                    if self.bridge.cancelRequested { throw NSError(domain: "USB", code: 1, userInfo: [NSLocalizedDescriptionKey: "Canceled"]) }
                    try self.bridge.upload(url, storage: storage, parent: parent)
                    sent += 1
                }
                DispatchQueue.main.async { self.busy = false; self.transferring = false; self.message = "Sent \(sent) file\(sent == 1 ? "" : "s") to phone"; self.load() }
            } catch { self.fail(error, prefix: sent > 0 ? "\(sent) files sent. " : "") }
        }
    }

    func chooseAndUploadFiles(to folder: USBItem? = nil) {
        guard !busy, storage != 0 else { return }
        isChoosingFiles = true
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Upload"
        panel.message = "Choose files to send to your phone"
        panel.presentForInteraction { [weak self] response in
            DispatchQueue.main.async {
                self?.isChoosingFiles = false
                NotificationCenter.default.post(name: .didFinishChoosingFiles, object: nil)
            }
            guard response == .OK, !panel.urls.isEmpty else { return }
            self?.upload(panel.urls, to: folder?.id)
        }
    }

    func download(_ item: USBItem) {
        guard !busy, !item.folder else { return }
        let downloads = NearbyConnectionManager.downloadDirectory
        prepareTransfer("Receiving \(item.name)…", items: [item])
        queue.async {
            do {
                let savedURL = try self.bridge.download(item.id, name: item.name, directory: downloads)
                DispatchQueue.main.async {
                    self.busy = false
                    self.transferring = false
                    self.message = "Saved \(item.name) to \(downloads.lastPathComponent)"
                    self.lastDownloadedURL = savedURL
                }
            } catch { self.fail(error) }
        }
    }

    func downloadFolder(_ item: USBItem) {
        guard !busy, item.folder else { return }
        let downloads = NearbyConnectionManager.downloadDirectory
        prepareTransfer("Receiving folder \(item.name)…", items: [item])
        queue.async {
            do {
                let folderTarget = try ReceivedFolder.create(in: downloads, name: item.name)
                let count = try self.downloadFolderContents(folderId: item.id, targetDir: folderTarget)
                DispatchQueue.main.async {
                    self.busy = false
                    self.transferring = false
                    self.message = "Saved folder \(item.name) (\(count) file\(count == 1 ? "" : "s"))"
                    self.lastDownloadedURL = folderTarget
                }
            } catch {
                self.fail(error)
            }
        }
    }

    func downloadCurrentFolder() {
        guard !busy, !items.isEmpty else { return }
        let downloads = NearbyConnectionManager.downloadDirectory
        let currentName = path.last?.name ?? "Folder"
        let currentItems = items
        prepareTransfer("Receiving \(currentName)…", items: currentItems)
        queue.async {
            var fileCount = 0
            do {
                let folderTarget = try ReceivedFolder.create(in: downloads, name: currentName)
                for item in currentItems {
                    if self.bridge.cancelRequested { throw NSError(domain: "USB", code: 1, userInfo: [NSLocalizedDescriptionKey: "Canceled"]) }
                    if item.folder {
                        let subURL = try ReceivedFolder.create(in: folderTarget, name: item.name)
                        fileCount += try self.downloadFolderContents(folderId: item.id, targetDir: subURL)
                    } else {
                        _ = try self.bridge.download(item.id, name: item.name, directory: folderTarget)
                        fileCount += 1
                    }
                }
                DispatchQueue.main.async {
                    self.busy = false
                    self.transferring = false
                    self.message = "Saved \(currentName) (\(fileCount) file\(fileCount == 1 ? "" : "s"))"
                    self.lastDownloadedURL = folderTarget
                }
            } catch {
                self.fail(error, prefix: fileCount > 0 ? "\(fileCount) files saved. " : "")
            }
        }
    }

    func downloadSelected() {
        let selected = items.filter { selectedItemIds.contains($0.id) }
        guard !busy, !selected.isEmpty else { return }
        let downloads = NearbyConnectionManager.downloadDirectory
        prepareTransfer("Receiving \(selected.count) item\(selected.count == 1 ? "" : "s")…", items: selected)
        queue.async {
            var fileCount = 0
            do {
                for item in selected {
                    if self.bridge.cancelRequested { throw NSError(domain: "USB", code: 1, userInfo: [NSLocalizedDescriptionKey: "Canceled"]) }
                    if item.folder {
                        let subURL = try ReceivedFolder.create(in: downloads, name: item.name)
                        fileCount += try self.downloadFolderContents(folderId: item.id, targetDir: subURL)
                    } else {
                        _ = try self.bridge.download(item.id, name: item.name, directory: downloads)
                        fileCount += 1
                    }
                }
                DispatchQueue.main.async {
                    self.busy = false
                    self.transferring = false
                    self.message = "Saved \(selected.count) items (\(fileCount) file\(fileCount == 1 ? "" : "s"))"
                    self.selectedItemIds.removeAll()
                    self.lastDownloadedURL = downloads
                }
            } catch {
                self.fail(error, prefix: fileCount > 0 ? "\(fileCount) files saved. " : "")
            }
        }
    }

    private func downloadFolderContents(folderId: UInt32, targetDir: URL, depth: Int = 0) throws -> Int {
        guard depth < 128, visitedFolders.insert(folderId).inserted else {
            throw NSError(domain: "USB", code: 2, userInfo: [NSLocalizedDescriptionKey: "The phone returned a repeated folder or a folder hierarchy that is too deep."])
        }
        if self.bridge.cancelRequested { throw NSError(domain: "USB", code: 1, userInfo: [NSLocalizedDescriptionKey: "Canceled"]) }
        let list = try self.bridge.files(inStorage: self.storage, parent: folderId)
        var count = 0
        for dict in list {
            if self.bridge.cancelRequested { throw NSError(domain: "USB", code: 1, userInfo: [NSLocalizedDescriptionKey: "Canceled"]) }
            guard let id = (dict["id"] as? NSNumber)?.uint32Value,
                  let name = dict["name"] as? String,
                  let isFolder = (dict["folder"] as? NSNumber)?.boolValue else { continue }
            if isFolder {
                let subURL = try ReceivedFolder.create(in: targetDir, name: name)
                count += try self.downloadFolderContents(folderId: id, targetDir: subURL, depth: depth + 1)
            } else {
                _ = try self.bridge.download(id, name: name, directory: targetDir)
                count += 1
            }
        }
        return count
    }

    func saveItemAs(_ item: USBItem) {
        guard !busy, !item.folder else { return }
        isChoosingFiles = true
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.name
        panel.prompt = "Save"
        panel.message = "Choose where to save this file on your Mac"
        panel.presentForInteraction { [weak self] response in
            DispatchQueue.main.async {
                self?.isChoosingFiles = false
                NotificationCenter.default.post(name: .didFinishChoosingFiles, object: nil)
            }
            guard response == .OK, let targetURL = panel.url, let self = self else { return }
            let dir = targetURL.deletingLastPathComponent()
            self.prepareTransfer("Receiving \(item.name)…", items: [item])
            self.queue.async {
                do {
                    let savedURL = try self.bridge.download(item.id, name: targetURL.lastPathComponent, directory: dir)
                    DispatchQueue.main.async {
                        self.busy = false
                        self.transferring = false
                        self.message = "Saved to \(savedURL.path)"
                        self.lastDownloadedURL = savedURL
                    }
                } catch {
                    self.fail(error)
                }
            }
        }
    }

    func cancel() { bridge.cancelRequested = true }
    func disconnect() {
        guard !busy else { return }
        queue.async { self.bridge.close() }
        deviceName = ""; storage = 0; storages = []; items = []; path = []; message = ""; error = nil; selectedItemIds.removeAll()
    }
    private func finishOperational(_ outcome: OperationalOutcome, error: OperationalError? = nil) {
        guard operationalContext?.finish(outcome) == true else { return }
        UsageAnalytics.recordOperational(.usbFinished, context: operationalContext, error: error ?? (outcome == .failed ? .other : outcome == .cancelled ? .cancelled : .none))
    }
    private func fail(_ error: Error, prefix: String = "") {
        let cancelled = bridge.cancelRequested
        bridge.progress = nil
        bridge.close()
        DispatchQueue.main.async {
            self.finishOperational(cancelled ? .cancelled : .failed)
            self.busy = false
            self.transferring = false
            self.message = ""
            self.deviceName = ""; self.storage = 0; self.storages = []; self.items = []; self.path = []
            self.selectedItemIds.removeAll()
            self.error = prefix + error.localizedDescription
        }
    }
}

private struct NativeSearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.sendsWholeSearchString = false
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ nsView: NSSearchField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        nsView.placeholderString = placeholder
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        @Binding var text: String

        init(text: Binding<String>) {
            _text = text
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            if text != field.stringValue {
                text = field.stringValue
            }
        }
    }
}

struct USBView: View {
    @ObservedObject var usb: USBModel
    let files: [URL]
    let chooseFiles: () -> Void
    var horizontalPadding: CGFloat = NearbyWindowMetrics.popoverPadding
    var topPadding: CGFloat = NearbyWindowMetrics.popoverPadding
    var bottomPadding: CGFloat = NearbyWindowMetrics.popoverPadding
    var showsInlineSearch: Bool = true

    @ObservedObject private var theme = ThemeManager.shared
    @State private var isDropTargeted = false

    private var primaryTint: Color {
        theme.isCustom ? theme.buttonFill : theme.presentationAccent
    }

    private var isDiscovery: Bool {
        usb.deviceName.isEmpty && usb.busy && usb.message.localizedCaseInsensitiveContains("looking")
    }

    private var selectedItems: [USBItem] {
        usb.items.filter { usb.selectedItemIds.contains($0.id) }
    }

    private var transferItems: [USBItem] {
        usb.lastTransferredItems.isEmpty ? selectedItems : usb.lastTransferredItems
    }

    private var transferSize: UInt64 {
        transferItems.reduce(UInt64(0)) { partial, item in
            let (sum, overflow) = partial.addingReportingOverflow(item.size)
            return overflow ? UInt64.max : sum
        }
    }

    var body: some View {
        Group {
            if usb.transferring {
                CenteredScrollView(alignment: .top) {
                    transferProgressView
                }
            } else if let error = usb.error {
                CenteredScrollView(alignment: .center) {
                    transferFailureView(error: error)
                }
            } else if usb.lastDownloadedURL != nil {
                CenteredScrollView(alignment: .center) {
                    transferCompleteView
                }
            } else if usb.deviceName.isEmpty && usb.busy {
                discoveryView
            } else if usb.deviceName.isEmpty {
                noDeviceView
            } else {
                browserView
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, topPadding)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if usb.deviceName.isEmpty && !usb.busy && usb.devices.isEmpty { usb.refresh() }
        }
    }

    private var discoveryView: some View {
        VStack(spacing: 12) {
            Text("Connect over USB")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)

            ContentUnavailableView {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(isDiscovery ? "Looking for a Phone…" : "Connecting to Your Phone…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isDiscovery {
                Button(role: .cancel, action: usb.cancelDiscovery) {
                    Text("Cancel Search")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
    }

    private var noDeviceView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Connect over USB")
                    .font(.headline)
                Spacer()
                Button(action: usb.refresh) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Refresh USB devices")
                .accessibilityLabel("Refresh USB devices")
                .disabled(usb.busy)
            }

            if usb.devices.isEmpty {
                ContentUnavailableView {
                    Label("No Android Phone Detected", systemImage: "cable.connector")
                } actions: {
                    Button("Search", action: usb.refresh)
                        .buttonStyle(.borderedProminent)
                        .tint(primaryTint)
                        .controlSize(.large)
                        .disabled(usb.busy)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("Choose Your Phone")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                GroupBox {
                    let phoneRows = VStack(spacing: 0) {
                        ForEach(Array(usb.devices.enumerated()), id: \.element.id) { index, device in
                            Button {
                                usb.connect(device.id, name: device.name)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "iphone")
                                        .font(.title3)
                                        .foregroundStyle(theme.presentationAccent)
                                        .frame(width: 24)
                                    Text(device.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Connect to \(device.name)")
                            .accessibilityHint("Browse files on this phone")
                            .disabled(usb.busy)
                            if index < usb.devices.count - 1 { Divider() }
                        }
                    }
                    .padding(4)

                    if usb.devices.count > 4 {
                        ScrollView(showsIndicators: false) {
                            phoneRows
                        }
                        .frame(maxHeight: 200)
                    } else {
                        phoneRows
                    }
                }

                Spacer(minLength: 0)

                Button(action: usb.refresh) {
                    Text("Refresh")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(usb.busy)
            }
        }
    }

    private var browserView: some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupBox {
                LabeledContent {
                    Button("Disconnect", action: usb.disconnect)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(usb.busy)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(usb.deviceName)
                                .font(.callout.weight(.semibold))
                                .lineLimit(1)
                            Text("Connected · \(usb.storages.first(where: { $0.id == usb.storage })?.name ?? "Phone storage")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } icon: {
                        Image(systemName: "cable.connector")
                            .foregroundStyle(theme.presentationAccent)
                    }
                }
                .frame(maxWidth: .infinity)
            }

            HStack(spacing: 6) {
                Button(action: usb.back) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(usb.path.isEmpty || usb.busy)
                .accessibilityLabel("Back")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        if usb.path.isEmpty {
                            Picker("Storage", selection: $usb.storage) {
                                ForEach(usb.storages, id: \.id) { Text($0.name).tag($0.id) }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .controlSize(.small)
                            .disabled(usb.busy)
                            .onChange(of: usb.storage) { _, _ in usb.load() }
                        } else {
                            Button(usb.storages.first(where: { $0.id == usb.storage })?.name ?? "Phone storage", action: usb.jumpToRoot)
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                            ForEach(Array(usb.path.enumerated()), id: \.offset) { index, segment in
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                                if index == usb.path.count - 1 {
                                    Text(segment.name)
                                        .font(.callout.weight(.semibold))
                                        .lineLimit(1)
                                } else {
                                    Button(segment.name) { usb.jumpTo(index: index) }
                                        .buttonStyle(.borderless)
                                        .controlSize(.small)
                                }
                            }
                        }
                    }
                }

                Spacer(minLength: 0)

                if !usb.items.isEmpty {
                    Button(usb.selectedItemIds.isEmpty ? "Select Shown" : "Clear") {
                        usb.selectedItemIds.isEmpty ? usb.selectAll() : usb.deselectAll()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                if showsInlineSearch {
                    NativeSearchField(text: $usb.folderQuery, placeholder: "Filter this folder")
                        .frame(height: 24)
                        .accessibilityLabel("Filter the loaded phone folder")
                } else {
                    Spacer()
                }
                Picker("Sort", selection: $usb.folderSort) {
                    ForEach(FolderSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 140)
            }
            .disabled(usb.busy)

            Group {
                if usb.busy {
                    ContentUnavailableView {
                        VStack(spacing: 8) {
                            ProgressView()
                            Text(usb.message.isEmpty ? "Loading Files…" : usb.message)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if usb.visibleItems.isEmpty {
                    ContentUnavailableView {
                        Label(usb.items.isEmpty ? "This Folder Is Empty" : "No Matching Files", systemImage: "folder")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(usb.visibleItems) { item in
                        usbItemRow(item)
                    }
                    .listStyle(.bordered(alternatesRowBackgrounds: true))
                }
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop)

            HStack(spacing: 8) {
                Button {
                    usb.downloadSelected()
                } label: {
                    Label(usb.selectedItemIds.isEmpty ? "Download to Mac" : "Download \(usb.selectedItemIds.count) to Mac", systemImage: "arrow.down.to.line")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(primaryTint)
                .disabled(usb.busy || usb.selectedItemIds.isEmpty)

                Button {
                    if files.isEmpty { usb.chooseAndUploadFiles() } else { usb.upload(files) }
                } label: {
                    Label("Upload Files…", systemImage: "arrow.up.to.line")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(usb.busy)
            }
        }
    }

    private func usbItemRow(_ item: USBItem) -> some View {
        let icon = fileIconInfo(for: item.name, isFolder: item.folder)
        let selected = usb.selectedItemIds.contains(item.id)
        return HStack(spacing: 8) {
            Toggle(
                selected ? "Deselect \(item.name)" : "Select \(item.name)",
                isOn: Binding(
                    get: { usb.selectedItemIds.contains(item.id) },
                    set: { _ in usb.toggleSelection(item.id) }
                )
            )
            .toggleStyle(.checkbox)
            .tint(primaryTint)
            .labelsHidden()

            Image(systemName: icon.icon)
                .foregroundStyle(icon.color)
                .frame(width: 16)
                .accessibilityHidden(true)

            Button {
                if item.folder { usb.enter(item) } else { usb.toggleSelection(item.id) }
            } label: {
                Text(item.name)
                    .font(.callout.weight(item.folder ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if !item.folder {
                Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: item.size), countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                Button { usb.enter(item) } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.borderless)
                .help("Open folder")
                .accessibilityLabel("Open \(item.name)")
            }
        }
        .padding(.vertical, 1)
        .contextMenu {
            if item.folder {
                Button("Open Folder") { usb.enter(item) }
                Button("Download Folder to Mac") { usb.downloadFolder(item) }
                Button("Upload Files to This Folder…") { usb.chooseAndUploadFiles(to: item) }
            } else {
                Button("Download to Mac") { usb.download(item) }
                Button("Save As…") { usb.saveItemAs(item) }
            }
        }
        .disabled(usb.busy)
    }

    private var transferProgressView: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(usb.message.hasPrefix("Receiving") ? "Downloading \(transferItems.count) item\(transferItems.count == 1 ? "" : "s")" : "Sending Files to Phone")
                    .font(.title3.weight(.semibold))
                Text(usb.deviceName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            transferFileCard(transferItems)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(Int(usb.progress * 100))%")
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                        Spacer()
                        Text("\(TransferModel.formatBytes(Int64(Double(transferSize) * usb.progress))) of \(TransferModel.formatBytes(Int64(clamping: transferSize)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    ProgressView(value: usb.progress)
                        .progressViewStyle(.linear)
                        .tint(theme.presentationAccent)
                        .accessibilityLabel("USB transfer progress")
                        .accessibilityValue("\(Int(usb.progress * 100)) percent")
                }
            }

            Spacer(minLength: 0)

            Button(role: .cancel, action: usb.cancel) {
                Text("Cancel Transfer")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }

    private var transferCompleteView: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 4)
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(theme.successColor)
                .accessibilityHidden(true)
            Text("Transfer Complete")
                .font(.title3.weight(.semibold))
            Text("\(usb.message) · \(usb.deviceName)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            transferFileCard(transferItems)
            VStack(spacing: 8) {
                Button {
                    if let url = usb.lastDownloadedURL, FileManager.default.fileExists(atPath: url.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else {
                        TransferModel.openDownloads()
                    }
                } label: {
                    Text("Show in Finder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(primaryTint)
                .controlSize(.large)

                Button {
                    usb.lastDownloadedURL = nil
                    usb.lastTransferredItems = []
                } label: {
                    Text("Back to Phone")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            Spacer(minLength: 4)
        }
    }

    private func transferFailureView(error: String) -> some View {
        VStack(spacing: 12) {
            Spacer(minLength: 4)
            Image(systemName: "cable.connector.slash")
                .font(.system(size: 36))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("Transfer Failed")
                .font(.title3.weight(.semibold))
            Text(error)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !transferItems.isEmpty {
                transferFileCard(transferItems)
            }
            Spacer(minLength: 4)
            HStack(spacing: 8) {
                Button {
                    usb.disconnect()
                    usb.error = nil
                    usb.lastDownloadedURL = nil
                    usb.refresh()
                } label: {
                    Text("Back to Devices")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button {
                    retryTransfer()
                } label: {
                    Text("Try Again")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(primaryTint)
                .controlSize(.large)
                .disabled(transferItems.isEmpty || usb.deviceName.isEmpty)
            }
        }
    }

    private func transferFileCard(_ items: [USBItem]) -> some View {
        GroupBox {
            VStack(spacing: 0) {
                ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { index, item in
                    let icon = fileIconInfo(for: item.name, isFolder: item.folder)
                    HStack(spacing: 8) {
                        Image(systemName: icon.icon)
                            .foregroundStyle(icon.color)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: item.size), countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(.vertical, 4)
                    if index < min(items.count, 3) - 1 { Divider() }
                }
            }
            .padding(4)
        }
    }

    private func retryTransfer() {
        usb.error = nil
        let retryItems = transferItems
        guard !retryItems.isEmpty else { return }
        usb.selectedItemIds = Set(retryItems.map(\.id))
        usb.downloadSelected()
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock(); urls.append(url); lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { usb.upload(urls) }
        }
        return true
    }
}
