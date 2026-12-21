import AppKit
import CoreText
import SwiftUI

/// Slides lyric lines the way Apple Music does: the sung line eases into the
/// bright slot and the lines around it stay put in the column.
struct ScrollingLyrics: View {
    var lines: [String]
    /// Fractional line index. Whole numbers rest on that line; values in between
    /// interpolate the column so WidgetKit can animate a move between entries.
    var focus: Double
    var textScale: Double = 1
    /// Where the active line settles, as a fraction of the height.
    var anchor: CGFloat = 0.1
    /// When true, SwiftUI interpolates layout between `focus` values. The desktop
    /// panel drives `focus` itself from the clock, so it leaves this off.
    var animates: Bool = false

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let layout = LyricColumnLayout(
                lines: lines,
                focus: focus,
                textScale: textScale,
                width: width
            )
            ZStack(alignment: .topLeading) {
                ForEach(layout.visible, id: \.self) { index in
                    row(index, slot: layout.fits[index], width: width, scale: layout.scale)
                        .offset(y: layout.origins[index])
                        .transition(.identity)
                }
            }
            .frame(width: width, alignment: .topLeading)
            .geometryGroup()
            .modifier(LyricScrollShift(shift: geo.size.height * anchor - layout.readingY))
            .frame(width: width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .mask(fade)
            .contentTransition(.identity)
            .animation(animates ? .smooth(duration: 0.48, extraBounce: 0) : nil, value: layout.readingY)
        }
        .contentTransition(.identity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLine)
    }

    private var spokenLine: String {
        let index = Int(max(focus, 0).rounded())
        guard lines.indices.contains(index) else {
            return lines.first ?? ""
        }
        return lines[index]
    }

    private func row(_ index: Int, slot: LyricFit, width: CGFloat, scale: CGFloat) -> some View {
        let emphasis = LyricColumnLayout.emphasis(index: index, focus: focus)
        let live = (13 + 13 * emphasis) * scale
        return Text(lines[index])
            .font(.system(
                size: min(live, slot.size),
                weight: emphasis > 0.65 ? .semibold : .medium,
                design: .rounded
            ))
            .foregroundStyle(.primary)
            .opacity(0.34 + 0.66 * emphasis)
            .multilineTextAlignment(.leading)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, height: slot.height, alignment: .topLeading)
            .contentTransition(.identity)
    }

    private var fade: some View {
        let softTop = anchor >= 0.04
        return LinearGradient(
            stops: [
                .init(color: softTop ? .clear : .black, location: 0),
                .init(color: .black, location: softTop ? 0.14 : 0.02),
                .init(color: .black, location: 0.78),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Eases `focus` from one line to the next using the parent clock so a
/// `TimelineView` tick cannot cancel a `withAnimation` transaction.
struct AnimatedScrollingLyrics: View {
    var lines: [String]
    var activeIndex: Int
    var textScale: Double
    var date: Date
    var anchor: CGFloat = 0.12

    @State private var fromFocus: Double
    @State private var toFocus: Double
    @State private var startedAt: Date

    private let duration = 0.5

    init(lines: [String], activeIndex: Int, textScale: Double, date: Date, anchor: CGFloat = 0.12) {
        self.lines = lines
        self.activeIndex = activeIndex
        self.textScale = textScale
        self.date = date
        self.anchor = anchor
        let start = Double(activeIndex)
        _fromFocus = State(initialValue: start)
        _toFocus = State(initialValue: start)
        _startedAt = State(initialValue: date)
    }

    var body: some View {
        ScrollingLyrics(lines: lines, focus: focus, textScale: textScale, anchor: anchor)
            .onChange(of: activeIndex) { _, newValue in
                let next = Double(newValue)
                if abs(next - toFocus) > 5 {
                    fromFocus = next
                    toFocus = next
                } else {
                    fromFocus = focus
                    toFocus = next
                }
                startedAt = date
            }
    }

    private var focus: Double {
        let span = toFocus - fromFocus
        if abs(span) > 5 { return toFocus }
        let elapsed = date.timeIntervalSince(startedAt)
        guard elapsed < duration else { return toFocus }
        let t = min(1, max(0, elapsed / duration))
        let eased = t * t * (3 - 2 * t)
        return fromFocus + span * eased
    }
}

private struct LyricScrollShift: Animatable, ViewModifier {
    var shift: CGFloat

    var animatableData: CGFloat {
        get { shift }
        set { shift = newValue }
    }

    func body(content: Content) -> some View {
        content.offset(y: shift)
    }
}

struct LyricFit: Equatable {
    var size: CGFloat
    var height: CGFloat
    var lines: Int
}

struct LyricColumnLayout {
    var origins: [CGFloat]
    var heights: [CGFloat]
    var fits: [LyricFit]
    var readingY: CGFloat
    var visible: [Int]
    var scale: CGFloat

    init(lines: [String], focus: Double, textScale: Double, width: CGFloat) {
        let scale = CGFloat(textScale)
        let gap = 6 * scale
        var origins = Array(repeating: CGFloat(0), count: lines.count)
        var heights = Array(repeating: CGFloat(0), count: lines.count)
        var fits = Array(repeating: LyricFit(size: 13 * scale, height: 20 * scale, lines: 1), count: lines.count)
        var y: CGFloat = 0
        for index in lines.indices {
            origins[index] = y
            // Slot size is the focused size so a wrap does not restack the
            // column when the sung line changes. WidgetKit can then animate a
            // single offset instead of crossfading a new layout.
            let fit = LyricTextMetrics.fit(
                lines[index],
                desiredSize: 26 * scale,
                semibold: true,
                width: width
            )
            fits[index] = fit
            heights[index] = fit.height
            y += fit.height + gap
        }

        let last = Double(max(lines.count - 1, 0))
        let reading = lines.isEmpty ? 0 : min(max(focus, 0), last)
        let i = Int(reading.rounded(.down))
        let frac = reading - Double(i)
        var readingY = origins.indices.contains(i) ? origins[i] : 0
        if i + 1 < origins.count {
            readingY += (origins[i + 1] - origins[i]) * frac
        }

        let center = Int(reading.rounded())
        let first = max(0, center - 10)
        let end = min(max(lines.count - 1, 0), center + 12)
        let visible = lines.isEmpty ? [] : Array(first...end)

        self.origins = origins
        self.heights = heights
        self.fits = fits
        self.readingY = readingY
        self.visible = visible
        self.scale = scale
    }

    static func emphasis(index: Int, focus: Double) -> Double {
        guard focus >= 0 else { return 0 }
        return max(0, 1 - abs(Double(index) - focus) * 0.72)
    }
}

enum LyricTextMetrics {
    static let maxLines = 3

    static func height(
        _ text: String,
        size: CGFloat,
        semibold: Bool,
        width: CGFloat,
        maxLines: Int = maxLines
    ) -> CGFloat {
        fit(text, desiredSize: size, semibold: semibold, width: width, maxLines: maxLines).height
    }

    /// Picks a size that shows the whole string on one, two, or three wrapped
    /// rows. If the line is still too long at a readable minimum, it keeps
    /// wrapping instead of trimming.
    static func fit(
        _ text: String,
        desiredSize: CGFloat,
        semibold: Bool,
        width: CGFloat,
        maxLines: Int = maxLines
    ) -> LyricFit {
        let desired = max(1, desiredSize)
        let minSize = max(9, desired * 0.42)
        let atDesired = measure(text, size: desired, semibold: semibold, width: width)
        if atDesired.lines <= maxLines {
            return LyricFit(size: desired, height: atDesired.height, lines: atDesired.lines)
        }

        var low = minSize
        var high = desired
        var bestSize = minSize
        var best = measure(text, size: minSize, semibold: semibold, width: width)
        while high - low > 0.25 {
            let mid = (low + high) / 2
            let result = measure(text, size: mid, semibold: semibold, width: width)
            if result.lines <= maxLines {
                best = result
                bestSize = mid
                low = mid
            } else {
                high = mid
            }
        }
        return LyricFit(size: bestSize, height: best.height, lines: best.lines)
    }

    static func measure(
        _ text: String,
        size: CGFloat,
        semibold: Bool,
        width: CGFloat
    ) -> (height: CGFloat, lines: Int) {
        let font = roundedFont(size: max(1, size), semibold: semibold)
        let lineHeight = max(1, ceil(font.ascender - font.descender + font.leading))
        let sample = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? " " : text
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .left
        let attr = NSAttributedString(string: sample, attributes: [
            .font: font,
            .paragraphStyle: paragraph,
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        let constraint = CGSize(width: max(1, width), height: CGFloat.greatestFiniteMagnitude)
        var fitRange = CFRange()
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: attr.length),
            nil,
            constraint,
            &fitRange
        )
        let frameHeight = max(suggested.height, lineHeight) + 24
        let path = CGPath(
            rect: CGRect(x: 0, y: 0, width: max(1, width), height: frameHeight),
            transform: nil
        )
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: attr.length),
            path,
            nil
        )
        let lines = (CTFrameGetLines(frame) as? [CTLine]) ?? []
        let lineCount = max(1, lines.count)
        let height = max(ceil(suggested.height), lineHeight * CGFloat(lineCount)) + 8
        return (height, lineCount)
    }

    private static func roundedFont(size: CGFloat, semibold: Bool) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: semibold ? .semibold : .medium)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded),
              let font = NSFont(descriptor: descriptor, size: size) else {
            return base
        }
        return font
    }
}
