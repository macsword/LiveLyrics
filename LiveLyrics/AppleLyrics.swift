import Foundation

struct CatalogMatch {
    var songID: String
    var artworkURL: URL?
    var backgroundHex: String?
    var document: LyricDocument?
}

/// Apple Music catalog lookup using the public token embedded in music.apple.com.
/// Timed lyrics are often withheld from that token, so callers also check Music's cache.
enum AppleCatalog {
    static func lookup(_ query: LyricsQuery) async -> CatalogMatch? {
        guard let token = await AppleWebToken.current() else { return nil }
        let storefront = Locale.current.region?.identifier.lowercased() ?? "us"
        let storefronts = storefront == "us" ? ["us"] : [storefront, "us"]
        for store in storefronts {
            if let match = await search(query, storefront: store, token: token) {
                return match
            }
        }
        return nil
    }

    static func imageData(from url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("LiveLyrics/1.0 (macOS desktop widget)", forHTTPHeaderField: "User-Agent")
        return try? await URLSession.shared.data(for: request).0
    }

    private static func search(_ query: LyricsQuery, storefront: String, token: String) async -> CatalogMatch? {
        var items = [
            URLQueryItem(name: "term", value: "\(query.title) \(query.artist)"),
            URLQueryItem(name: "types", value: "songs"),
            URLQueryItem(name: "limit", value: "8"),
        ]
        guard let url = endpoint("/v1/catalog/\(storefront)/search", items: items) else { return nil }
        guard let root = await getJSON(url, token: token) as? [String: Any],
              let results = root["results"] as? [String: Any],
              let songs = (results["songs"] as? [String: Any])?["data"] as? [[String: Any]] else {
            return nil
        }

        let wantedTitle = normalized(query.title)
        let wantedArtist = normalized(query.artist)
        let ranked = songs.compactMap { song -> (song: [String: Any], score: Double)? in
            guard let attributes = song["attributes"] as? [String: Any],
                  let name = attributes["name"] as? String else { return nil }
            let title = normalized(name)
            guard title == wantedTitle || title.contains(wantedTitle) || wantedTitle.contains(title) else { return nil }
            var score = title == wantedTitle ? 100.0 : 40.0
            let artist = normalized(attributes["artistName"] as? String ?? "")
            if !wantedArtist.isEmpty, artist == wantedArtist || artist.contains(wantedArtist) || wantedArtist.contains(artist) {
                score += 40
            }
            if let millis = attributes["durationInMillis"] as? Double {
                score -= abs(millis / 1000 - query.duration)
            } else if let millis = attributes["durationInMillis"] as? Int {
                score -= abs(Double(millis) / 1000 - query.duration)
            }
            return (song, score)
        }
        guard let best = ranked.max(by: { $0.score < $1.score })?.song,
              let songID = best["id"] as? String,
              let attributes = best["attributes"] as? [String: Any] else { return nil }

        var match = CatalogMatch(
            songID: songID,
            artworkURL: artworkURL(from: attributes),
            backgroundHex: artworkBackgroundHex(from: attributes),
            document: nil
        )
        if let document = await lyrics(songID: songID, storefront: storefront, token: token) {
            match.document = document
        } else if let cached = AppleMusicCache.lyrics(songID: songID, title: query.title) {
            match.document = cached
        }
        return match
    }

    private static func lyrics(songID: String, storefront: String, token: String) async -> LyricDocument? {
        let paths = [
            "/v1/catalog/\(storefront)/songs/\(songID)/syllable-lyrics",
            "/v1/catalog/\(storefront)/songs/\(songID)?include=syllable-lyrics",
        ]
        for path in paths {
            guard let url = endpoint(path, items: []),
                  let json = await getJSON(url, token: token) else { continue }
            if let document = AppleLyricDocuments.document(in: json, titleHint: nil) {
                return document
            }
        }
        return nil
    }

    static func artworkBackgroundHex(from attributes: [String: Any]) -> String? {
        guard let artwork = attributes["artwork"] as? [String: Any] else { return nil }
        let hex = (artwork["bgColor"] as? String) ?? (artwork["backgroundColor"] as? String)
        guard let hex, !hex.isEmpty else { return nil }
        return hex
    }

    static func artworkURL(from attributes: [String: Any]) -> URL? {
        guard let artwork = attributes["artwork"] as? [String: Any],
              let template = artwork["url"] as? String else { return nil }
        let resolved = template
            .replacingOccurrences(of: "{w}", with: "320")
            .replacingOccurrences(of: "{h}", with: "320")
            .replacingOccurrences(of: "{c}", with: "bb")
            .replacingOccurrences(of: "{f}", with: "jpg")
        return URL(string: resolved)
    }

    private static func endpoint(_ path: String, items: [URLQueryItem]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "amp-api.music.apple.com"
        components.path = path
        if !items.isEmpty { components.queryItems = items }
        return components.url
    }

