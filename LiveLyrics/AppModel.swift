import AppKit
import SwiftUI
import WidgetKit

@MainActor
final class AppModel: ObservableObject {
    @Published var nowPlaying: NowPlaying?
    @Published var clock = PlaybackClock(position: 0, capturedAt: Date(), rate: 0)
    @Published var artwork: NSImage?
    @Published var artworkPalette: ArtworkPalette?
    @Published var lyricsState: LyricsLoadState = .idle
    @Published var permissionDenied = false
    @Published var panelVisible: Bool {
        didSet { UserDefaults.standard.set(panelVisible, forKey: Keys.visible) }
    }
    @Published var textScale: Double {
        didSet {
            UserDefaults.standard.set(textScale, forKey: Keys.scale)
            persistWidgetPreferences()
        }
    }
    @Published var allSpaces: Bool {
        didSet {
            UserDefaults.standard.set(allSpaces, forKey: Keys.spaces)
            PanelController.shared.updateCollectionBehavior(allSpaces: allSpaces)
        }
    }
    @Published var showsArtwork: Bool {
        didSet {
            UserDefaults.standard.set(showsArtwork, forKey: Keys.artwork)
            persistWidgetPreferences()
        }
    }
    @Published var openWithMusic: Bool {
        didSet {
            UserDefaults.standard.set(openWithMusic, forKey: Keys.openWithMusic)
            OpenWithMusic.setEnabled(openWithMusic)
        }
    }
    @Published var lyricDelay: Double {
        didSet {
            let clamped = LyricDelay.clamp(lyricDelay)
            if lyricDelay != clamped {
                lyricDelay = clamped
                return
            }
            UserDefaults.standard.set(lyricDelay, forKey: Keys.lyricDelay)
            publishWidget(force: true)
        }
    }

    private let client = LyricsClient()
    private var timer: Timer?
    private var loadTask: Task<Void, Never>?
    private var loadedIdentity: String?
    private var lastWidgetKey = ""
    private var lastWidgetWrite = Date.distantPast
    private var lastPublishedPosition = 0.0
    private var lastPublishedAt = Date.distantPast
    private var lastPublishedRate = 0.0

    private enum Keys {
        static let visible = "panelVisible"
        static let scale = "textScale"
        static let spaces = "allSpaces"
        static let artwork = "showsArtwork"
        static let openWithMusic = "openWithMusic"
        static let lyricDelay = "lyricDelay"
    }

    init() {
        let defaults = UserDefaults.standard
        panelVisible = defaults.object(forKey: Keys.visible) as? Bool ?? true
        textScale = Self.nearestTextScale(defaults.object(forKey: Keys.scale) as? Double ?? LyricTextScale.medium)
        allSpaces = defaults.object(forKey: Keys.spaces) as? Bool ?? true
        showsArtwork = defaults.object(forKey: Keys.artwork) as? Bool ?? true
        openWithMusic = defaults.object(forKey: Keys.openWithMusic) as? Bool ?? false
        lyricDelay = LyricDelay.clamp(defaults.object(forKey: Keys.lyricDelay) as? Double ?? LyricDelay.none)
    }

    func nudgeLyricDelay(_ delta: Double) {
        lyricDelay = LyricDelay.clamp(lyricDelay + delta)
    }

