import AppKit

// MARK: - Colour maths (sRGB, WCAG 2.x)

public struct RGB: Equatable, Sendable {
    public var r: CGFloat, g: CGFloat, b: CGFloat

    public init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) { self.r = r; self.g = g; self.b = b }

    public init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? NSColor.gray
        self.init(c.redComponent, c.greenComponent, c.blueComponent)
    }

    public var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }

    public func mixed(with o: RGB, amount t: CGFloat) -> RGB {
        RGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t)
    }

    public func adjustedHSB(saturation sf: CGFloat, brightness bf: CGFloat) -> RGB {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        nsColor.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        return RGB(NSColor(hue: h, saturation: s * sf, brightness: v * bf, alpha: 1))
    }

    public var relativeLuminance: CGFloat {
        func lin(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    public func contrast(with o: RGB) -> CGFloat {
        let l1 = relativeLuminance, l2 = o.relativeLuminance
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    public static let black = RGB(0, 0, 0)
    public static let white = RGB(1, 1, 1)

    /// Black or white, whichever contrasts more (one of them always reaches ≥ 4.58:1).
    public var bestTextColor: RGB { contrast(with: .black) >= contrast(with: .white) ? .black : .white }

    /// A softer text colour that still meets WCAG AA (4.5:1) on `background`.
    public func secondary(on background: RGB) -> RGB {
        var t: CGFloat = 0.35
        while t > 0 {
            let candidate = mixed(with: background, amount: t)
            if candidate.contrast(with: background) >= 4.5 { return candidate }
            t -= 0.05
        }
        return self
    }
}