    private static func getJSON(_ url: URL, token: String) async -> Any? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    static func normalized(_ value: String) -> String {
        String(value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}

enum AppleWebToken {
    private static var cached: (token: String, expiry: Date)?
    private static let defaultsKey = "appleWebToken"
    private static let expiryKey = "appleWebTokenExpiry"

    static func current() async -> String? {
        if let cached, cached.expiry > Date().addingTimeInterval(3600) {
            return cached.token
        }
        if let saved = UserDefaults.standard.string(forKey: defaultsKey),
           let expiry = UserDefaults.standard.object(forKey: expiryKey) as? Date,
           expiry > Date().addingTimeInterval(3600) {
            cached = (saved, expiry)
            return saved
        }
        guard let token = await fetch(), let expiry = expiry(of: token) else { return nil }
        cached = (token, expiry)
        UserDefaults.standard.set(token, forKey: defaultsKey)
        UserDefaults.standard.set(expiry, forKey: expiryKey)
        return token
    }

    private static func fetch() async -> String? {
        guard let html = await text(URL(string: "https://music.apple.com/us/browse")!),
              let path = html.split(separator: "\"").first(where: { $0.hasPrefix("/assets/index") && $0.hasSuffix(".js") }),
              let scriptURL = URL(string: "https://music.apple.com\(path)"),
              let script = await text(scriptURL) else { return nil }
        return firstToken(in: script)
    }

    static func firstToken(in script: String) -> String? {
        guard let range = script.range(of: #"eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}"#, options: .regularExpression) else {
            return nil
        }
        return String(script[range])
    }

    static func expiry(of token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1])
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let exp = (json["exp"] as? Double) ?? (json["exp"] as? Int).map(Double.init)
        guard let exp else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    private static func text(_ url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

enum AppleMusicCache {
    static func lyrics(songID: String, title: String) -> LyricDocument? {
        guard songID.allSatisfy(\.isNumber) else { return nil }
        for payload in payloads(matching: songID) {
            if let document = AppleLyricDocuments.document(in: payload, titleHint: title) {
                return document
            }
        }
        return nil
    }

    private static func payloads(matching songID: String) -> [Data] {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/com.apple.Music", isDirectory: true)
        let database = root.appendingPathComponent("Cache.db")
        guard FileManager.default.isReadableFile(atPath: database.path) else { return [] }
        let query = """
        SELECT d.isDataOnFS || char(9) || hex(d.receiver_data)
        FROM cfurl_cache_response r
        JOIN cfurl_cache_receiver_data d USING(entry_ID)
        WHERE r.request_key LIKE '%\(songID)%'
        ORDER BY r.time_stamp DESC
        LIMIT 12;
        """
        guard let output = sqlite(database: database, query: query) else { return [] }
        let cacheDirectory = root.appendingPathComponent("fsCachedData", isDirectory: true)
        return output.split(whereSeparator: \.isNewline).compactMap { row in
            let fields = row.split(separator: "\t", maxSplits: 1).map(String.init)
            guard fields.count == 2, let payload = Data(hexEncoded: fields[1]) else { return nil }
            if fields[0] == "1", let name = String(data: payload, encoding: .utf8) {
                let url = cacheDirectory.appendingPathComponent(name)
                return try? Data(contentsOf: url)
            }
            return payload
        }
    }

    private static func sqlite(database: URL, query: String) -> String? {
        let attempts: [[String]] = [
            ["-readonly", database.path, query],
            ["file:\(database.path)?mode=ro&immutable=1", query],
        ]
        for arguments in attempts {
            if let text = runSqlite(arguments), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private static func runSqlite(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

enum AppleLyricDocuments {
    static func document(in json: Any, titleHint: String?) -> LyricDocument? {
        guard let root = json as? [String: Any] ?? (json as? Data).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              let data = root["data"] as? [[String: Any]] else {
            if let data = json as? Data {
                return document(in: (try? JSONSerialization.jsonObject(with: data)) as Any, titleHint: titleHint)
            }
            return nil
        }
        for item in data {
            if let document = document(in: item, titleHint: titleHint) {
                return document
            }
        }
        return nil
    }

    private static func document(in item: [String: Any], titleHint: String?) -> LyricDocument? {
        let attributes = item["attributes"] as? [String: Any]
        if let name = attributes?["name"] as? String, let titleHint, !titlesMatch(name, titleHint) {
            return nil
        }
        if let attributes, let ttml = ttmlText(in: attributes) {
            let document = LyricsParser.parseTTML(ttml)
            if !document.lines.isEmpty { return document }
        }

        guard let relationships = item["relationships"] as? [String: Any] else { return nil }
        for key in ["syllable-lyrics", "lyrics"] {
            guard let relation = relationships[key] as? [String: Any],
                  let entries = relation["data"] as? [[String: Any]] else { continue }
            for entry in entries {
                guard let attributes = entry["attributes"] as? [String: Any],
                      let ttml = ttmlText(in: attributes) else { continue }
                let document = LyricsParser.parseTTML(ttml)
                if !document.lines.isEmpty { return document }
            }
        }
        return nil
    }

    private static func titlesMatch(_ name: String, _ title: String) -> Bool {
        let left = AppleCatalog.normalized(name)
        let right = AppleCatalog.normalized(title)
        return left == right || left.contains(right) || right.contains(left)
    }

    static func ttmlText(in attributes: [String: Any]) -> String? {
        for key in ["ttml", "ttmlLocalizations"] {
            if let value = attributes[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("<") { return trimmed }
                if let data = trimmed.data(using: .utf8),
                   let map = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                    return preferred(map)
                }
            } else if let map = attributes[key] as? [String: String] {
                return preferred(map)
            }
        }
        return nil
    }

    private static func preferred(_ map: [String: String]) -> String? {
        let preferred = Locale.preferredLanguages.map { $0.replacingOccurrences(of: "_", with: "-").lowercased() }
        let keys = map.keys.sorted()
        for language in preferred {
            if let exact = keys.first(where: { $0.replacingOccurrences(of: "_", with: "-").lowercased() == language }) {
                return map[exact]
            }
            let prefix = language.split(separator: "-").first.map(String.init) ?? language
            if let partial = keys.first(where: { $0.lowercased().hasPrefix(prefix) }) {
                return map[partial]
            }
        }
        return keys.first.flatMap { map[$0] }
    }
}

private extension Data {
    init?(hexEncoded value: String) {
        let hex = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.count.isMultiple(of: 2), !hex.isEmpty else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
