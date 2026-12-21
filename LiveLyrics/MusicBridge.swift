import AppKit
import ApplicationServices
import ScriptingBridge

// Music's scripting dictionary uses four-character codes, not 0...4.
@objc enum MusicPlayerState: AEKeyword {
    case stopped = 0x6B50_5353 // kPSS
    case playing = 0x6B50_5350 // kPSP
    case paused = 0x6B50_5370 // kPSp
    case fastForwarding = 0x6B50_5346 // kPSF
    case rewinding = 0x6B50_5352 // kPSR
}

@objc protocol MusicTrack {
    @objc optional var name: String { get }
    @objc optional var artist: String { get }
    @objc optional var album: String { get }
    @objc optional var duration: Double { get }
    @objc optional var artworks: SBElementArray { get }
}

@objc protocol MusicApplication {
    @objc optional var playerPosition: Double { get }
    @objc optional var playerState: MusicPlayerState { get }
    @objc optional var currentTrack: MusicTrack { get }
    @objc optional func playpause()
    @objc optional func nextTrack()
    @objc optional func backTrack()
}

extension SBApplication: MusicApplication {}

struct NowPlaying: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var position: TimeInterval
    var isPlaying: Bool

    var query: LyricsQuery {
        LyricsQuery(title: title, artist: artist, album: album, duration: duration)
    }

    var identity: String { query.cacheKey }
}

enum MusicAutomation {
    static let bundleIdentifier = "com.apple.Music"

    static var isRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleIdentifier }
    }

    /// Prompts for Automation access when it has not been decided yet.
    static func ensurePermission() -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
        return status == noErr
    }

    static func snapshot() -> NowPlaying? {
        guard isRunning else { return nil }
        guard let application = SBApplication(bundleIdentifier: bundleIdentifier) else { return nil }
        let music = application as MusicApplication
        guard let state = music.playerState, state != .stopped else { return nil }
        guard let track = music.currentTrack, let title = track.name, !title.isEmpty else { return nil }
        return NowPlaying(
            title: title,
            artist: track.artist ?? "",
            album: track.album ?? "",
            duration: track.duration ?? 0,
            position: music.playerPosition ?? 0,
            isPlaying: state == .playing
        )
    }

    static func artwork() -> NSImage? {
        guard isRunning, let application = SBApplication(bundleIdentifier: bundleIdentifier) else { return nil }
        let music = application as MusicApplication
        guard let track = music.currentTrack, let artworks = track.artworks, artworks.count > 0 else { return nil }
        let artwork = artworks.object(at: 0) as AnyObject
        guard let value = artwork.value(forKey: "data") else { return nil }
        let data: Data?
        if let descriptor = value as? NSAppleEventDescriptor {
            data = descriptor.data
        } else if let raw = value as? Data {
            data = raw
        } else if let raw = value as? NSData {
            data = raw as Data
        } else {
            data = nil
        }
        guard let data, let image = NSImage(data: data) else { return nil }
        return thumbnail(image, side: 160)
    }

    static func playPause() { send { $0.playpause?() } }
    static func next() { send { $0.nextTrack?() } }
    static func previous() { send { $0.backTrack?() } }

    private static func send(_ command: (MusicApplication) -> Void) {
        guard isRunning, let application = SBApplication(bundleIdentifier: bundleIdentifier) else {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Music.app"))
            return
        }
        command(application as MusicApplication)
    }

    private static func thumbnail(_ image: NSImage, side: CGFloat) -> NSImage {
        let source = image.size
        guard source.width > 0, source.height > 0 else { return image }
        let scale = max(side / source.width, side / source.height)
        let draw = NSSize(width: source.width * scale, height: source.height * scale)
        let origin = NSPoint(x: (side - draw.width) / 2, y: (side - draw.height) / 2)
        let result = NSImage(size: NSSize(width: side, height: side))
        result.lockFocus()
        image.draw(in: NSRect(origin: origin, size: draw), from: .zero, operation: .copy, fraction: 1)
        result.unlockFocus()
        return result
    }
}
