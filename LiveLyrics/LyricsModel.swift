import Foundation

struct LyricLine: Equatable, Identifiable {
    let id: Int
    let time: TimeInterval
    let text: String
}

struct LyricDocument: Equatable {
    var lines: [LyricLine]
    /// True when the lines have no timestamps and should be shown as static text.
    var isSynced: Bool

    func lineIndex(at time: TimeInterval) -> Int {
        guard isSynced, !lines.isEmpty else { return -1 }
        var low = 0
        var high = lines.count - 1
        var result = -1
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= time {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }
}

struct PlaybackClock: Equatable {
    var position: TimeInterval
    var capturedAt: Date
    var rate: Double

    func time(at date: Date, duration: TimeInterval?) -> TimeInterval {
        let elapsed = position + date.timeIntervalSince(capturedAt) * rate
        let clamped = max(0, elapsed)
        if let duration, duration > 0 {
            return min(clamped, duration)
        }
        return clamped
    }
}

/// Seconds added to lyric timestamps so lines can wait for (or lead) the audio.
/// Positive values show lyrics later; negative values show them earlier.
enum LyricDelay {
    static let none = 0.0
    static let step = 0.1
    static let minimum = -10.0
    static let maximum = 10.0
    static let presets: [Double] = [-2, -1, -0.5, 0, 0.5, 1, 2]

    static func clamp(_ value: Double) -> Double {
        let rounded = (value * 10).rounded() / 10
        return min(maximum, max(minimum, rounded))
    }

    /// Playback time to use when choosing the current lyric line.
    static func lyricTime(playback: TimeInterval, delay: TimeInterval) -> TimeInterval {
        playback - delay
    }

    static func label(for delay: Double) -> String {
        let value = clamp(delay)
        if abs(value) < 0.05 { return "None" }
        return String(format: "%+.1f s", value)
    }
}

enum LyricsParser {
    /// Parses LRC text. Empty lyric lines are dropped so the previous line stays current through instrumental gaps.
    static func parseSynced(_ raw: String) -> LyricDocument {
        var offset = 0.0
        var stamps: [(TimeInterval, String)] = []

        for rawLine in raw.split(whereSeparator: \.isNewline) {
            var rest = String(rawLine).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { continue }

            if rest.lowercased().hasPrefix("[offset:") {
                offset = parseOffset(rest) ?? offset
                continue
            }

            var times: [TimeInterval] = []
            while rest.hasPrefix("[") {
                guard let close = rest.firstIndex(of: "]") else { break }
                let tag = String(rest[rest.index(after: rest.startIndex)..<close])
                if let time = parseTimestamp(tag) {
                    times.append(time)
                    rest = String(rest[rest.index(after: close)...])
                    continue
                }
                // Metadata such as [ar:Name] or [ti:Title].
                if tag.contains(":") {
                    rest = String(rest[rest.index(after: close)...])
                    continue
                }
                break
            }

            let text = rest.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            for time in times {
                stamps.append((time + offset, text))
            }
        }

        stamps.sort { lhs, rhs in
            if lhs.0 == rhs.0 { return lhs.1 < rhs.1 }
            return lhs.0 < rhs.0
        }
        let lines = stamps.enumerated().map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
        return LyricDocument(lines: lines, isSynced: true)
    }

    /// Reads line start times from Apple Music TTML. Word spans stay inside their line.
    static func parseTTML(_ raw: String) -> LyricDocument {
        guard let data = raw.data(using: .utf8) else {
            return LyricDocument(lines: [], isSynced: true)
        }
        let delegate = TTMLLineParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        parser.parse()
        let lines = delegate.lines.enumerated().map { LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text) }
        return LyricDocument(lines: lines, isSynced: true)
    }

    static func parsePlain(_ raw: String) -> LyricDocument {
        let lines = raw
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { LyricLine(id: $0.offset, time: 0, text: $0.element) }
        return LyricDocument(lines: lines, isSynced: false)
    }

    private static func parseOffset(_ line: String) -> TimeInterval? {
        guard let open = line.firstIndex(of: ":"),
              let close = line.lastIndex(of: "]"),
              open < close else { return nil }
        let number = line[line.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
        guard let milliseconds = Double(number) else { return nil }
        return milliseconds / 1000
    }

    /// Accepts `mm:ss`, `mm:ss.xx`, `mm:ss.xxx`, and `mm:ss:xx`.
    static func parseTimestamp(_ tag: String) -> TimeInterval? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let minutes = Double(parts[0]), minutes >= 0 else { return nil }

        if parts.count == 3 {
            guard let seconds = Double(parts[1]),
                  let fraction = fraction(String(parts[2])) else { return nil }
            return minutes * 60 + seconds + fraction
        }

        let secondField = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard let seconds = Double(secondField[0]) else { return nil }
        var fractional = 0.0
        if secondField.count > 1 {
            guard let fraction = fraction(String(secondField[1])) else { return nil }
            fractional = fraction
        }
        return minutes * 60 + seconds + fractional
    }

    private static func fraction(_ digits: String) -> Double? {
        guard !digits.isEmpty, let value = Double(digits) else { return nil }
        return value / pow(10, Double(digits.count))
    }
}

private final class TTMLLineParser: NSObject, XMLParserDelegate {
    var lines: [(time: TimeInterval, text: String)] = []
    private var inBody = false
    private var lineStart: TimeInterval?
    private var lineText = ""
    private var collecting = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
        if name == "body" {
            inBody = true
            return
        }
        guard inBody, name == "p" else { return }
        collecting = true
        lineText = ""
        lineStart = Self.time(attributeDict["begin"])
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard collecting else { return }
        lineText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
        if name == "body" {
            inBody = false
            return
        }
        guard name == "p", collecting else { return }
        collecting = false
        let text = lineText
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let lineStart, !text.isEmpty {
            lines.append((lineStart, text))
        }
        lineText = ""
        lineStart = nil
    }

    private static func time(_ raw: String?) -> TimeInterval? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasSuffix("ms"), let milliseconds = Double(value.dropLast(2)) {
            return milliseconds / 1000
        }
        if value.hasSuffix("s"), let seconds = Double(value.dropLast()) {
            return seconds
        }
        let parts = value.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        return parts.reversed().enumerated().reduce(0) { partial, item in
            partial + item.element * pow(60, Double(item.offset))
        }
    }
}
