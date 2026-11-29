import Testing

@testable import CaptureCore

struct MovieValueTests {
    @Test func offersMovieModesButNotSlowAndQuick() {
        #expect(ExposureMode(rawValue: 0x78053).isOffered)
        #expect(ExposureMode(rawValue: 0x78053).description == "M")
        #expect(!ExposureMode(rawValue: 0x9805C).isOffered)
        #expect(!ExposureMode(rawValue: 0xC8093).isOffered)
    }

    // The values the A6700 offered over USB, 2026-11-29.
    @Test(arguments: [
        (UInt64(0x8), "XAVC S 4K"), (0x9, "XAVC S HD"), (0xB, "XAVC HS 4K"), (0xE, "XAVC S-I 4K"),
        (0xF, "XAVC S-I HD"),
    ])
    func namesFormats(raw: UInt64, expected: String) { #expect(MovieFormat(rawValue: raw).description == expected) }

    @Test(arguments: [(UInt64(0x2), "100p"), (0x4, "50p"), (0x6, "25p")])
    func namesFrameRates(raw: UInt64, expected: String) {
        #expect(MovieFrameRate(rawValue: raw).description == expected)
    }

    @Test(arguments: [
        (UInt64(0x34), "140M 4:2:2 10bit"), (0x38, "100M 4:2:0 8bit"), (0x3C, "60M 4:2:0 8bit"), (0xFF, "0xFF"),
    ])
    func namesQualities(raw: UInt64, expected: String) {
        #expect(MovieQuality(rawValue: raw).description == expected)
    }
}
