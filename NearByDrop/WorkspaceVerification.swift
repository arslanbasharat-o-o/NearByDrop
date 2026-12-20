#if DEBUG
import Cocoa
import NearbyShare
import CryptoKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

/// Runs only in an isolated, copied Debug application via scripts/tests/workspace-client.sh.
enum WorkspaceVerification {
    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw ShortcutSharingError("Verification failed: " + message) }
    }
    static func rejects(_ message: String, _ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw ShortcutSharingError("Expected rejection: " + message)
    }
    @MainActor static func wait(_ condition: () -> Bool) async throws {
        let until = Date().addingTimeInterval(10)
        while !condition() {
            if Date() > until { throw ShortcutSharingError("Timed out waiting for the asynchronous model.") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor static func run() async throws {
        guard ProcessInfo.processInfo.environment["NEARBYDROP_SELF_TEST"] == "1",
              Bundle.main.bundleIdentifier?.contains("WorkspaceTests") == true,
              PreviewRuntime.isSwiftUIPreviews else { throw ShortcutSharingError("Refusing to run verification with production preferences.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NearbyDrop-WorkspaceTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        defer { UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!) }
        UserDefaults.standard.set(false, forKey: "transferNotificationsEnabled")
        UserDefaults.standard.set(false, forKey: "hasCompletedOnboarding")
        UserDefaults.standard.set(false, forKey: "diagnosticsDisclosureSeen")

        try require(TransferRecoveryAdvice.advice(category: .sourceChanged, phase: .failed, receiverNearby: true).reviewFiles, "Changed sources require review")
        try require(TransferRecoveryAdvice.advice(category: .fileAccess, phase: .failed, receiverNearby: true).reviewFiles, "Lost access requires file selection")
        try require(TransferRecoveryAdvice.advice(category: .cancelled, phase: .failed, receiverNearby: true).title == "Transfer stopped", "Cancellation is not a network failure")
        try require(TransferRecoveryAdvice.advice(category: .network, phase: .failed, receiverNearby: false).title == "Find the receiver again", "Missing receiver has actionable guidance")
        print("PASS recovery: changed files, expired access, cancellation and missing receiver")

        let file = root.appendingPathComponent("queue.txt")
        try Data("original".utf8).write(to: file)
        let queue = TransferModel.makePreviewFixture(tab: .send, state: .empty)
        queue.setFiles([])
        let peer = RemoteDeviceInfo(name: "Test receiver", type: .phone, id: "workspace-test-only")
        queue.enqueue([file], for: peer)
        try await wait { !queue.preparingQueuedFiles }
        queue.enqueue([file], for: peer)
        try await wait { !queue.preparingQueuedFiles }
        try require(queue.queuedSends.count == 2 && queue.queuePaused, "New jobs do not send automatically")
        let second = queue.queuedSends[1].id
        queue.moveQueuedSendUp(second)
        try require(queue.queuedSends.first?.id == second, "Waiting jobs can be reordered")
        queue.runQueue()
        try require(!queue.sending && queue.queuedSends.count == 2, "Missing receiver never consumes a job")
        queue.pauseQueue()
        try Data("changed after queueing".utf8).write(to: file)
        queue.devices = [peer]
        queue.runQueue()
        try await wait { queue.outgoingPhase == .failed }
        try require(queue.queuePaused && queue.queuedSends.count == 1, "Failed job pauses subsequent jobs")
        try require(queue.recoveryAdvice.reviewFiles && !queue.sending, "Queued source is revalidated before a connection is opened")
        queue.cancelSend()
        try require(queue.queuePaused && queue.queuedSends.count == 1, "Cancel does not replay or discard another waiting job")
        queue.removeQueuedSend(queue.queuedSends[0].id)
        queue.setFiles([])
        try require(queue.queuedSends.isEmpty && !queue.hasPendingSharingWork, "Queue scopes and pending-work gate clear")
        print("PASS queue: explicit start, reorder, absent receiver, source change, pause and cancellation")

        let serial = TransferModel.makePreviewFixture(tab: .send, state: .empty)
        var starts: [ShareExtensionDelegate] = []
        serial.outgoingStartForTesting = { starts.append($0) }
        serial.devices = [peer]
        for _ in 0..<3 {
            serial.enqueue([file], for: peer)
            try await wait { !serial.preparingQueuedFiles }
        }
        serial.runQueue()
        try await wait { starts.count == 1 }
        try require(serial.queuedSends.count == 2 && serial.sending, "Only one queued transport may start")
        starts[0].connectionWasEstablished(pinCode: "1234")
        starts[0].transferAccepted()
        starts[0].transferFinished()
        try await wait { starts.count == 2 }
        try require(serial.queuedSends.count == 1 && serial.sending, "Success advances to the next job once")
        starts[0].transferFinished()
        try require(starts.count == 2, "Stale callbacks cannot start another job")
        serial.pauseQueue()
        starts[1].connectionWasEstablished(pinCode: "5678")
        starts[1].transferAccepted()
        starts[1].transferFinished()
        try await wait { !serial.sending }
        try require(starts.count == 2 && serial.queuedSends.count == 1, "Pause lets the current transfer finish without starting the next")
        serial.runQueue()
        try await wait { starts.count == 3 }
        serial.cancelSend()
        try require(serial.queuePaused && !serial.sending, "Cancelling an active job stops queue progression")
        serial.setFiles([])
        print("PASS queue integration: serial dispatch, success progression, stale callbacks, pause between jobs and active cancellation")

        let libraryRoot = root.appendingPathComponent("library")
        let library = WorkspaceLibrary(directory: libraryRoot)
        try rejects("Project path traversal") { _ = try library.create(name: "../escape", in: root) }
        let project = try library.create(name: "Inspection", in: root)
        try rejects("Existing project folder") { _ = try library.create(name: "Inspection", in: root) }
        library.record(projectID: project.id, name: "queue.txt", detail: "Local fixture receipt", url: file)
        let reloaded = WorkspaceLibrary(directory: libraryRoot)
        try require(reloaded.projects.count == 1 && reloaded.receipts.count == 1, "Project receipts survive reopening")
        let corruptRoot = root.appendingPathComponent("corrupt-library")
        try FileManager.default.createDirectory(at: corruptRoot, withIntermediateDirectories: false)
        let corruptFile = corruptRoot.appendingPathComponent("library.json")
        let corruptBytes = Data("preserve this damaged store".utf8)
        try corruptBytes.write(to: corruptFile)
        let corrupt = WorkspaceLibrary(directory: corruptRoot)
        try rejects("A damaged library must not be overwritten") { _ = try corrupt.create(name: "Unsafe replacement", in: root) }
        try require(Data(contentsOf: corruptFile) == corruptBytes, "Damaged library stays available for recovery")
        UserDefaults.standard.set(root.path, forKey: "downloadDirectoryURL")
        queue.beginProject(project)
        try require(queue.activeProject?.id == project.id && NearbyConnectionManager.downloadDirectory.resolvingSymlinksInPath() == project.directory.resolvingSymlinksInPath(), "Project session routes to the chosen folder")
        try require(UserDefaults.standard.string(forKey: "downloadDirectoryURL") == root.path, "Session never replaces saved destination")
        queue.endProject()
        try require(NearbyConnectionManager.sessionDownloadDirectory == nil && queue.downloadDirectory.resolvingSymlinksInPath() == root.resolvingSymlinksInPath(), "Ending a session restores the destination")
        print("PASS projects: safe folders, no overwrite, persistence and temporary destination restoration")

        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 16, bitsPerSample: 8,
                                      samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.bitmapData!.initialize(repeating: 180, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        let photo = root.appendingPathComponent("with-location.jpg")
        let imageWriter = CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(imageWriter, bitmap.cgImage!, [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.5, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 74.3, kCGImagePropertyGPSLongitudeRef: "E"]] as CFDictionary)
        try require(CGImageDestinationFinalize(imageWriter), "Photo fixture generated")
        let originalDigest = try WorkspaceFiles.digest(of: photo)
        let cleaned = try RecipeProcessor.prepare([photo], recipe: .privateJPEG, directory: root.appendingPathComponent("cleaned"))
        let cleanedSource = CGImageSourceCreateWithURL(cleaned[0] as CFURL, nil)!
        let properties = CGImageSourceCopyPropertiesAtIndex(cleanedSource, 0, nil)! as NSDictionary
        try require(properties[kCGImagePropertyGPSDictionary] == nil, "Location fields are not copied")
        let pdf = try RecipeProcessor.prepare([photo, photo], recipe: .photoPDF, directory: root.appendingPathComponent("pdf"))
        try require(PDFDocument(url: pdf[0])?.pageCount == 2, "PDF retains selected page order/count")
        let reduced = try RecipeProcessor.prepare([photo], recipe: .smallJPEG, directory: root.appendingPathComponent("small"))
        try require(FileManager.default.fileExists(atPath: reduced[0].path), "Smaller copy produced")
        try require(try WorkspaceFiles.digest(of: photo) == originalDigest, "Recipe originals are unchanged")
        let cancelled = root.appendingPathComponent("cancelled")
        try rejects("Recipe cancellation") { _ = try RecipeProcessor.prepare([photo], recipe: .photoPDF, directory: cancelled, cancelled: { true }) }
        try require(!FileManager.default.fileExists(atPath: cancelled.path), "Cancelled outputs are removed")
        try rejects("Unsupported recipe file") { _ = try RecipeProcessor.prepare([file], recipe: .photoPDF, directory: root.appendingPathComponent("invalid")) }
        print("PASS recipes: PDF, smaller copies, metadata removal, preserved originals and cancellation cleanup")

        let destination = root.appendingPathComponent("imported")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let ledgerFile = root.appendingPathComponent("import-ledger.json")
        try rejects("Cancel during file verification") { _ = try WorkspaceFiles.digest(of: file, cancelled: { true }) }
        let source = MediaImportSource(id: 1, name: "photo.jpg", bytes: 4, key: "phone/DCIM/photo.jpg")
        var contents = Data([1,2,3,4])
        let fetch: (MediaImportSource,URL) throws -> URL = { item, scratch in
            let url = scratch.appendingPathComponent(item.name); try contents.write(to: url); return url
        }
        let first = try MediaImporter.run(sources: [source], destination: destination, ledgerFile: ledgerFile, cancelled: { false }, fetch: fetch)
        try require(first.saved.count == 1 && first.error == nil, "New import completes and saves a receipt")
        let again = try MediaImporter.run(sources: [source], destination: destination, ledgerFile: ledgerFile, cancelled: { false }, fetch: fetch)
        try require(again.saved.isEmpty && again.verified == 1, "Repeated import verifies both copies before skipping")
        contents = Data([4,3,2,1])
        let changed = try MediaImporter.run(sources: [source], destination: destination, ledgerFile: ledgerFile, cancelled: { false }, fetch: fetch)
        try require(changed.saved.count == 1, "Same name and size never hide changed contents")
        try Data([9,9,9,9]).write(to: changed.saved[0])
        let edited = try MediaImporter.run(sources: [source], destination: destination, ledgerFile: ledgerFile, cancelled: { false }, fetch: fetch)
        try require(edited.saved.count == 1, "An edited destination is not treated as a verified copy")
        try require(try Data(contentsOf: changed.saved[0]) == Data([9,9,9,9]), "Reimport preserves locally edited copies")
        let bad = MediaImportSource(id: 2, name: "../escape.jpg", bytes: 4, key: "bad")
        let rejected = try MediaImporter.run(sources: [bad], destination: destination, ledgerFile: ledgerFile, cancelled: { false }, fetch: fetch)
        try require(rejected.error != nil && rejected.saved.isEmpty, "Import rejects unsafe names")
        var checks = 0
        let cancelResult = try MediaImporter.run(sources: [source], destination: destination, ledgerFile: ledgerFile,
            cancelled: { checks += 1; return checks > 1 }, fetch: fetch)
        try require(cancelResult.cancelled && cancelResult.saved.isEmpty, "Cancellation before commit never records a copy")
        print("PASS USB import: new copies, verified skips, changed content, edited destinations, unsafe names and cancellation")

        let now = Date()
        let message = DropAnnouncement(id: UUID().uuidString, title: "Local test", body: "A verified publisher message", kind: "announcement", language: "all",
                                       minimumVersion: "1.0.0", maximumVersion: "9.0.0", publishedAt: now.addingTimeInterval(-60), expiresAt: now.addingTimeInterval(3600),
                                       link: URL(string: "https://github.com/arslanbasharat-o-o/NearByDrop/releases"))
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        let payload = try encoder.encode(AnnouncementFeed.Payload(schema: 1, messages: [message]))
        let key = Curve25519.Signing.PrivateKey()
        let envelope = try JSONEncoder().encode(AnnouncementFeed.Envelope(payload: payload.base64EncodedString(), signature: key.signature(for: payload).base64EncodedString()))
        let decoded = try AnnouncementFeed.decode(envelope, publicKey: key.publicKey.rawRepresentation)
        try require(decoded.count == 1 && decoded[0].title == message.title, "Verified publisher payload decodes")
        try require(!message.applies(version: "0.9.0", languages: ["en"], now: now), "Minimum version targeting works")
        try require(!message.applies(version: "10.0.0", languages: ["en"], now: now), "Maximum version targeting works")
        try require(!message.applies(version: "2.7.0", languages: ["en"], now: now.addingTimeInterval(7200)), "Expired announcements disappear")
        try rejects("Wrong publisher key") { _ = try AnnouncementFeed.decode(envelope, publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation) }
        for link in ["javascript:alert(1)","https://github.com.evil.invalid/arslanbasharat-o-o/NearByDrop","https://github.com/arslanbasharat-o-o/NearByDrop-evil","https://user@github.com/arslanbasharat-o-o/NearByDrop"] {
            try require(!DropAnnouncement.allowedLink(URL(string: link)!), "Announcement links stay on official origins")
        }
        let suite = "NearbyDrop.WorkspaceVerification." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(envelope, forKey: "announcementFeed")
        let inbox = AnnouncementService(defaults: defaults, publicKey: key.publicKey.rawRepresentation)
        try require(inbox.unreadCount == 1, "Verified cached announcement appears offline")
        inbox.markRead(message.id)
        try require(inbox.unreadCount == 0, "Read state persists independently of alert permissions")
        if let path = ProcessInfo.processInfo.environment["NEARBYDROP_PHP_FEED"],
           let publicText = ProcessInfo.processInfo.environment["NEARBYDROP_PHP_PUBLIC"], let publicKey = Data(base64Encoded: publicText) {
            let phpFeed = try AnnouncementFeed.decode(Data(contentsOf: URL(fileURLWithPath: path)), publicKey: publicKey)
            try require(phpFeed.count == 1 && phpFeed[0].minimumVersion == "2.7.0", "PHP publisher and Swift client interoperate")
        } else { throw ShortcutSharingError("Missing PHP interoperability fixture.") }
        print("PASS announcements: publisher verification, cache, read state, targeting, expiry, safe links and PHP interoperability")
        print("WORKSPACE VERIFICATION PASSED")
    }
}
#endif
