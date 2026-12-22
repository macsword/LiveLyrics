import AppKit
import SwiftUI

struct WidgetView: View {
    @ObservedObject var model: AppModel
    @State private var hovering = false
    @State private var resizeStart: NSRect?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: false)) { timeline in
            let time = model.clock.time(at: timeline.date, duration: model.nowPlaying?.duration)
            panel(at: time, now: timeline.date)
        }
        .onHover { hovering = $0 }
    }

    private func panel(at time: TimeInterval, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            lyrics(at: time, now: now)
            progress(at: time)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background)
        .overlay(alignment: .bottomTrailing) { resizeGrip }
        .contextMenu {
            Button(model.panelVisible ? "Hide Widget" : "Show Widget") {
                PanelController.shared.toggle()
            }
            Button("Restore Size") {
                PanelController.shared.restoreDefaultSize()
            }
            Button("Lyrics Earlier") { model.nudgeLyricDelay(-LyricDelay.step) }
            Button("Lyrics Later") { model.nudgeLyricDelay(LyricDelay.step) }
            if abs(model.lyricDelay) >= 0.05 {
                Button("Reset Lyric Delay") { model.lyricDelay = LyricDelay.none }
            }
            Button("Quit Live Lyrics") { NSApp.terminate(nil) }
        }
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay {
                if let palette = model.artworkPalette {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(palette.color)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
            )
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            if model.showsArtwork {
                artwork
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.nowPlaying?.title ?? (model.permissionDenied ? "Automation is off" : "Nothing playing"))
                    .font(.system(size: 16 / 1.5 * model.textScale, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12.5 / 1.5 * model.textScale, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            if hovering, model.nowPlaying != nil {
                transport
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.15), value: hovering)
    }

    private var subtitle: String {
        if model.permissionDenied { return "Allow Live Lyrics to control Music" }
        guard let song = model.nowPlaying else { return "Apple Music" }
        if song.album.isEmpty { return song.artist.isEmpty ? "Apple Music" : song.artist }
        if song.artist.isEmpty { return song.album }
        return "\(song.artist) · \(song.album)"
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.08))
            if let artwork = model.artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: model.nowPlaying == nil ? "music.note" : "music.note.list")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 58, height: 58)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
        )
    }

    private var transport: some View {
        HStack(spacing: 8) {
            transportButton("backward.fill", action: model.previous)
            transportButton(model.nowPlaying?.isPlaying == true ? "pause.fill" : "play.fill", action: model.playPause)
            transportButton("forward.fill", action: model.next)
        }
    }

    private func transportButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 26)
                .background(.thinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func lyrics(at time: TimeInterval, now: Date) -> some View {
        switch model.lyricsState {
        case .idle:
            message(model.permissionDenied ? "Turn on Automation for Music, then click the menu bar icon." : "Play a song in Apple Music.")
        case .loading:
            message("Finding lyrics…")
        case .missing:
            message("No lyrics found for this song.")
        case .failed(let text):
            VStack(alignment: .leading, spacing: 6) {
                message(text)
                Button("Try Again", action: model.retryLyrics)
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        case .loaded(let document, let instrumental):
            if instrumental && document.lines.isEmpty {
                message("Instrumental")
            } else if document.isSynced {
                syncedLyrics(document, at: LyricDelay.lyricTime(playback: time, delay: model.lyricDelay), now: now)
            } else {
                plainLyrics(document)
            }
        }
    }

    private func syncedLyrics(_ document: LyricDocument, at time: TimeInterval, now: Date) -> some View {
        AnimatedScrollingLyrics(
            lines: document.lines.map(\.text),
            activeIndex: document.lineIndex(at: time),
            textScale: model.textScale,
            date: now,
            anchor: 0.12
        )
        .id(model.nowPlaying?.identity ?? "")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func plainLyrics(_ document: LyricDocument) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("Not time-synced")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.tertiary)
                ForEach(document.lines) { line in
                    Text(line.text)
                        .font(.system(size: 14 * model.textScale, weight: .medium, design: .rounded))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14 * model.textScale, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func progress(at time: TimeInterval) -> some View {
        let duration = model.nowPlaying?.duration ?? 0
        let fraction = duration > 0 ? min(1, max(0, time / duration)) : 0
        return HStack(spacing: 8) {
            Capsule()
                .fill(Color.primary.opacity(0.12))
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule()
                            .fill(Color.primary.opacity(model.nowPlaying == nil ? 0 : 0.85))
                            .frame(width: max(4, geo.size.width * fraction))
                    }
                }
                .frame(height: 4)
            Text(Self.timestamp(time))
                .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
        .opacity(model.nowPlaying == nil ? 0.35 : 1)
    }

    private var resizeGrip: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.tertiary)
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .gesture(resizeGesture)
            .padding(4)
            .help("Drag to resize")
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                guard let window = PanelController.shared.window else { return }
                if resizeStart == nil { resizeStart = window.frame }
                guard let start = resizeStart else { return }
                var frame = start
                frame.size.width = min(window.maxSize.width, max(window.minSize.width, start.width + value.translation.width))
                frame.size.height = min(window.maxSize.height, max(window.minSize.height, start.height - value.translation.height))
                frame.origin.y = start.maxY - frame.height
                window.setFrame(frame, display: true)
            }
            .onEnded { _ in
                resizeStart = nil
            }
    }

    private static func timestamp(_ time: TimeInterval) -> String {
        let total = max(0, Int(time.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}


