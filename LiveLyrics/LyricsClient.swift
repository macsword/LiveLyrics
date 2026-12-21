import Foundation

struct LyricsQuery: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval

    var cacheKey: String {
        let seconds = Int(duration.rounded())
        return [artist, title, album, String(seconds)]
            .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
            .joined(separator: "\u{1f}")
    }

    var durationSeconds: Int {
        max(1, min(3600, Int(duration.rounded())))
    }
}

enum LyricsLoadState: Equatable {
    case idle
    case loading
    case loaded(LyricDocument, instrumental: Bool)
    case missing
    case failed(String)
}

struct LyricRecord: Equatable {
    var trackName: String
    var artistName: String
    var albumName: String
    var duration: Double
    var instrumental: Bool
    var plainLyrics: String?
    var syncedLyrics: String?

    var document: LyricDocument? {
        if let synced = syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !synced.isEmpty {
            let document = LyricsParser.parseSynced(synced)
            if !document.lines.isEmpty { return document }
        }
        if let plain = plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
            let document = LyricsParser.parsePlain(plain)
            if !document.lines.isEmpty { return document }
        }
        return nil
    }
}

enum LyricsClientError: Error {
    case badURL
    case status(Int)
}

struct LyricsClient {
    var session: URLSession = .shared
    var cacheURL: URL = LyricsClient.defaultCacheURL

    static let defaultCacheURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("LiveLyrics/lyrics-cache.json", isDirectory: false)
    }()

    func load(query: LyricsQuery) async -> LyricsLoadState {
        if let cached = cachedRecord(for: query) {
            return state(for: cached)
        }
        do {
            let record = try await fetch(query: query)
            store(record, for: query)
            return state(for: record)
        } catch {
            return .failed("Couldn't reach the lyrics service.")
        }
    }

    private func state(for record: LyricRecord?) -> LyricsLoadState {
        guard let record else { return .missing }
        if record.instrumental && record.document == nil {
            return .loaded(LyricDocument(lines: [], isSynced: true), instrumental: true)
        }
        guard let document = record.document else { return .missing }
        return .loaded(document, instrumental: record.instrumental)
    }

    private func fetch(query: LyricsQuery) async throws -> LyricRecord? {
        if let exact = try await get(path: "/api/get", query: query, includeAlbum: true, includeDuration: true) {
            return exact
        }
        let matches = try await search(query: query)
        return Self.bestMatch(in: matches, for: query)
    }

    private func get(path: String, query: LyricsQuery, includeAlbum: Bool, includeDuration: Bool) async throws -> LyricRecord? {
        var items = [
            URLQueryItem(name: "track_name", value: query.title),
            URLQueryItem(name: "artist_name", value: query.artist),
        ]
        if includeAlbum, !query.album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: query.album))
        }
        if includeDuration {
            items.append(URLQueryItem(name: "duration", value: String(query.durationSeconds)))
        }
        let (data, response) = try await send(path: path, items: items)
        if response.statusCode == 404 { return nil }
        guard (200..<300).contains(response.statusCode) else {
            throw LyricsClientError.status(response.statusCode)
        }
        return try JSONDecoder().decode(LyricRecord.self, from: data)
    }

    private func search(query: LyricsQuery) async throws -> [LyricRecord] {
        let items = [
            URLQueryItem(name: "track_name", value: query.title),
            URLQueryItem(name: "artist_name", value: query.artist),
        ]
        let (data, response) = try await send(path: "/api/search", items: items)
        if response.statusCode == 404 { return [] }
        guard (200..<300).contains(response.statusCode) else {
            throw LyricsClientError.status(response.statusCode)
        }
        return try JSONDecoder().decode([LyricRecord].self, from: data)
    }

    private func send(path: String, items: [URLQueryItem]) async throws -> (Data, HTTPURLResponse) {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "lrclib.net"
        components.path = path
        components.queryItems = items
        guard let url = components.url else { throw LyricsClientError.badURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("LiveLyrics/1.0 (macOS desktop widget)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsClientError.status(-1) }
        return (data, http)
    }

    static func bestMatch(in records: [LyricRecord], for query: LyricsQuery) -> LyricRecord? {
        records.max { lhs, rhs in
            score(lhs, query: query) < score(rhs, query: query)
        }
    }

    private static func score(_ record: LyricRecord, query: LyricsQuery) -> Double {
        var score = 0.0
        if record.document?.isSynced == true { score += 100 }
        else if record.document != nil { score += 25 }
        score -= abs(record.duration - query.duration)
        if record.albumName.compare(query.album, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            score += 8
        }
        if record.artistName.compare(query.artist, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            score += 4
        }
        return score
    }

    private struct CacheFile: Codable {
        var entries: [String: LyricRecord]
    }

    private func cachedRecord(for query: LyricsQuery) -> LyricRecord? {
        guard let data = try? Data(contentsOf: cacheURL),
              let file = try? JSONDecoder().decode(CacheFile.self, from: data) else { return nil }
        return file.entries[query.cacheKey]
    }

    private func store(_ record: LyricRecord?, for query: LyricsQuery) {
        guard let record else { return }
        var entries = (try? Data(contentsOf: cacheURL)).flatMap {
            try? JSONDecoder().decode(CacheFile.self, from: $0).entries
        } ?? [:]
        entries[query.cacheKey] = record
        if entries.count > 200, let oldest = entries.keys.sorted().first {
            entries.removeValue(forKey: oldest)
        }
        let file = CacheFile(entries: entries)
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }
}

extension LyricRecord: Codable {
    enum CodingKeys: String, CodingKey {
        case trackName, artistName, albumName, duration, instrumental, plainLyrics, syncedLyrics
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        trackName = try container.decodeIfPresent(String.self, forKey: .trackName) ?? ""
        artistName = try container.decodeIfPresent(String.self, forKey: .artistName) ?? ""
        albumName = try container.decodeIfPresent(String.self, forKey: .albumName) ?? ""
        if let value = try? container.decode(Double.self, forKey: .duration) {
            duration = value
        } else {
            duration = 0
        }
        instrumental = try container.decodeIfPresent(Bool.self, forKey: .instrumental) ?? false
        plainLyrics = try container.decodeIfPresent(String.self, forKey: .plainLyrics)
        syncedLyrics = try container.decodeIfPresent(String.self, forKey: .syncedLyrics)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(trackName, forKey: .trackName)
        try container.encode(artistName, forKey: .artistName)
        try container.encode(albumName, forKey: .albumName)
        try container.encode(duration, forKey: .duration)
        try container.encode(instrumental, forKey: .instrumental)
        try container.encodeIfPresent(plainLyrics, forKey: .plainLyrics)
        try container.encodeIfPresent(syncedLyrics, forKey: .syncedLyrics)
    }
}
