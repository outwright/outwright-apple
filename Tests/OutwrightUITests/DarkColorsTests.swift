// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

@Suite struct DarkColorsTests {
    private func turned(_ css: String, as role: DarkColors.Role) throws -> RGBA {
        let turned = try #require(DarkColors.turned(css, as: role))
        return try #require(RGBA(turned))
    }

    /// WCAG 2's relative luminance.
    private func luminance(_ color: RGBA) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    /// WCAG 2's contrast ratio of a text colour on a background colour, both as turned for dark mode.
    private func contrast(text: String, on background: String) throws -> Double {
        let (ink, paper) = (try turned(text, as: .text), try turned(background, as: .background))
        // Translucent text is seen blended with what is under it.
        func blend(_ top: Double, _ under: Double) -> Double { top * ink.alpha + under * (1 - ink.alpha) }
        let shown = RGBA(
            red: blend(ink.red, paper.red), green: blend(ink.green, paper.green), blue: blend(ink.blue, paper.blue))
        let (front, back) = (luminance(shown), luminance(paper))
        return (max(front, back) + 0.05) / (min(front, back) + 0.05)
    }

    @Test func greyTextOnWhiteIsReadable() throws {
        // App Store Connect's mail: body text #666666 and footer #9f9f9f on white cells.
        #expect(try contrast(text: "#666666", on: "#ffffff") >= 4.5)
        #expect(try contrast(text: "#9f9f9f", on: "#ffffff") >= 4.5)
    }

    @Test func translucentTextIsReadable() throws {
        #expect(try contrast(text: "rgba(0, 0, 0, 0.6)", on: "#ffffff") >= 4.5)
        #expect(try contrast(text: "rgba(102, 102, 102, 0.3)", on: "#f0f0f0") >= 4.5)
    }

    @Test func anyTextIsReadableOnAnyBackground() throws {
        var colours: [String] = stride(from: 0, through: 255, by: 17).map { String(format: "#%02x%02x%02x", $0, $0, $0) }
        for red in stride(from: 0, through: 255, by: 85) {
            for green in stride(from: 0, through: 255, by: 85) {
                for blue in stride(from: 0, through: 255, by: 85) {
                    colours.append(String(format: "#%02x%02x%02x", red, green, blue))
                }
            }
        }
        for text in colours {
            for background in colours {
                let ratio = try contrast(text: text, on: background)
                #expect(ratio >= 4.5, "\(text) on \(background): \(ratio)")
            }
        }
    }

    @Test func aWhitePageTakesTheAppsOwnBackground() throws {
        #expect(try turned("#ffffff", as: .background) == DarkColors.poles.background)
        #expect(try turned("white", as: .background) == DarkColors.poles.background)
    }

    @Test func aColourKeepsItsHue() throws {
        let navy = try turned("navy", as: .text)
        #expect(navy.blue > navy.red && navy.blue > navy.green)
        let red = try turned("#ff0000", as: .background)
        #expect(red.red > red.green && red.red > red.blue)
        let translucent = try turned("rgba(0, 0, 0, 0.5)", as: .background)
        #expect(translucent.alpha == 0.5)
    }

    @Test func aMessagesOwnDarkSchemeRulesStayAsWritten() {
        let html = """
            <style>p { color: #191c1f } @media (prefers-color-scheme: dark) { p { color: #ffffff !important; background-color: #262626 } }
            td { color: #000000 }</style>
            """
        let turned = DarkColors.adapt(html)
        #expect(turned.contains("color: #ffffff !important; background-color: #262626"))
        #expect(!turned.contains("#191c1f"))
        #expect(!turned.contains("td { color: #000000"))
    }

    @Test func shownAsWrittenTheDarkSchemeRulesNeverApply() {
        let html = "<style>@media (prefers-color-scheme: dark) { p { color: #fff } }</style><p>a</p>"
        let page = ReadingConfiguration.page(html: html, allowRemote: false, dark: true, adaptsColors: false)
        #expect(!page.contains("prefers-color-scheme: dark"))
        let light = ReadingConfiguration.page(html: html, allowRemote: false)
        #expect(!light.contains("prefers-color-scheme: dark"))
    }

    @Test func coloursChangeWhereColoursAreWritten() {
        let html = """
            <font color="#111111">a</font><table bgcolor=white><tr><td style="color: black; width: 3px">b</td>
            <style>p { background-color: #fff }</style>
            """
        let turned = DarkColors.adapt(html)
        #expect(!turned.contains("#111111"))
        #expect(!turned.contains("bgcolor=white"))
        #expect(!turned.contains("color: black"))
        #expect(!turned.contains("#fff }"))
        #expect(turned.contains("width: 3px"))
    }

    @Test func everythingButColoursStaysAsItIs() {
        let html = """
            <p id="black">Write #fff or red here.</p><a href="https://example.org/#000">x</a>
            <!-- color: #000 --><div style="font-family: Red; background: url(#000)"></div>
            <style>#fff, .black > p { width: 1px } @media (max-width: 600px) { a:hover { margin: 0 } }</style>
            """
        #expect(DarkColors.adapt(html) == html)
    }

    @Test func aSheetsNestedRulesAreTurnedToo() {
        let turned = DarkColors.adapt("<style>@media screen { a:hover { color: #000; } }</style>")
        #expect(turned.contains("@media screen { a:hover {"))
        #expect(!turned.contains("#000"))
    }
}
