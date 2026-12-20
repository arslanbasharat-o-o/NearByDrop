import Foundation
import Combine
import CryptoKit

struct DropProject: Codable, Identifiable {
    let id: UUID
    let name: String
    let directory: URL
    let bookmark: Data
    let created: Date
}

struct ProjectReceipt: Codable, Identifiable {
    let id: UUID
    let projectID: UUID
    let date: Date
    let name: String
    let detail: String
    let url: URL?
}

struct ImportReceipt: Codable {
    let source: String
    let digest: String
    let destination: URL
    let bytes: UInt64
    let date: Date
}

enum WorkspaceFiles {
    static func privateDirectory(_ name: String) throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("Nearby Drop", isDirectory: true).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        return base
    }

    static func save<T: Encodable>(_ value: T, at url: URL) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func digest(of url: URL, cancelled: () -> Bool = { false }) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            if cancelled() { throw CancellationError() }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func safeProjectName(_ name: String) throws -> String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 80, value != ".", value != "..",
              !value.contains("/"), !value.contains(":"), !value.contains("\\"),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw NSError(domain: "Project", code: 1, userInfo: [NSLocalizedDescriptionKey: "Use a project name of 1–80 characters without path separators."])
        }
        return value
    }
}

final class WorkspaceLibrary: ObservableObject {
    static let shared = WorkspaceLibrary()
    @Published private(set) var projects: [DropProject] = []
    @Published private(set) var receipts: [ProjectReceipt] = []
    @Published var error: String?
    private var root: URL?
    private var loadingFailed = false

    init(directory: URL? = nil) {
        do {
            root = try directory ?? WorkspaceFiles.privateDirectory("Projects")
            guard let root else { return }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("library.json")
            if FileManager.default.fileExists(atPath: file.path) {
                let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
                projects = saved.projects; receipts = saved.receipts
            }
        } catch { loadingFailed = true; self.error = "Could not read the project library: \(error.localizedDescription)" }
    }

    private struct Saved: Codable { let projects: [DropProject]; let receipts: [ProjectReceipt] }
    private func save() throws {
        guard !loadingFailed, let root else { throw CocoaError(.fileWriteNoPermission) }
        try WorkspaceFiles.save(Saved(projects: projects, receipts: receipts), at: root.appendingPathComponent("library.json"))
    }

    @discardableResult func create(name: String, in parent: URL) throws -> DropProject {
        guard !loadingFailed, root != nil else { throw ShortcutSharingError("The project library could not be loaded. Preserve its library.json file and restore a valid backup before adding projects.") }
        let name = try WorkspaceFiles.safeProjectName(name)
        let acquired = parent.startAccessingSecurityScopedResource()
        defer { if acquired { parent.stopAccessingSecurityScopedResource() } }
        let directory = parent.appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: directory.path) else {
            throw NSError(domain: "Project", code: 2, userInfo: [NSLocalizedDescriptionKey: "That folder already exists. Choose another project name."])
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let bookmark = try directory.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        let project = DropProject(id: UUID(), name: name, directory: directory, bookmark: bookmark, created: Date())
        projects.append(project)
        do { try save() } catch { projects.removeAll { $0.id == project.id }; throw error }
        return project
    }

    func record(projectID: UUID, name: String, detail: String, url: URL?) {
        receipts.insert(ProjectReceipt(id: UUID(), projectID: projectID, date: Date(), name: name, detail: detail, url: url), at: 0)
        receipts = Array(receipts.prefix(1000))
        do { try save() } catch { self.error = "The transfer completed, but its project receipt could not be saved: \(error.localizedDescription)" }
    }
}

/// Receipts only skip copies when both the freshly-read source and saved destination match.
/// Remote names, sizes and MTP object IDs alone never establish identity.
struct USBImportLedger {
    private(set) var receipts: [ImportReceipt]
    let file: URL

    init(file: URL) throws {
        self.file = file
        receipts = FileManager.default.fileExists(atPath: file.path)
            ? try JSONDecoder().decode([ImportReceipt].self, from: Data(contentsOf: file)) : []
    }

    func matchingDestination(source: String, digest: String, cancelled: () -> Bool = { false }) throws -> URL? {
        for receipt in receipts.reversed() where receipt.source == source && receipt.digest == digest {
            guard let values = try? receipt.destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            if try WorkspaceFiles.digest(of: receipt.destination, cancelled: cancelled) == digest { return receipt.destination }
        }
        return nil
    }

    mutating func record(_ receipt: ImportReceipt) throws {
        receipts.removeAll { $0.source == receipt.source && $0.destination == receipt.destination }
        receipts.append(receipt)
        try WorkspaceFiles.save(receipts, at: file)
    }
}
