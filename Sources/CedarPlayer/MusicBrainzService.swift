import Foundation

/// A release returned by MusicBrainz search.
struct MusicBrainzRelease: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let artist: String
    let date: String?
    let country: String?
    let status: String?
    let trackCount: Int
    let score: Int

    var year: String {
        guard let date, date.count >= 4 else { return "" }
        return String(date.prefix(4))
    }

    var detailsText: String {
        [year, country ?? "", trackCount > 0 ? L10n.format("%ld треков", trackCount) : ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

struct MusicBrainzTrack: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let number: Int
    let disc: Int
    let length: TimeInterval?
}

struct MusicBrainzReleaseDetail: Identifiable {
    let id: String
    let title: String
    let artist: String
    let date: String?
    let country: String?
    let status: String?
    let tracks: [MusicBrainzTrack]

    var year: String {
        guard let date, date.count >= 4 else { return "" }
        return String(date.prefix(4))
    }

    var detailsText: String {
        [year, country ?? "", status ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

struct MusicBrainzMetadata: Equatable {
    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var year: String
    var trackNumber: Int
    var discNumber: Int
}

struct MusicBrainzMatch {
    let local: Track
    let remote: MusicBrainzTrack?
}

enum MusicBrainzMatcher {
    static func matches(localTracks: [Track],
                        remoteTracks: [MusicBrainzTrack]) -> [MusicBrainzMatch] {
        guard !localTracks.isEmpty, !remoteTracks.isEmpty else {
            return localTracks.map { MusicBrainzMatch(local: $0, remote: nil) }
        }

        if localTracks.count == remoteTracks.count,
           zip(localTracks, remoteTracks).allSatisfy({ pair in
               pair.0.trackNumber == 0 || pair.1.number == 0
                   || pair.0.trackNumber == pair.1.number
           }) {
            return zip(localTracks, remoteTracks).map {
                MusicBrainzMatch(local: $0.0, remote: $0.1)
            }
        }

        var used = Set<String>()
        return localTracks.map { local in
            let available = remoteTracks.filter { !used.contains($0.id) }
            let byNumber = available.first {
                local.trackNumber > 0
                    && $0.number == local.trackNumber
                    && (local.discNumber == 0 || $0.disc == local.discNumber)
            }
            let byTitle = available.first {
                normalized($0.title) == normalized(local.title)
            }
            let byDuration = available.first {
                guard let length = $0.length else { return false }
                return abs(length - local.duration) <= 1.5
            }
            let match = byNumber ?? byTitle ?? byDuration
            if let match { used.insert(match.id) }
            return MusicBrainzMatch(local: local, remote: match)
        }
    }

    static func normalized(_ value: String) -> String {
        value
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
            .lowercased()
    }
}

enum MusicBrainzError: LocalizedError {
    case disabled
    case noQuery
    case noResults
    case network(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .disabled:
            return L10n.string("MusicBrainz выключен в настройках")
        case .noQuery:
            return L10n.string("Недостаточно данных для поиска")
        case .noResults:
            return L10n.string("Релиз не найден в MusicBrainz")
        case .network(let message):
            return L10n.format("Ошибка сети MusicBrainz: %@", message)
        case .decoding(let message):
            return L10n.format("Некорректный ответ MusicBrainz: %@", message)
        }
    }
}

/// MusicBrainz metadata lookup with a one-request-per-second limit and a
/// persistent JSON cache. Cover art is downloaded from the Cover Art Archive.
actor MusicBrainzService {
    static let shared = MusicBrainzService()

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: "musicBrainzEnabled") == nil { return true }
        return UserDefaults.standard.bool(forKey: "musicBrainzEnabled")
    }

    static func query(artist: String, album: String, fallbackTitle: String = "") -> String {
        var parts: [String] = []
        if !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("release:\"\(escaped(album))\"")
        }
        if !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("artist:\"\(escaped(artist))\"")
        }
        if parts.isEmpty, !fallbackTitle.isEmpty {
            parts.append("release:\"\(escaped(fallbackTitle))\"")
        }
        return parts.joined(separator: " AND ")
    }

    static func escaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private struct CacheEntry: Codable {
        let date: Date
        let data: Data
    }

    private struct SearchResponse: Decodable {
        let releases: [WireRelease]?
    }

    private struct WireRelease: Decodable {
        let id: String?
        let title: String?
        let date: String?
        let country: String?
        let status: String?
        let score: Int?
        let trackCount: Int?
        let artistCredit: [WireArtistCredit]?

        enum CodingKeys: String, CodingKey {
            case id, title, date, country, status, score
            case trackCount = "track-count"
            case artistCredit = "artist-credit"
        }
    }

    private struct DetailResponse: Decodable {
        let id: String?
        let title: String?
        let date: String?
        let country: String?
        let status: String?
        let artistCredit: [WireArtistCredit]?
        let media: [WireMedium]?

        enum CodingKeys: String, CodingKey {
            case id, title, date, country, status, media
            case artistCredit = "artist-credit"
        }
    }

    private struct WireMedium: Decodable {
        let position: Int?
        let tracks: [WireTrack]?
    }

    private struct WireTrack: Decodable {
        let id: String?
        let number: String?
        let title: String?
        let length: Int?
        let artistCredit: [WireArtistCredit]?

        enum CodingKeys: String, CodingKey {
            case id, number, title, length
            case artistCredit = "artist-credit"
        }
    }

    private struct WireArtistCredit: Decodable {
        let name: String?
        let joinphrase: String?
    }

    private let session: URLSession
    private let cacheURL: URL
    private let cacheTTL: TimeInterval = 7 * 24 * 60 * 60
    private let cacheRetention: TimeInterval = 30 * 24 * 60 * 60
    private let maxDiskEntries = 400
    private let maxMemoryEntries = 80
    private let maxResponseBytes = 10 * 1024 * 1024
    private let userAgent = "CedarPlayer/1.4 (https://github.com/andfriden/CedarPlayer)"

    private let ioQueue = DispatchQueue(label: "cedar.musicbrainz.cache.io", qos: .utility)

    private var lastRequestAt: Date?
    private var memoryCache: [String: CacheEntry] = [:]
    private var diskEntries: [String: CacheEntry] = [:]
    private var diskCacheLoaded = false
    private var pendingPersistTask: Task<Void, Never>?

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        session = URLSession(configuration: configuration)
        cacheURL = Self.defaultCacheURL()
    }

    func searchReleases(query: String) async throws -> [MusicBrainzRelease] {
        guard Self.isEnabled else { throw MusicBrainzError.disabled }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw MusicBrainzError.noQuery }

        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release")!
        components.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "10")
        ]
        guard let url = components.url else { throw MusicBrainzError.noQuery }

        let data = try await request(url, cacheKey: url.absoluteString, disk: true)
        let releases = try Self.decodeSearch(data)
        guard !releases.isEmpty else { throw MusicBrainzError.noResults }
        return releases.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    func release(id: String) async throws -> MusicBrainzReleaseDetail {
        guard Self.isEnabled else { throw MusicBrainzError.disabled }
        guard let url = URL(string: "https://musicbrainz.org/ws/2/release/\(id)?inc=recordings+artist-credits&fmt=json") else {
            throw MusicBrainzError.noQuery
        }
        let data = try await request(url, cacheKey: url.absoluteString, disk: true)
        return try Self.decodeRelease(data, fallbackID: id)
    }

    func frontCover(releaseID: String) async -> Data? {
        guard Self.isEnabled else { return nil }
        guard let url = URL(string: "https://coverartarchive.org/release/\(releaseID)/front-500") else {
            return nil
        }
        return try? await request(url, cacheKey: "cover:\(releaseID)", disk: false, accept: "image/*")
    }

    // MARK: Request and cache

    private func request(_ url: URL,
                         cacheKey: String,
                         disk: Bool,
                         accept: String = "application/json") async throws -> Data {
        await loadDiskCacheIfNeeded()
        if let cached = validCacheEntry(cacheKey) {
            return cached
        }
        if disk, let cached = diskEntries[cacheKey],
           Date().timeIntervalSince(cached.date) < cacheTTL {
            remember(cacheKey, data: cached.data)
            return cached.data
        }

        try await waitForRateLimit()
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw MusicBrainzError.network("HTTP \(code)")
        }
        guard data.count <= maxResponseBytes else {
            throw MusicBrainzError.network("ответ слишком большой")
        }

        remember(cacheKey, data: data)
        if disk {
            diskEntries[cacheKey] = CacheEntry(date: Date(), data: data)
            scheduleDiskPersist()
        }
        return data
    }

    private func validCacheEntry(_ key: String) -> Data? {
        guard let entry = memoryCache[key],
              Date().timeIntervalSince(entry.date) < cacheTTL else { return nil }
        return entry.data
    }

    private func remember(_ key: String, data: Data) {
        memoryCache[key] = CacheEntry(date: Date(), data: data)
        guard memoryCache.count > maxMemoryEntries else { return }
        let oldest = memoryCache.min { $0.value.date < $1.value.date }?.key
        if let oldest { memoryCache.removeValue(forKey: oldest) }
    }

    private func waitForRateLimit() async throws {
        let interval: TimeInterval = 1.05
        if let lastRequestAt {
            let delay = interval - Date().timeIntervalSince(lastRequestAt)
            if delay > 0 {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
        lastRequestAt = Date()
    }

    private func loadDiskCacheIfNeeded() async {
        guard !diskCacheLoaded else { return }
        diskCacheLoaded = true
        let url = cacheURL
        let loaded = await withCheckedContinuation { continuation in
            ioQueue.async {
                let result = Self.readDiskEntries(from: url)
                continuation.resume(returning: result)
            }
        }
        let cutoff = Date().addingTimeInterval(-cacheRetention)
        diskEntries = loaded.filter { $0.value.date >= cutoff }
        if diskEntries.count > maxDiskEntries {
            diskEntries = Dictionary(uniqueKeysWithValues: diskEntries
                .sorted { $0.value.date > $1.value.date }
                .prefix(maxDiskEntries)
                .map { ($0.key, $0.value) })
        }
    }

    private static func readDiskEntries(from url: URL) -> [String: CacheEntry] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: CacheEntry].self, from: data) else {
            return [:]
        }
        return decoded
    }

    /// Debounced disk persistence: repeated cache hits in a short window write
    /// the file once, and the encoding runs off the actor on the I/O queue.
    private func scheduleDiskPersist() {
        pendingPersistTask?.cancel()
        pendingPersistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.performDiskPersist()
        }
    }

    private func performDiskPersist() async {
        let url = cacheURL
        let cutoff = Date().addingTimeInterval(-cacheRetention)
        var entries = diskEntries.filter { $0.value.date >= cutoff }
        if entries.count > maxDiskEntries {
            entries = Dictionary(uniqueKeysWithValues: entries
                .sorted { $0.value.date > $1.value.date }
                .prefix(maxDiskEntries)
                .map { ($0.key, $0.value) })
        }
        diskEntries = entries
        let snapshot = entries
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    static func decodeSearch(_ data: Data) throws -> [MusicBrainzRelease] {
        let response: SearchResponse
        do {
            response = try JSONDecoder().decode(SearchResponse.self, from: data)
        } catch {
            throw MusicBrainzError.decoding(error.localizedDescription)
        }
        return (response.releases ?? []).compactMap { wire -> MusicBrainzRelease? in
            guard let id = wire.id, let title = wire.title else { return nil }
            return MusicBrainzRelease(id: id,
                                      title: title,
                                      artist: artistString(wire.artistCredit),
                                      date: wire.date,
                                      country: wire.country,
                                      status: wire.status,
                                      trackCount: wire.trackCount ?? 0,
                                      score: wire.score ?? 0)
        }
    }

    static func decodeRelease(_ data: Data, fallbackID: String) throws -> MusicBrainzReleaseDetail {
        let response: DetailResponse
        do {
            response = try JSONDecoder().decode(DetailResponse.self, from: data)
        } catch {
            throw MusicBrainzError.decoding(error.localizedDescription)
        }

        let artist = artistString(response.artistCredit)
        var tracks: [MusicBrainzTrack] = []
        for medium in response.media ?? [] {
            let disc = medium.position ?? 1
            for track in medium.tracks ?? [] {
                guard let id = track.id, let title = track.title else { continue }
                let trackArtist = artistString(track.artistCredit)
                tracks.append(MusicBrainzTrack(id: id,
                                               title: title,
                                               artist: trackArtist.isEmpty ? artist : trackArtist,
                                               number: trackNumber(track.number),
                                               disc: disc,
                                               length: track.length.map { Double($0) / 1000 }))
            }
        }
        tracks.sort {
            if $0.disc != $1.disc { return $0.disc < $1.disc }
            if $0.number != $1.number { return $0.number < $1.number }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }

        return MusicBrainzReleaseDetail(id: response.id ?? fallbackID,
                                        title: response.title ?? "",
                                        artist: artist,
                                        date: response.date,
                                        country: response.country,
                                        status: response.status,
                                        tracks: tracks)
    }

    private static func defaultCacheURL() -> URL {
        if let custom = ProcessInfo.processInfo.environment["CEDAR_LIBRARY_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
                .appendingPathComponent("musicbrainz-cache.json")
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                             in: .userDomainMask)[0]
            .appendingPathComponent("CedarPlayer", isDirectory: true)
        return base.appendingPathComponent("musicbrainz-cache.json")
    }

    private static func artistString(_ credits: [WireArtistCredit]?) -> String {
        (credits ?? []).compactMap { credit in
            guard let name = credit.name else { return nil }
            return name + (credit.joinphrase ?? "")
        }.joined()
    }

    private static func trackNumber(_ raw: String?) -> Int {
        guard let raw else { return 0 }
        let digits = raw.prefix { $0.isNumber }
        return Int(digits) ?? 0
    }
}