    func start() {
        persistWidgetPreferences()
        OpenWithMusic.setEnabled(openWithMusic)
        permissionDenied = !MusicAutomation.ensurePermission()
        poll()
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.poll()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func poll() {
        guard !permissionDenied else { return }
        guard let snapshot = MusicAutomation.snapshot() else {
            if nowPlaying != nil {
                nowPlaying = nil
                artwork = nil
                artworkPalette = nil
                lyricsState = .idle
                clock.rate = 0
                loadedIdentity = nil
            }
            publishWidget()
            return
        }

        let changed = snapshot.identity != nowPlaying?.identity
        nowPlaying = snapshot
        clock = PlaybackClock(
            position: snapshot.position,
            capturedAt: Date(),
            rate: snapshot.isPlaying ? 1 : 0
        )
        if changed {
            artwork = nil
            artworkPalette = nil
            lyricsState = .loading
            loadedIdentity = snapshot.identity
            loadSong(snapshot)
        }
        publishWidget()
    }

    func playPause() {
        MusicAutomation.playPause()
        scheduleSoon()
    }

    func next() {
        MusicAutomation.next()
        scheduleSoon()
    }

    func previous() {
        MusicAutomation.previous()
        scheduleSoon()
    }

    func retryLyrics() {
        guard let snapshot = nowPlaying else { return }
        loadedIdentity = nil
        lyricsState = .loading
        loadSong(snapshot)
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    private func persistWidgetPreferences() {
        WidgetStore.savePreferences(WidgetPreferences(showsArtwork: showsArtwork, textScale: textScale))
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.kind)
    }

    private static func nearestTextScale(_ value: Double) -> Double {
        let sizes = [LyricTextScale.small, LyricTextScale.medium, LyricTextScale.large]
        return sizes.min(by: { abs($0 - value) < abs($1 - value) }) ?? LyricTextScale.medium
    }

    private func scheduleSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.poll()
        }
    }

    private func loadSong(_ snapshot: NowPlaying) {
        loadTask?.cancel()
        let identity = snapshot.identity
        let query = snapshot.query
        loadTask = Task { [weak self] in
            let localArtwork = await MainActor.run { MusicAutomation.artwork() }
            let catalog = await AppleCatalog.lookup(query)
            var state = LyricsLoadState.missing
            if let document = catalog?.document {
                state = .loaded(document, instrumental: false)
            } else if let self {
                state = await self.client.load(query: query)
            }

            var downloaded: NSImage?
            if localArtwork == nil, let url = catalog?.artworkURL, let data = await AppleCatalog.imageData(from: url) {
                downloaded = NSImage(data: data)
            }
            let image = localArtwork ?? downloaded
            let palette = image.flatMap(ArtworkColor.palette(from:))
                ?? catalog?.backgroundHex.flatMap(ArtworkColor.palette(hex:))

            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.nowPlaying?.identity == identity else { return }
                self.artwork = image
                self.lyricsState = state
                self.artworkPalette = palette
                self.loadedIdentity = identity
                self.publishWidget(force: true)
            }
        }
    }

    private func publishWidget(force: Bool = false) {
        let snapshot = widgetSnapshot()
        let key = widgetKey(for: snapshot)
        let seeked = abs(snapshot.position - expectedPosition(at: Date())) > 2.5
        let stale = Date().timeIntervalSince(lastWidgetWrite) > 5
        guard force || key != lastWidgetKey || stale || seeked else { return }
        WidgetStore.save(snapshot)
        lastWidgetWrite = Date()
        if force || key != lastWidgetKey || seeked {
            lastWidgetKey = key
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.kind)
        }
        lastPublishedPosition = snapshot.position
        lastPublishedAt = snapshot.capturedAt
        lastPublishedRate = snapshot.rate
    }

    private func expectedPosition(at date: Date) -> TimeInterval {
        lastPublishedPosition + date.timeIntervalSince(lastPublishedAt) * lastPublishedRate
    }

    private func widgetSnapshot() -> WidgetSnapshot {
        guard let song = nowPlaying else {
            var idle = WidgetSnapshot.idle
            idle.capturedAt = Date()
            if permissionDenied {
                idle.title = "Automation is off"
                idle.note = "Allow Live Lyrics to control Music"
            }
            return idle
        }

        var lines: [WidgetLyricLine] = []
        var isSynced = false
        var note: String?
        switch lyricsState {
        case .idle:
            note = "Play a song in Apple Music"
        case .loading:
            note = "Finding lyrics…"
        case .missing:
            note = "No lyrics found for this song."
        case .failed(let message):
            note = message
        case .loaded(let document, let instrumental):
            if instrumental && document.lines.isEmpty {
                note = "Instrumental"
            } else {
                lines = document.lines.map {
                    WidgetLyricLine(time: $0.time + lyricDelay, text: $0.text)
                }
                isSynced = document.isSynced
                if !document.isSynced { note = "Not time-synced" }
            }
        }

        let subtitle: String
        if song.artist.isEmpty {
            subtitle = song.album.isEmpty ? "Apple Music" : song.album
        } else if song.album.isEmpty {
            subtitle = song.artist
        } else {
            subtitle = "\(song.artist) · \(song.album)"
        }

        return WidgetSnapshot(
            title: song.title,
            subtitle: subtitle,
            artworkJPEG: artwork.flatMap(Self.jpegData),
            artworkBackground: artworkPalette,
            lines: lines,
            isSynced: isSynced,
            note: note,
            position: song.position,
            capturedAt: clock.capturedAt,
            rate: clock.rate,
            duration: song.duration
        )
    }

    private func widgetKey(for snapshot: WidgetSnapshot) -> String {
        let lineCount = snapshot.lines.count
        let first = snapshot.lines.first?.time ?? -1
        return [
            snapshot.title,
            snapshot.subtitle,
            snapshot.rate > 0 ? "play" : "pause",
            snapshot.isSynced ? "sync" : "plain",
            String(lineCount),
            String(format: "%.1f", first),
            String(format: "%.2f", lyricDelay),
            snapshot.note ?? "",
            snapshot.artworkBackground.map { String(format: "%.2f,%.2f,%.2f", $0.red, $0.green, $0.blue) } ?? "",
        ].joined(separator: "|")
    }

    private static func jpegData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72])
    }
}
