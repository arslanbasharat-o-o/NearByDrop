import Foundation

struct MediaImportSource: Identifiable {
    let id: UInt32
    let name: String
    let bytes: UInt64
    let key: String
    static func isMedia(_ name: String) -> Bool {
        ["jpg","jpeg","png","heic","heif","dng","mp4","mov","m4v","3gp","webm"].contains((name as NSString).pathExtension.lowercased())
    }
}

struct MediaImportSummary {
    var saved: [URL] = []
    var verified = 0
    var cancelled = false
    var error: String?
    var message: String {
        let count = "\(saved.count) imported · \(verified) already imported and verified"
        if let error { return count + ". Stopped: " + error }
        return count + (cancelled ? ". Cancelled; completed copies are kept." : ". Originals remain on the phone.")
    }
}

enum MediaImporter {
    static func run(sources: [MediaImportSource], destination: URL, ledgerFile: URL,
                    cancelled: () -> Bool, fetch: (MediaImportSource, URL) throws -> URL) throws -> MediaImportSummary {
        guard !sources.isEmpty, sources.count <= 1000 else {
            throw NSError(domain: "Import", code: 1, userInfo: [NSLocalizedDescriptionKey: "Choose 1–1,000 photos or videos from the current phone folder."])
        }
        var ledger = try USBImportLedger(file: ledgerFile)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("NearbyDrop-Import-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        var summary = MediaImportSummary()
        var folder: URL?
        for source in sources {
            if cancelled() { summary.cancelled = true; break }
            do {
                guard MediaImportSource.isMedia(source.name), source.name == (source.name as NSString).lastPathComponent,
                      !source.name.contains("\\"), !source.name.contains(":"), source.name != ".", source.name != ".." else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                let downloaded = try fetch(source, scratch)
                guard downloaded.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == scratch.resolvingSymlinksInPath().standardizedFileURL,
                      let values = try? downloaded.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, size >= 0,
                      UInt64(size) == source.bytes else { throw CocoaError(.fileReadCorruptFile) }
                if cancelled() { summary.cancelled = true; break }
                let digest = try WorkspaceFiles.digest(of: downloaded, cancelled: cancelled)
                if try ledger.matchingDestination(source: source.key, digest: digest, cancelled: cancelled) != nil {
                    summary.verified += 1
                    try FileManager.default.removeItem(at: downloaded)
                    continue
                }
                if folder == nil {
                    let target = destination.appendingPathComponent("Media Import " + UUID().uuidString.prefix(8), isDirectory: true)
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                    folder = target
                }
                guard let folder else { throw CocoaError(.fileWriteUnknown) }
                let target = folder.appendingPathComponent(downloaded.lastPathComponent)
                try FileManager.default.moveItem(at: downloaded, to: target)
                guard try WorkspaceFiles.digest(of: target, cancelled: cancelled) == digest else { throw CocoaError(.fileReadCorruptFile) }
                summary.saved.append(target)
                try ledger.record(ImportReceipt(source: source.key, digest: digest, destination: target, bytes: source.bytes, date: Date()))
            } catch {
                if cancelled() { summary.cancelled = true }
                else { summary.error = error.localizedDescription }
                break
            }
        }
        return summary
    }
}
