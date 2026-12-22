import AppKit

enum ArtworkColor {
    static func palette(hex: String) -> ArtworkPalette? {
        guard let rgb = parseHex(hex) else { return nil }
        return visibleTint(rgb)
    }

    static func palette(from image: NSImage) -> ArtworkPalette? {
        guard let rgb = sample(image) else { return nil }
        return visibleTint(rgb)
    }

    static func parseHex(_ raw: String) -> ArtworkPalette? {
        var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.count == 8 { hex = String(hex.prefix(6)) }
        if hex.count == 3 {
            hex = hex.map { "\($0)\($0)" }.joined()
        }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return ArtworkPalette(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// Downsample and weight the edges so the cover's backdrop wins over a face
    /// or title in the center.
    static func sample(_ image: NSImage) -> ArtworkPalette? {
        let side = 32
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: side * 4,
            bitsPerPixel: 32
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = context
        context.imageInterpolation = .medium
        image.draw(
            in: NSRect(x: 0, y: 0, width: side, height: side),
            from: .zero,
            operation: .copy,
            fraction: 1
        )
        NSGraphicsContext.restoreGraphicsState()

        guard let bytes = rep.bitmapData else { return nil }
        let cx = Double(side - 1) / 2
        let maxDistance = hypot(cx, cx)
        var red = 0.0, green = 0.0, blue = 0.0, weight = 0.0
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4
                let alpha = Double(bytes[i + 3]) / 255
                if alpha < 0.12 { continue }
                let edge = hypot(Double(x) - cx, Double(y) - cx) / maxDistance
                let w = alpha * (0.12 + 0.88 * edge * edge)
                red += Double(bytes[i]) / 255 * w
                green += Double(bytes[i + 1]) / 255 * w
                blue += Double(bytes[i + 2]) / 255 * w
                weight += w
            }
        }
        guard weight > 0 else { return nil }
        return ArtworkPalette(red: red / weight, green: green / weight, blue: blue / weight)
    }

    /// Park the color in a mid-dark band so the hue reads on a widget and
    /// both light and dark lyric text still contrast.
    static func visibleTint(_ color: ArtworkPalette) -> ArtworkPalette {
        let hsb = hsbComponents(color)
        let saturation: CGFloat
        let brightness: CGFloat
        if hsb.s < 0.08 {
            saturation = hsb.s
            brightness = 0.28
        } else {
            saturation = min(1, max(0.4, hsb.s * 1.18))
            brightness = 0.42
        }
        return rgb(hue: hsb.h, saturation: saturation, brightness: brightness)
    }

    private static func hsbComponents(_ color: ArtworkPalette) -> (h: CGFloat, s: CGFloat, b: CGFloat) {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
            .getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (h, s, b)
    }

    private static func rgb(hue: CGFloat, saturation: CGFloat, brightness: CGFloat) -> ArtworkPalette {
        let converted = NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
            .usingColorSpace(.sRGB)
        guard let converted else {
            return ArtworkPalette(red: 0.2, green: 0.2, blue: 0.22)
        }
        return ArtworkPalette(
            red: Double(converted.redComponent),
            green: Double(converted.greenComponent),
            blue: Double(converted.blueComponent)
        )
    }
}
