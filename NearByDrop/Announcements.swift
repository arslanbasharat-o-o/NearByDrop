import Foundation
import Combine
import CryptoKit
import UserNotifications

struct DropAnnouncement: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let body: String
    let kind: String
    let language: String
    let minimumVersion: String?
    let maximumVersion: String?
    let publishedAt: Date
    let expiresAt: Date
    let link: URL?

    func applies(version: String, languages: [String], now: Date) -> Bool {
        guard publishedAt <= now, expiresAt > now else { return false }
        if let minimumVersion, version.compare(minimumVersion, options: .numeric) == .orderedAscending { return false }
        if let maximumVersion, version.compare(maximumVersion, options: .numeric) == .orderedDescending { return false }
        return language == "all" || languages.contains { $0.lowercased() == language.lowercased() || $0.split(separator: "-").first?.lowercased() == language.lowercased() }
    }

    static func allowedLink(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil else { return false }
        if url.host == "github.com" { return url.path == "/arslanbasharat-o-o/NearByDrop" || url.path.hasPrefix("/arslanbasharat-o-o/NearByDrop/") }
        if url.host == "arslanbasharat-o-o.github.io" { return url.path == "/NearByDrop" || url.path.hasPrefix("/NearByDrop/") }
        return false
    }
}

enum AnnouncementFeed {
    struct Envelope: Codable { let payload: String; let signature: String }
    struct Payload: Codable { let schema: Int; let messages: [DropAnnouncement] }

    static func decode(_ data: Data, publicKey: Data) throws -> [DropAnnouncement] {
        guard data.count <= 256_000 else { throw CocoaError(.fileReadTooLarge) }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard let payload = Data(base64Encoded: envelope.payload), payload.count <= 128_000,
              let signature = Data(base64Encoded: envelope.signature),
              try Curve25519.Signing.PublicKey(rawRepresentation: publicKey).isValidSignature(signature, for: payload) else {
            throw NSError(domain: "Announcements", code: 1, userInfo: [NSLocalizedDescriptionKey: "The announcement publisher could not be verified."])
        }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        let feed = try decoder.decode(Payload.self, from: payload)
        guard feed.schema == 1, feed.messages.count <= 100, Set(feed.messages.map(\.id)).count == feed.messages.count,
              feed.messages.allSatisfy({ message in
                  UUID(uuidString: message.id) != nil && !message.title.isEmpty && message.title.count <= 120 &&
                  message.body.count <= 4000 && ["announcement", "release", "tip", "service"].contains(message.kind) &&
                  message.expiresAt > message.publishedAt && (message.link == nil || DropAnnouncement.allowedLink(message.link!))
              }) else { throw CocoaError(.fileReadCorruptFile) }
        return feed.messages
    }
}

final class AnnouncementService: ObservableObject {
    static let shared = AnnouncementService()
    @Published private(set) var messages: [DropAnnouncement] = []
    @Published private(set) var busy = false
    @Published var status = "Announcements appear here after they are published."
    @Published private(set) var readIDs: Set<String>
    private let defaults: UserDefaults
    private let endpoint: URL?
    private let publicKey: Data?
    private var notifiedIDs: Set<String>
    private var polling: Task<Void, Never>?
    private var lastAttempt = Date.distantPast

    init(defaults: UserDefaults = .standard, endpoint: URL? = nil, publicKey: Data? = nil) {
        self.defaults = defaults
        self.endpoint = endpoint ?? URL(string: "https://nearbydrop.runs-at.dev/announcements.php")
        self.publicKey = publicKey ?? (Bundle.main.object(forInfoDictionaryKey: "AnnouncementPublicKey") as? String).flatMap { Data(base64Encoded: $0) }
        readIDs = Set(defaults.stringArray(forKey: "announcementReadIDs") ?? [])
        notifiedIDs = Set(defaults.stringArray(forKey: "announcementNotifiedIDs") ?? [])
        if let data = defaults.data(forKey: "announcementFeed"), let key = self.publicKey,
           let cached = try? AnnouncementFeed.decode(data, publicKey: key) { messages = cached }
    }

    var visibleMessages: [DropAnnouncement] {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        return messages.filter { $0.applies(version: version, languages: Locale.preferredLanguages, now: Date()) }
            .sorted { $0.publishedAt > $1.publishedAt }
    }
    var unreadCount: Int { visibleMessages.filter { !readIDs.contains($0.id) }.count }

    @MainActor func start() {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                do { try await Task.sleep(nanoseconds: 6 * 60 * 60 * 1_000_000_000) } catch { break }
            }
        }
    }

    @MainActor func refresh() async {
        guard !busy, Date().timeIntervalSince(lastAttempt) >= 60 else { return }
        guard let endpoint, endpoint.scheme == "https", let publicKey, publicKey.count == 32 else {
            status = "The announcement publisher is not configured in this build."; return
        }
        busy = true; lastAttempt = Date()
        defer { busy = false }
        do {
            var request = URLRequest(url: endpoint); request.timeoutInterval = 15
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (stream, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.host == endpoint.host else { throw URLError(.badServerResponse) }
            var bytes = Data()
            for try await byte in stream {
                guard bytes.count < 256_000 else { throw CocoaError(.fileReadTooLarge) }
                bytes.append(byte)
            }
            let feed = try AnnouncementFeed.decode(bytes, publicKey: publicKey)
            messages = feed
            defaults.set(bytes, forKey: "announcementFeed")
            status = "Checked \(Date().formatted(date: .abbreviated, time: .shortened))"
            if defaults.bool(forKey: "announcementAlertsEnabled") {
                let unseen = visibleMessages.filter { !notifiedIDs.contains($0.id) && !readIDs.contains($0.id) }
                // One digest avoids a flood on first launch or after a long offline period.
                if let first = unseen.first {
                    notifiedIDs.formUnion(unseen.map(\.id))
                    defaults.set(Array(notifiedIDs.suffix(1000)), forKey: "announcementNotifiedIDs")
                    notify(first, count: unseen.count)
                }
            }
        } catch { status = "Could not refresh announcements. Previously verified messages remain available until they expire." }
    }

    @MainActor func requestAlertPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func markRead(_ id: String) {
        readIDs.insert(id)
        defaults.set(Array(readIDs.suffix(1000)), forKey: "announcementReadIDs")
    }

    private func notify(_ message: DropAnnouncement, count: Int) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = count == 1 ? message.title : "\(count) announcements from Nearby Drop"
            content.body = count == 1 ? message.body : "Open the announcement inbox to read the latest updates."
            content.categoryIdentifier = "NearbyDrop.Announcements"
            center.add(UNNotificationRequest(identifier: "NearbyDrop.Announcement." + message.id, content: content, trigger: nil))
        }
    }
    deinit { polling?.cancel() }
}
