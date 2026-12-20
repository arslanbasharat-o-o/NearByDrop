import AppIntents
import Cocoa

struct PrepareNearbyDropFilesIntent: AppIntent {
    static var title: LocalizedStringResource = "Prepare Files in Nearby Drop"
    static var description = IntentDescription("Prepare file copies for review in Nearby Drop. Choose the receiver and confirm sending in the app.")
    // macOS 14 compatibility; newer supportedModes APIs require a newer deployment target.
    static var openAppWhenRun: Bool = true
    @Parameter(title: "Files") var files: [IntentFile]
    static var parameterSummary: some ParameterSummary { Summary("Prepare \(\.$files) for sharing") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !files.isEmpty, files.count <= 128 else { throw ShortcutSharingError("Choose 1–128 files.") }
        let available = await MainActor.run {
            guard let app = NSApp.delegate as? AppDelegate else { return false }
            return !app.model.sending && !app.model.usb.busy && !app.model.preparingFiles && app.model.urls.isEmpty
        }
        guard available else { throw ShortcutSharingError("Finish or clear the current selection before preparing another share.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NearbyDrop-Shortcut-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var handedOff = false
        defer { if !handedOff { try? FileManager.default.removeItem(at: directory) } }
        var copies: [URL] = []
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let name = (file.filename as NSString).lastPathComponent
            guard !name.isEmpty, name != ".", name != ".." else { throw ShortcutSharingError("A file has an invalid name.") }
            let copy = directory.appendingPathComponent(String(index + 1) + "-" + name)
            if let url = file.fileURL {
                let acquired = url.startAccessingSecurityScopedResource()
                defer { if acquired { url.stopAccessingSecurityScopedResource() } }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw ShortcutSharingError("Choose regular files. Share folders from Nearby Drop directly.")
                }
                FileManager.default.createFile(atPath: copy.path, contents: nil, attributes: [.posixPermissions: 0o600])
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                let output = try FileHandle(forWritingTo: copy)
                defer { try? output.close() }
                while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                    try Task.checkCancellation()
                    try output.write(contentsOf: chunk)
                }
            } else {
                let data = file.data
                guard data.count <= 64 * 1024 * 1024 else { throw ShortcutSharingError("For large files, provide files on disk instead of in-memory data.") }
                try data.write(to: copy, options: .atomic)
            }
            copies.append(copy)
        }
        let staged = await MainActor.run {
            guard let app = NSApp.delegate as? AppDelegate, !app.model.sending, !app.model.usb.busy,
                  !app.model.preparingFiles, app.model.urls.isEmpty else { return false }
            app.model.stageRecipeFiles(copies); app.showPopover(); return true
        }
        guard staged else { throw ShortcutSharingError("Nearby Drop became busy. Your original files are unchanged; try again when it is idle.") }
        handedOff = true
        return .result(dialog: "Files are prepared in Nearby Drop. Review them and choose a receiver.")
    }
}

struct OpenNearbyDropUSBIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Nearby Drop USB"
    static var description = IntentDescription("Open the USB browser and media import workspace. Unlock your phone and choose File transfer.")
    static var openAppWhenRun: Bool = true
    @MainActor func perform() async throws -> some IntentResult {
        guard let app = NSApp.delegate as? AppDelegate else { throw ShortcutSharingError("Open Nearby Drop and try again.") }
        app.showWorkspace(.usb)
        return .result()
    }
}

struct ShortcutSharingError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
