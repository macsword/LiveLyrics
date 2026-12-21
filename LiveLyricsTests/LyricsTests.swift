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
