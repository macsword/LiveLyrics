import AppKit
import XCTest

final class LyricsTests: XCTestCase {
    func testParsesBasicLRCAndPicksTheCurrentLine() {
        let raw = """
        [ar:Example]
        [ti:Song]
        [00:10.00] First line
        [00:15.50] Second line
        [01:02.00] Third line
        """
        let document = LyricsParser.parseSynced(raw)
        XCTAssertEqual(document.lines.map(\.text), ["First line", "Second line", "Third line"])
        XCTAssertEqual(document.lines[0].time, 10, accuracy: 0.001)
        XCTAssertEqual(document.lines[1].time, 15.5, accuracy: 0.001)
        XCTAssertEqual(document.lines[2].time, 62, accuracy: 0.001)
        XCTAssertEqual(document.lineIndex(at: 0), -1)
        XCTAssertEqual(document.lineIndex(at: 10), 0)
        XCTAssertEqual(document.lineIndex(at: 15.49), 0)
        XCTAssertEqual(document.lineIndex(at: 15.5), 1)
        XCTAssertEqual(document.lineIndex(at: 90), 2)
    }

    func testRepeatedTimestampsAndOffsetAndBlankGaps() {
        let raw = """
        [offset: +500]
        [00:01.00][00:05.00] Chorus
        [00:03.00]
        [00:08.250] After
        """
        let document = LyricsParser.parseSynced(raw)
        XCTAssertEqual(document.lines.map(\.text), ["Chorus", "Chorus", "After"])
        XCTAssertEqual(document.lines.map(\.time), [1.5, 5.5, 8.75])
    }

    func testColonFractionAndPlainLyrics() {
        XCTAssertEqual(LyricsParser.parseTimestamp("01:02:50"), 62.5)
        let plain = LyricsParser.parsePlain("One\n\nTwo\n")
        XCTAssertFalse(plain.isSynced)
        XCTAssertEqual(plain.lines.map(\.text), ["One", "Two"])
        XCTAssertEqual(plain.lineIndex(at: 10), -1)
    }

    func testGlobalDelayShiftsTheActiveLyricLine() {
        let document = LyricsParser.parseSynced("""
        [00:10.00] First line
        [00:15.00] Second line
        """)
        XCTAssertEqual(document.lineIndex(at: 15), 1)
        XCTAssertEqual(document.lineIndex(at: LyricDelay.lyricTime(playback: 15, delay: 0.5)), 0)
        XCTAssertEqual(document.lineIndex(at: LyricDelay.lyricTime(playback: 10.4, delay: 0.5)), -1)
        XCTAssertEqual(document.lineIndex(at: LyricDelay.lyricTime(playback: 14.6, delay: -0.5)), 1)

        XCTAssertEqual(LyricDelay.clamp(0.14), 0.1, accuracy: 0.001)
        XCTAssertEqual(LyricDelay.clamp(12), LyricDelay.maximum)
        XCTAssertEqual(LyricDelay.clamp(-12), LyricDelay.minimum)
        XCTAssertEqual(LyricDelay.label(for: 0), "None")
        XCTAssertEqual(LyricDelay.label(for: 0.5), "+0.5 s")
        XCTAssertEqual(LyricDelay.label(for: -1), "-1.0 s")
    }

    func testWidgetTimelineHonorsBakedInLyricDelay() {
        let start = Date(timeIntervalSince1970: 10_000)
        let delay = 1.0
        let snapshot = WidgetSnapshot(
            title: "Song",
            subtitle: "Artist",
            artworkJPEG: nil,
            lines: [
                WidgetLyricLine(time: 5 + delay, text: "First"),
                WidgetLyricLine(time: 12 + delay, text: "Second"),
                WidgetLyricLine(time: 20 + delay, text: "Third"),
            ],
            isSynced: true,
            note: nil,
            position: 6,
            capturedAt: start,
            rate: 1,
            duration: 30
        )
        let frames = snapshot.frames(startingAt: start)
        XCTAssertEqual(frames.map(\.current), ["First", "Second", "Third"])
        XCTAssertEqual(frames[1].date.timeIntervalSince(start), 7, accuracy: 0.01)
        XCTAssertEqual(frames[2].date.timeIntervalSince(start), 15, accuracy: 0.01)
    }

