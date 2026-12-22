import Foundation
import SwiftUI

struct WidgetLyricLine: Codable, Equatable {
    var time: TimeInterval
    var text: String
}

struct ArtworkPalette: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double

    var color: Color {
        Color(red: red, green: green, blue: blue)
    }

    var luminance: Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    var prefersDark: Bool {
        luminance < 0.55
    }
}

/// Snapshot the menu bar app writes for the desktop widget.
struct WidgetSnapshot: Codable, Equatable {
    var title: String
    var subtitle: String
    var artworkJPEG: Data?
    var artworkBackground: ArtworkPalette? = nil
    var lines: [WidgetLyricLine]
    var isSynced: Bool
    var note: String?
    var position: TimeInterval
    var capturedAt: Date
    var rate: Double
    var duration: TimeInterval

    static let idle = WidgetSnapshot(
        title: "Nothing playing",
        subtitle: "Apple Music",
        artworkJPEG: nil,
        artworkBackground: nil,
        lines: [],
        isSynced: false,
        note: "Play a song in Apple Music",
        position: 0,
        capturedAt: Date(),
        rate: 0,
        duration: 0
    )

    var clock: PlaybackClock {
        PlaybackClock(position: position, capturedAt: capturedAt, rate: rate)
    }

    /// One frame per lyric line so the widget can advance without being reloaded every second.
    func frames(startingAt now: Date, limit: Int = 40) -> [WidgetFrame] {
        let current = min(max(0, clock.time(at: now, duration: duration > 0 ? duration : nil)), duration > 0 ? duration : .greatestFiniteMagnitude)
        let nowFrame = frame(at: now, position: current)
        guard isSynced, rate > 0, !lines.isEmpty else { return [nowFrame] }

        let upcoming = lines.filter { $0.time > current + 0.05 }.prefix(max(0, limit - 1))
        return [nowFrame] + upcoming.map { line in
            let delay = (line.time - current) / rate
            return frame(at: now.addingTimeInterval(delay), position: line.time)
        }
    }

    func frame(at date: Date, position: TimeInterval) -> WidgetFrame {
        let index = syncedIndex(at: position)
        let previous = index > 0 ? lines[index - 1].text : ""
        let current: String
        let next: String
        if index >= 0 {
            current = lines[index].text
            next = index + 1 < lines.count ? lines[index + 1].text : ""
        } else if let first = lines.first, isSynced {
            current = first.text
            next = lines.count > 1 ? lines[1].text : ""
        } else if let note, lines.isEmpty {
            current = note
            next = ""
        } else {
            current = lines.first?.text ?? (note ?? " ")
            next = lines.count > 1 ? lines[1].text : ""
        }
        let fraction = duration > 0 ? min(1, max(0, position / duration)) : 0
        return WidgetFrame(
            date: date,
            title: title,
            subtitle: subtitle,
            previous: previous,
            current: current,
            next: next,
            artworkJPEG: artworkJPEG,
            artworkBackground: artworkBackground,
            progress: fraction,
            timeLabel: Self.timestamp(position),
            showsLyrics: isSynced && index >= 0,
            activeIndex: index
        )
    }

    private func syncedIndex(at time: TimeInterval) -> Int {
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

    private static func timestamp(_ time: TimeInterval) -> String {
        let total = max(0, Int(time.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

enum LyricTextScale {
    static let small = 0.85
    static let medium = 1.0
    static let large = 1.4
}

struct WidgetPreferences: Codable, Equatable {
    var showsArtwork: Bool
    var textScale: Double

    static let shown = WidgetPreferences(showsArtwork: true, textScale: LyricTextScale.medium)

    enum CodingKeys: String, CodingKey {
        case showsArtwork
        case textScale
    }

    init(showsArtwork: Bool, textScale: Double = LyricTextScale.medium) {
        self.showsArtwork = showsArtwork
        self.textScale = textScale
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showsArtwork = try container.decode(Bool.self, forKey: .showsArtwork)
        textScale = try container.decodeIfPresent(Double.self, forKey: .textScale) ?? LyricTextScale.medium
    }
}

struct WidgetFrame: Equatable {
    var date: Date
    var title: String
    var subtitle: String
    var previous: String
    var current: String
    var next: String
    var artworkJPEG: Data?
    var artworkBackground: ArtworkPalette?
    var progress: Double
    var timeLabel: String
    var showsLyrics: Bool
    var activeIndex: Int
}

enum WidgetStore {
    static let kind = "LiveLyricsWidget"
    static let groupID = "group.com.macsword.livelyrics"
    static let fileName = "widget-snapshot.json"
    static let preferencesFileName = "widget-preferences.json"

    static func load() -> WidgetSnapshot? {
        for url in candidateURLs() {
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) else { continue }
            return snapshot
        }
        return nil
    }

    static func save(_ snapshot: WidgetSnapshot) {
        write(try? JSONEncoder().encode(snapshot), named: fileName)
    }

    static func loadPreferences() -> WidgetPreferences {
        for url in candidateURLs(named: preferencesFileName) {
            guard let data = try? Data(contentsOf: url),
                  let preferences = try? JSONDecoder().decode(WidgetPreferences.self, from: data) else { continue }
            return preferences
        }
        return .shown
    }

    static func savePreferences(_ preferences: WidgetPreferences) {
        write(try? JSONEncoder().encode(preferences), named: preferencesFileName)
    }

    private static func write(_ data: Data?, named name: String) {
        guard let data else { return }
        for url in candidateURLs(named: name) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Every place the app or the widget might be allowed to see the snapshot.
    static func candidateURLs(named name: String = fileName) -> [URL] {
        var urls: [URL] = []
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
            urls.append(container.appendingPathComponent(name))
        }
        let home = realHome()
        let groupNames = [
            groupID,
            "6YX85GB84K.\(groupID)",
        ]
        for group in groupNames {
            urls.append(home.appendingPathComponent("Library/Group Containers/\(group)/\(name)"))
        }
        urls.append(supportDirectory().appendingPathComponent(name))
        var seen = Set<String>()
        return urls.filter { seen.insert($0.path).inserted }
    }

    /// Sandboxed widgets see a fake home. The password database still has the real one,
    /// which the file-access exception allows the widget to read.
    private static func realHome() -> URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    private static func supportDirectory() -> URL {
        realHome().appendingPathComponent("Library/Application Support/LiveLyrics", isDirectory: true)
    }
}
