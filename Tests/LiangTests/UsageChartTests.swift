import LiangUI
import SwiftUI
import Testing
@testable import Liang

@MainActor
struct UsageChartTests {
    @Test func vpsAccountsKeepTheirOriginalColorsAndRepeat() {
        let colors: [UInt32] = [0xC96A4A, 0x8A9A7B, 0xC9A227, 0xA1808F, 0x6F9F95, 0xB08968]
        for dark in [false, true] {
            var environment = EnvironmentValues()
            environment.colorScheme = dark ? .dark : .light
            let chartColors: [(Color, UInt32)] = [
                (VPSCard.chartTrack, dark ? 0x37332D : 0xE7E3DA),
                (VPSCard.chartUnknown, dark ? 0xA3A097 : 0x6B6A64),
            ]
            for (color, hex) in chartColors {
                let actual = color.resolve(in: environment)
                let expected = Color(hex: hex).resolve(in: environment)
                #expect(abs(actual.red - expected.red) < 0.001 && abs(actual.green - expected.green) < 0.001 &&
                        abs(actual.blue - expected.blue) < 0.001 && abs(actual.opacity - expected.opacity) < 0.001)
            }
            for rank in 0..<(colors.count * 2) {
                let actual = VPSCard.accountColor(rank: rank).resolve(in: environment)
                let expected = Color(hex: colors[rank % colors.count]).resolve(in: environment)
                #expect(abs(actual.red - expected.red) < 0.001 && abs(actual.green - expected.green) < 0.001 &&
                        abs(actual.blue - expected.blue) < 0.001 && abs(actual.opacity - expected.opacity) < 0.001,
                        "rank \(rank), dark=\(dark)")
            }
        }
    }
}