    func testClockHoldsWhilePausedAndAdvancesWhilePlaying() {
        let start = Date(timeIntervalSince1970: 1_000)
        let playing = PlaybackClock(position: 12, capturedAt: start, rate: 1)
        XCTAssertEqual(playing.time(at: start.addingTimeInterval(2.5), duration: 100), 14.5, accuracy: 0.001)
        let paused = PlaybackClock(position: 12, capturedAt: start, rate: 0)
        XCTAssertEqual(paused.time(at: start.addingTimeInterval(5), duration: 100), 12, accuracy: 0.001)
        XCTAssertEqual(playing.time(at: start.addingTimeInterval(50), duration: 20), 20, accuracy: 0.001)
    }

    func testTTMLLinesKeepTheirStartTimes() {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="1.25s" end="3s">Hello there</p>
        <p begin="00:00:05.500" end="00:00:08.000"><span begin="5.5s">Second</span> line</p>
        </div></body></tt>
        """
        let document = LyricsParser.parseTTML(ttml)
        XCTAssertTrue(document.isSynced)
        XCTAssertEqual(document.lines.map(\.text), ["Hello there", "Second line"])
        XCTAssertEqual(document.lines.map(\.time), [1.25, 5.5])
        XCTAssertEqual(document.lineIndex(at: 4), 0)
        XCTAssertEqual(document.lineIndex(at: 5.5), 1)
    }

    func testCatalogJSONFindsTimedLyricsAndArtwork() {
        let json: [String: Any] = [
            "data": [[
                "id": "99",
                "attributes": [
                    "name": "Silver Bullet",
                    "artistName": "DIAMANTE",
                    "artwork": ["url": "https://example.com/{w}x{h}bb.jpg"],
                ],
                "relationships": [
                    "syllable-lyrics": [
                        "data": [[
                            "attributes": [
                                "ttml": "<tt><body><p begin=\"2s\">Live line</p></body></tt>",
                            ],
                        ]],
                    ],
                ],
            ]],
        ]
        let document = AppleLyricDocuments.document(in: json, titleHint: "Silver Bullet")
        XCTAssertEqual(document?.lines.map(\.text), ["Live line"])
        XCTAssertEqual(document?.lines.first?.time, 2)
        let artwork = AppleCatalog.artworkURL(from: ["artwork": ["url": "https://example.com/{w}x{h}bb.jpg"]])
        XCTAssertEqual(artwork?.absoluteString, "https://example.com/320x320bb.jpg")
        XCTAssertEqual(
            AppleCatalog.artworkBackgroundHex(from: ["artwork": ["url": "https://example.com/{w}x{h}bb.jpg", "bgColor": "1A3344"]]),
            "1A3344"
        )
    }

    func testArtworkPaletteParsesHexAndDarkensABrightSample() {
        let hex = ArtworkColor.parseHex("#336699")
        XCTAssertEqual(hex?.red ?? 0, 0x33 / 255, accuracy: 0.001)
        XCTAssertEqual(hex?.green ?? 0, 0x66 / 255, accuracy: 0.001)
        XCTAssertEqual(hex?.blue ?? 0, 0x99 / 255, accuracy: 0.001)
        XCTAssertNil(ArtworkColor.parseHex("xyz"))

        let navy = ArtworkColor.palette(hex: "1A3344")
        XCTAssertNotNil(navy)
        XCTAssertGreaterThan(navy!.blue, navy!.red)
        XCTAssertGreaterThan(navy!.luminance, 0.08)

        let magenta = ArtworkColor.palette(hex: "C026D3")
        XCTAssertGreaterThan(magenta!.red, magenta!.green)
        XCTAssertGreaterThan(magenta!.blue, magenta!.green)
        XCTAssertGreaterThan(magenta!.luminance, 0.08)

        let sampled = ArtworkColor.palette(from: solidImage(red: 1, green: 0, blue: 0.4))
        XCTAssertNotNil(sampled)
        XCTAssertGreaterThan(sampled!.red, sampled!.green)
        XCTAssertGreaterThan(sampled!.red, sampled!.blue)
    }

    func testWidgetSnapshotKeepsArtworkBackgroundOnFrames() {
        let start = Date(timeIntervalSince1970: 10_000)
        let palette = ArtworkPalette(red: 0.1, green: 0.2, blue: 0.3)
        let snapshot = WidgetSnapshot(
            title: "Song",
            subtitle: "Artist",
            artworkJPEG: nil,
            artworkBackground: palette,
            lines: [WidgetLyricLine(time: 0, text: "Hello")],
            isSynced: true,
            note: nil,
            position: 0,
            capturedAt: start,
            rate: 0,
            duration: 10
        )
        XCTAssertEqual(snapshot.frames(startingAt: start).first?.artworkBackground, palette)

        let data = Data(#"{"title":"Song","subtitle":"Artist","lines":[],"isSynced":false,"position":0,"capturedAt":0,"rate":0,"duration":0}"#.utf8)
        let decoded = try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
        XCTAssertNil(decoded?.artworkBackground)
    }

    private func solidImage(red: Double, green: Double, blue: Double) -> NSImage {
        let side = 16
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(rep)
        return image
    }

    func testOpenWithMusicAgentLaunchesThisAppWhenMusicStarts() {
        let script = OpenWithMusic.scriptContents(bundleID: "com.macsword.livelyrics")
        XCTAssertTrue(script.contains("pgrep -x Music"))
        XCTAssertTrue(script.contains("open -b \"$APP_ID\""))
        XCTAssertTrue(script.contains("com.macsword.livelyrics"))
        XCTAssertTrue(script.contains("[ \"$was_running\" -eq 0 ]"))

        let plist = OpenWithMusic.plistContents(scriptPath: "/tmp/open-with-music.sh")
        XCTAssertTrue(plist.contains(OpenWithMusic.label))
        XCTAssertTrue(plist.contains("/tmp/open-with-music.sh"))
        XCTAssertTrue(plist.contains("<key>KeepAlive</key>"))
        XCTAssertTrue(plist.contains("<true/>"))
    }

    func testLongLyricLineWrapsInsteadOfStayingOnOneLine() {
        let line = "No one ever sees it, but it's all around"
        let wide = LyricTextMetrics.fit(line, desiredSize: 26, semibold: true, width: 600)
        let narrow = LyricTextMetrics.fit(line, desiredSize: 26, semibold: true, width: 220)
        XCTAssertGreaterThan(narrow.lines, wide.lines, "A tight width should wrap the line onto more rows")
        XCTAssertGreaterThanOrEqual(narrow.lines, 2)
        XCTAssertLessThanOrEqual(narrow.lines, 3)
        let oneLine = LyricTextMetrics.fit("Hi", desiredSize: 26, semibold: true, width: 220)
        XCTAssertEqual(oneLine.lines, 1)
        XCTAssertGreaterThan(narrow.height, oneLine.height * 1.4)
    }

    func testColumnSlotsStayPutWhenFocusMoves() {
        let lines = ["Short", "No one ever sees it, but it's all around"]
        let atFirst = LyricColumnLayout(lines: lines, focus: 0, textScale: 1, width: 220)
        let atSecond = LyricColumnLayout(lines: lines, focus: 1, textScale: 1, width: 220)
        XCTAssertEqual(atFirst.heights, atSecond.heights)
        XCTAssertEqual(atFirst.origins, atSecond.origins)
        XCTAssertGreaterThan(atSecond.readingY, atFirst.readingY)
    }

    func testVeryLongLyricShrinksToStayUntrimmed() {
        let line = "It's the dinner conversation no one talks about and then some more words to keep going for a while"
        let fit = LyricTextMetrics.fit(line, desiredSize: 26, semibold: true, width: 200)
        XCTAssertLessThanOrEqual(fit.lines, 3)
        XCTAssertLessThan(fit.size, 26)
        let leftover = LyricTextMetrics.measure(line, size: fit.size, semibold: true, width: 200)
        XCTAssertEqual(leftover.lines, fit.lines, "The fitted size should show the whole line")
    }

    func testWidgetTimelineSchedulesEachUpcomingLine() {
        let start = Date(timeIntervalSince1970: 10_000)
        let snapshot = WidgetSnapshot(
            title: "Song",
            subtitle: "Artist",
            artworkJPEG: nil,
            lines: [
                WidgetLyricLine(time: 5, text: "First"),
                WidgetLyricLine(time: 12, text: "Second"),
                WidgetLyricLine(time: 20, text: "Third"),
            ],
            isSynced: true,
            note: nil,
            position: 6,
            capturedAt: start,
            rate: 1,
            duration: 30
        )
        let frames = snapshot.frames(startingAt: start)
        XCTAssertEqual(frames.map(\.current), ["First", "Second", "Third"])
        XCTAssertEqual(frames[0].date, start)
        XCTAssertEqual(frames[1].date.timeIntervalSince(start), 6, accuracy: 0.01)
        XCTAssertEqual(frames[2].previous, "Second")

        let paused = WidgetSnapshot(
            title: "Song", subtitle: "Artist", artworkJPEG: nil,
            lines: snapshot.lines, isSynced: true, note: nil,
            position: 6, capturedAt: start, rate: 0, duration: 30
        )
        XCTAssertEqual(paused.frames(startingAt: start).map(\.date), [start])
    }

    func testSearchPrefersSyncedLyricsWithACloseDuration() {
        let query = LyricsQuery(title: "Iron", artist: "Within Temptation", album: "The Unforgiving", duration: 341)
        let plain = LyricRecord(
            trackName: "Iron", artistName: "Within Temptation", albumName: "The Unforgiving",
            duration: 341, instrumental: false, plainLyrics: "words", syncedLyrics: nil
        )
        let syncedFar = LyricRecord(
            trackName: "Iron", artistName: "Within Temptation", albumName: "Other",
            duration: 200, instrumental: false, plainLyrics: nil, syncedLyrics: "[00:01.00] Live"
        )
        let syncedClose = LyricRecord(
            trackName: "Iron", artistName: "Within Temptation", albumName: "The Unforgiving",
            duration: 340, instrumental: false, plainLyrics: nil, syncedLyrics: "[00:01.00] Better"
        )
        let best = LyricsClient.bestMatch(in: [plain, syncedFar, syncedClose], for: query)
        XCTAssertEqual(best?.syncedLyrics, "[00:01.00] Better")
    }

    func testWidgetPreferencesDecodesLegacyJSONWithoutTextScale() throws {
        let data = Data(#"{"showsArtwork":false}"#.utf8)
        let prefs = try JSONDecoder().decode(WidgetPreferences.self, from: data)
        XCTAssertFalse(prefs.showsArtwork)
        XCTAssertEqual(prefs.textScale, LyricTextScale.medium)
    }

    func testWidgetPreferencesRoundTripsTextScale() throws {
        let prefs = WidgetPreferences(showsArtwork: true, textScale: LyricTextScale.large)
        let decoded = try JSONDecoder().decode(WidgetPreferences.self, from: try JSONEncoder().encode(prefs))
        XCTAssertEqual(decoded, prefs)
    }
}
