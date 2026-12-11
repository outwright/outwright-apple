// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

// The mapping is a port of Dark Reader's dynamic theme (`src/inject/dynamic-theme/modify-colors.ts`,
// MIT, Copyright (c) Dark Reader Ltd., the licence in Resources/Licenses), with a contrast floor of
// our own on top.

/// A colour in HSL: hue in degrees, saturation and lightness from 0 to 1.
struct HSLA {
    var hue: Double, saturation: Double, lightness: Double, alpha: Double
}

extension RGBA {
    var hsl: HSLA {
        let high = max(red, green, blue)
        let low = min(red, green, blue)
        let chroma = high - low
        let lightness = (high + low) / 2
        guard chroma > 0 else { return HSLA(hue: 0, saturation: 0, lightness: lightness, alpha: alpha) }
        var hue: Double
        if high == red {
            hue = ((green - blue) / chroma).truncatingRemainder(dividingBy: 6)
        } else if high == green {
            hue = (blue - red) / chroma + 2
        } else {
            hue = (red - green) / chroma + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        let saturation = chroma / (1 - abs(2 * lightness - 1))
        return HSLA(hue: hue, saturation: min(max(saturation, 0), 1), lightness: lightness, alpha: alpha)
    }

    init(_ hsl: HSLA) {
        let lightness = min(max(hsl.lightness, 0), 1)
        let reach = min(max(hsl.saturation, 0), 1) * min(lightness, 1 - lightness)
        let hue = (hsl.hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        func channel(_ offset: Double) -> Double {
            let position = (offset + hue / 30).truncatingRemainder(dividingBy: 12)
            return min(max(lightness - reach * max(-1, min(position - 3, 9 - position, 1)), 0), 1)
        }
        self.init(red: channel(0), green: channel(8), blue: channel(4), alpha: hsl.alpha)
    }

    /// WCAG 2's relative luminance.
    var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}

extension DarkColors {
    /// The page's own style in dark mode: text the message leaves uncoloured takes the reader's text
    /// colour, and a picture of real size sits on a light plate (`PicturePlate`).
    static var pageStyle: String {
        let text = poles.text.css(like: "#")
        return "body { color: \(text); } img[\(PicturePlate.attribute)] { background-color: \(text) !important; }"
    }

    /// The brightest a background may be and the darkest text may be, as WCAG luminance: any text on
    /// any background then has a contrast of at least (0.46 + 0.05) / (0.06 + 0.05) ≈ 4.6, which
    /// leaves 4.5 after a colour is written to whole bytes.
    static let backgroundLuminanceCeiling = 0.06
    static let textLuminanceFloor = 0.46

    /// The colour as it is shown in dark mode when it paints `role`.
    static func mapped(_ color: RGBA, as role: Role) -> RGBA {
        let background = poles.background.hsl
        let text = poles.text.hsl
        switch role {
        case .background:
            let turned = RGBA(backgroundHSL(color.hsl, pole: background))
            return fitted(turned, isBelow: true, bound: backgroundLuminanceCeiling)
        case .text:
            // Opaque: translucent text would be blended with the dark under it and lose its contrast.
            var turned = RGBA(textHSL(color.hsl, pole: text))
            turned.alpha = 1
            return fitted(turned, isBelow: false, bound: textLuminanceFloor)
        case .border:
            return RGBA(borderHSL(color.hsl, text: text, background: background))
        }
    }

    /// The colour with its HSL lightness moved, hue and saturation kept, until its luminance is at
    /// most (`isBelow`) or at least `bound`; as it is when it already is. Lightness moves every
    /// channel the same way, so a bisection finds it.
    private static func fitted(_ color: RGBA, isBelow: Bool, bound: Double) -> RGBA {
        if isBelow ? color.luminance <= bound : color.luminance >= bound { return color }
        var hsl = color.hsl
        var (low, high) = isBelow ? (0.0, hsl.lightness) : (hsl.lightness, 1.0)
        for _ in 0..<24 {
            let middle = (low + high) / 2
            hsl.lightness = middle
            let fits = isBelow ? RGBA(hsl).luminance <= bound : RGBA(hsl).luminance >= bound
            if fits == isBelow { low = middle } else { high = middle }
        }
        hsl.lightness = isBelow ? low : high
        return RGBA(hsl)
    }

    private static func scale(
        _ value: Double, _ from: Double, _ to: Double, _ outFrom: Double, _ outTo: Double
    ) -> Double {
        (value - from) * (outTo - outFrom) / (to - from) + outFrom
    }

    private static let maxBackgroundLightness = 0.4
    private static let minTextLightness = 0.55

    private static func backgroundHSL(_ color: HSLA, pole: HSLA) -> HSLA {
        let (hue, saturation, lightness, alpha) = (color.hue, color.saturation, color.lightness, color.alpha)
        let isBlue = hue > 200 && hue < 280
        let isNeutral = saturation < 0.12 || (lightness > 0.8 && isBlue)
        if lightness < 0.5 {
            let turned = scale(lightness, 0, 0.5, 0, maxBackgroundLightness)
            if isNeutral { return HSLA(hue: pole.hue, saturation: pole.saturation, lightness: turned, alpha: alpha) }
            return HSLA(hue: hue, saturation: saturation, lightness: turned, alpha: alpha)
        }
        var turned = scale(lightness, 0.5, 1, maxBackgroundLightness, pole.lightness)
        if isNeutral { return HSLA(hue: pole.hue, saturation: pole.saturation, lightness: turned, alpha: alpha) }
        var newHue = hue
        if hue > 60 && hue < 180 {
            newHue = hue > 120 ? scale(hue, 120, 180, 135, 180) : scale(hue, 60, 120, 60, 105)
        }
        // Lower the lightness of a hue in the lower yellows.
        if newHue > 40 && newHue < 80 { turned *= 0.75 }
        return HSLA(hue: newHue, saturation: saturation, lightness: turned, alpha: alpha)
    }

    private static func blueTextHue(_ hue: Double) -> Double {
        scale(hue, 205, 245, 205, 220)
    }

    private static func textHSL(_ color: HSLA, pole: HSLA) -> HSLA {
        let (hue, saturation, lightness, alpha) = (color.hue, color.saturation, color.lightness, color.alpha)
        let isNeutral = lightness < 0.2 || saturation < 0.24
        let isBlue = !isNeutral && hue > 205 && hue < 245
        if lightness > 0.5 {
            let turned = scale(lightness, 0.5, 1, minTextLightness, pole.lightness)
            if isNeutral { return HSLA(hue: pole.hue, saturation: pole.saturation, lightness: turned, alpha: alpha) }
            return HSLA(hue: isBlue ? blueTextHue(hue) : hue, saturation: saturation, lightness: turned, alpha: alpha)
        }
        if isNeutral {
            let turned = scale(lightness, 0, 0.5, pole.lightness, minTextLightness)
            return HSLA(hue: pole.hue, saturation: pole.saturation, lightness: turned, alpha: alpha)
        }
        if isBlue {
            let turned = scale(lightness, 0, 0.5, pole.lightness, min(1, minTextLightness + 0.05))
            return HSLA(hue: blueTextHue(hue), saturation: saturation, lightness: turned, alpha: alpha)
        }
        let turned = scale(lightness, 0, 0.5, pole.lightness, minTextLightness)
        return HSLA(hue: hue, saturation: saturation, lightness: turned, alpha: alpha)
    }

    private static func borderHSL(_ color: HSLA, text: HSLA, background: HSLA) -> HSLA {
        let isDark = color.lightness < 0.5
        let isNeutral = color.lightness < 0.2 || color.saturation < 0.24
        let pole = isDark ? text : background
        return HSLA(
            hue: isNeutral ? pole.hue : color.hue, saturation: isNeutral ? pole.saturation : color.saturation,
            lightness: scale(color.lightness, 0, 1, 0.5, 0.2), alpha: color.alpha)
    }
}
