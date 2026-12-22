import AppKit
import SwiftUI
import WidgetKit

struct LyricsEntry: TimelineEntry {
    var date: Date
    var frame: WidgetFrame
    var lines: [String]
    var activeIndex: Int
    var textScale: Double
    var showsArtwork: Bool
}

struct LyricsProvider: TimelineProvider {
    func placeholder(in context: Context) -> LyricsEntry {
        entry(for: .idle, at: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (LyricsEntry) -> Void) {
        completion(entry(for: WidgetStore.load() ?? .idle, at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LyricsEntry>) -> Void) {
        let now = Date()
        let snapshot = WidgetStore.load() ?? .idle
        let prefs = WidgetStore.loadPreferences()
        let frames = snapshot.frames(startingAt: now)
        let lines = lyricLines(snapshot)
        let entries = frames.map {
            LyricsEntry(
                date: $0.date,
                frame: $0,
                lines: lines,
                activeIndex: $0.activeIndex,
                textScale: prefs.textScale,
                showsArtwork: prefs.showsArtwork
            )
        }
        let refresh = (frames.last?.date ?? now).addingTimeInterval(snapshot.rate > 0 ? 8 : 30)
        completion(Timeline(entries: entries, policy: .after(refresh)))
    }

    private func entry(for snapshot: WidgetSnapshot, at date: Date) -> LyricsEntry {
        let prefs = WidgetStore.loadPreferences()
        let frame = snapshot.frames(startingAt: date).first ?? snapshot.frame(at: date, position: 0)
        return LyricsEntry(
            date: frame.date,
            frame: frame,
            lines: lyricLines(snapshot),
            activeIndex: frame.activeIndex,
            textScale: prefs.textScale,
            showsArtwork: prefs.showsArtwork
        )
    }

    private func lyricLines(_ snapshot: WidgetSnapshot) -> [String] {
        snapshot.isSynced ? snapshot.lines.map(\.text) : []
    }
}

struct LiveLyricsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: LyricsEntry

    var body: some View {
        switch family {
        case .systemSmall:
            small
        case .systemLarge, .systemExtraLarge:
            large
        default:
            medium
        }
    }

    private var textScale: CGFloat {
        CGFloat(entry.textScale)
    }

    private var lyricScale: Double {
        entry.textScale * (family == .systemSmall ? 0.9 : 1)
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            songTitle(size: 13 / 1.5 * textScale)
            lyrics
                .frame(maxHeight: .infinity, alignment: .topLeading)
            Text(entry.frame.timeLabel)
                .font(.system(size: 11 * textScale, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var showsArtwork: Bool {
        entry.showsArtwork
    }

    private var medium: some View {
        HStack(alignment: .top, spacing: 12) {
            if showsArtwork {
                artwork(side: 64)
            }
            VStack(alignment: .leading, spacing: 6) {
                songHeader(title: 15 / 1.5 * textScale, album: 12 / 1.5 * textScale)
                lyrics
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                if showsArtwork {
                    artwork(side: 54)
                }
                songHeader(title: 16 / 1.5 * textScale, album: 12 / 1.5 * textScale)
                Text(entry.frame.timeLabel)
                    .font(.system(size: 12 * textScale, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            lyrics
                .frame(maxHeight: .infinity, alignment: .topLeading)
            progress
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func songTitle(size: CGFloat) -> some View {
        Text(entry.frame.title)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func songHeader(title: CGFloat, album: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(entry.frame.title)
                .font(.system(size: title, weight: .semibold, design: .rounded))
                .lineLimit(1)
            Text(entry.frame.subtitle)
                .font(.system(size: album, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var lyrics: some View {
        if entry.lines.isEmpty {
            Text(entry.frame.current)
                .font(.system(size: 22 * textScale, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollingLyrics(
                lines: entry.lines,
                focus: Double(entry.activeIndex),
                textScale: lyricScale,
                anchor: family == .systemSmall ? 0.02 : 0.08,
                animates: true
            )
            .contentTransition(.identity)
            .animation(.smooth(duration: 0.48, extraBounce: 0), value: entry.activeIndex)
        }
    }

    private func artwork(side: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.08))
            if let data = entry.frame.artworkJPEG, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.34, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var progress: some View {
        Capsule()
            .fill(Color.primary.opacity(0.12))
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(Color.primary.opacity(0.8))
                        .frame(width: max(4, geo.size.width * entry.frame.progress))
                }
            }
            .frame(height: 4)
    }
}

struct LiveLyricsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetStore.kind, provider: LyricsProvider()) { entry in
            LiveLyricsWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    entry.frame.artworkBackground?.color ?? Color(nsColor: .windowBackgroundColor)
                }
        }
        .configurationDisplayName("Live Lyrics")
        .description("Shows the Apple Music song that's playing and the lyric line you're on.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}
