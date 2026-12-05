import Foundation
import Quotas
import SwiftUI
import Testing
@testable import LiangUI

/// Usage charts retain Liang's original colors; the surrounding controls use
/// 安排's neutral palette. Both are checked in light and dark.
struct PaletteTests {
    private typealias S = Theme.Swatches

    private func luminance(_ hex: UInt32) -> Double {
        // Contrast against black is (L + 0.05) / 0.05, so this recovers L.
        Theme.contrast(hex, 0x000000) * 0.05 - 0.05
    }

    private func isNeutral(_ hex: UInt32) -> Bool {
        let r = Int((hex >> 16) & 0xFF), g = Int((hex >> 8) & 0xFF), b = Int(hex & 0xFF)
        // 安排's grays lean a hair cool: blue may sit a few points above red and green.
        return abs(r - g) <= 2 && b - g >= 0 && b - g <= 8
    }

    private func sameColor(_ a: Color.Resolved, _ b: Color.Resolved) -> Bool {
        abs(a.red - b.red) < 0.001 && abs(a.green - b.green) < 0.001 &&
        abs(a.blue - b.blue) < 0.001 && abs(a.opacity - b.opacity) < 0.001
    }

    @Test func neutralStepsRemainEvenlyApartInLightAndDark() {
        #expect(S.heat.count == 4)
        #expect(S.heat.last == S.accent)
        for dark in [false, true] {
            let steps = ([S.empty] + S.heat).map { $0.hex(dark: dark) }
            for hex in steps {
                #expect(isNeutral(hex), "dark=\(dark) \(String(hex, radix: 16)) is not a step of the neutral accent")
            }
            for (lighter, next) in zip(steps, steps.dropFirst()) {
                // Light: each step darker than the last. Dark: each one brighter.
                #expect(dark ? luminance(next) > luminance(lighter) : luminance(next) < luminance(lighter))
                #expect(Theme.contrast(lighter, next) >= 1.4,
                        "dark=\(dark) \(String(lighter, radix: 16))→\(String(next, radix: 16)) too close to tell apart")
            }
            let panel = S.panel.hex(dark: dark)
            // The busiest day stands out from the card like any graphic (WCAG 1.4.11 asks 3:1);
            // so does every step above the faintest, which is meant to whisper.
            #expect(Theme.contrast(S.heat[3].hex(dark: dark), panel) >= 7)
            for step in S.heat.dropFirst() {
                #expect(Theme.contrast(step.hex(dark: dark), panel) >= 3, "dark=\(dark) \(String(step.hex(dark: dark), radix: 16))")
            }
            // An empty day is still a square on the card.
            #expect(Theme.contrast(S.empty.hex(dark: dark), panel) >= 1.08)
        }
    }

    @Test func textAndTonesStayReadableOnTheGroundAndThePanels() {
        for dark in [false, true] {
            for ground in [S.bg, S.panel].map({ $0.hex(dark: dark) }) {
                #expect(Theme.contrast(S.text.hex(dark: dark), ground) >= 7, "dark=\(dark) text")
                #expect(Theme.contrast(S.muted.hex(dark: dark), ground) >= 4.5, "dark=\(dark) muted")
                for (name, tone) in [("good", S.good), ("warn", S.warn), ("bad", S.bad)] {
                    // Percentages are written in these tones.
                    #expect(Theme.contrast(tone.hex(dark: dark), ground) >= 4.5, "dark=\(dark) \(name)")
                }
            }
            #expect(Theme.contrast(S.onAccent.hex(dark: dark), S.accent.hex(dark: dark)) >= 7, "dark=\(dark) pill")
        }
    }

    @Test func seriesStepFromTheAccentToTheLightestHeatStep() {
        #expect(Theme.seriesSwatch(0, of: 1) == S.accent)
        for count in 2...7 {
            #expect(Theme.seriesSwatch(0, of: count) == S.accent)
            #expect(Theme.seriesSwatch(count - 1, of: count) == S.heat[0])
            for dark in [false, true] {
                let ramp = (0..<count).map { Theme.seriesSwatch($0, of: count).hex(dark: dark) }
                for (bigger, smaller) in zip(ramp, ramp.dropFirst()) {
                    #expect(isNeutral(smaller))
                    // The largest series is darkest in light and brightest in dark.
                    #expect(dark ? luminance(smaller) < luminance(bigger) : luminance(smaller) > luminance(bigger))
                }
            }
        }
        // A rank past the end keeps the last step instead of running off the ramp.
        #expect(Theme.seriesSwatch(9, of: 3) == S.heat[0])
    }

    /// Each source retains its pre-unification color and the same four opacity
    /// levels in both appearances. The shared mapping also drives the legend.
    @Test func heatmapKeepsOriginalSourceColorsAndEmptyContrast() {
        let sources: [(String, UInt32, UInt32)] = [
            ("all", 0xC96A4A, 0xC96A4A), ("claude", 0xD97757, 0xD97757),
            ("codex", 0x3D3D3A, 0xCFCCC3), ("grok", 0x8B7FD6, 0x8B7FD6),
            ("grok-team", 0x8B7FD6, 0x8B7FD6), ("kimi", 0x3F7FE0, 0x3F7FE0),
            ("antigravity", 0x4F9A6B, 0x4F9A6B), ("opencode-go", 0x2F9E8F, 0x2F9E8F),
            ("minimax", 0xE2465B, 0xE2465B), ("zai", 0x3859FF, 0x3859FF),
            ("deepseek", 0x4D6BFE, 0x4D6BFE),
            ("other", 0x4A5A78, 0xA7B4CC), ("claude-code-3p", 0xA39E93, 0xA39E93),
            ("unknown", 0x8A877F, 0x8A877F),
        ]
        #expect(HeatmapPalette.shades == [0.28, 0.52, 0.76, 1])
        for dark in [false, true] {
            var environment = EnvironmentValues()
            environment.colorScheme = dark ? .dark : .light
            #expect(S.empty.hex(dark: dark) == (dark ? 0x29292C : 0xEBEBEE))
            let emptyHex: UInt32 = dark ? 0x2F2C28 : 0xEBE7DE
            #expect(Theme.contrast(emptyHex, S.panel.hex(dark: dark)) >= 1.08)
            for (id, light, darkColor) in sources {
                for (index, opacity) in HeatmapPalette.shades.enumerated() {
                    let actual = HeatmapPalette.color(sourceID: id, level: index + 1).resolve(in: environment)
                    let expected = Color(hex: dark ? darkColor : light).opacity(opacity).resolve(in: environment)
                    #expect(abs(actual.red - expected.red) < 0.001 && abs(actual.green - expected.green) < 0.001 &&
                            abs(actual.blue - expected.blue) < 0.001 && abs(actual.opacity - expected.opacity) < 0.001,
                            "\(id), level \(index + 1), dark=\(dark)")
                }
                let empty = HeatmapPalette.color(sourceID: id, level: 0).resolve(in: environment)
                let expectedEmpty = Color(hex: emptyHex).resolve(in: environment)
                #expect(sameColor(empty, expectedEmpty))
            }
        }
    }

    @MainActor @Test func hourChartsShareModelColorsAcrossLegendBarsAndHover() throws {
        let models: [(String, UInt32, UInt32)] = [
            ("glm-5.1", 0x1C7FF8, 0x1C7FF8), ("deepseek-v4", 0x2243E6, 0x3957E9),
            ("gpt-5.5", 0x1F1F1F, 0x676767), ("claude-sonnet-5-5", 0xCC785C, 0xCC785C),
        ]
        var first = HourlyUsage(start: Date())
        var second = HourlyUsage(start: first.start.addingTimeInterval(3_600))
        let names = models.map { $0.0 } + ["unlisted-model-v9", ""]
        for (index, model) in names.enumerated() {
            first.add(model: model, input: (index + 1) * 50, output: 0, cacheWrite: 0, cacheRead: 0, cost: nil)
            second.add(model: model, input: 1, output: 0, cacheWrite: 0, cacheRead: 0, cost: nil)
        }
        let chart = HourChartData(hours: [first, second])
        for dark in [false, true] {
            var environment = EnvironmentValues()
            environment.colorScheme = dark ? .dark : .light
            for entry in chart.legend {
                let expected = ModelColors.color(for: entry.id).resolve(in: environment)
                #expect(sameColor(entry.color.resolve(in: environment), expected))
                for hour in chart.segments {
                    let segment = try #require(hour.first { $0.id == entry.id })
                    #expect(sameColor(segment.color.resolve(in: environment), expected))
                }
            }
            for (model, light, darkColor) in models {
                let actual = try #require(chart.legend.first { $0.id == model }).color.resolve(in: environment)
                #expect(sameColor(actual, Color(hex: dark ? darkColor : light).resolve(in: environment)),
                        "\(model), dark=\(dark)")
            }
        }
    }

    @MainActor @Test func rankingsKeepModelSourceProjectAndOtherColors() {
        for dark in [false, true] {
            var environment = EnvironmentValues()
            environment.colorScheme = dark ? .dark : .light
            #expect(sameColor(RankingPalette.track.resolve(in: environment),
                              Color(hex: dark ? 0x37332D : 0xE7E3DA).resolve(in: environment)))
            let cases: [(String, String, String?, UInt32)] = [
                ("model", "glm-5.1", "claude", 0x1C7FF8),
                ("source", "codex", "codex", dark ? 0xCFCCC3 : 0x3D3D3A),
                ("project", "/work/project", nil, 0xC96A4A),
                ("model", "\u{0}rest", nil, dark ? 0xA3A097 : 0x6B6A64),
            ]
            for (by, id, source, expected) in cases {
                let actual = RankingPalette.color(by: by, id: id, source: source).resolve(in: environment)
                #expect(sameColor(actual, Color(hex: expected).resolve(in: environment)), "\(by) \(id), dark=\(dark)")
            }
        }
    }
}
