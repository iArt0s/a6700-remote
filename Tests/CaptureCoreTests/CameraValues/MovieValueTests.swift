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

    // Every value the A6700 offered over USB, 2026-11-30, has a name.
    @Test(arguments: [
        (UInt64(0), "Off"), (1, "PP1"), (6, "PP6"), (0xA, "PP10"), (0xB, "PP11"), (0x41, "PPLUT1"), (0x44, "PPLUT4"),
    ])
    func namesProfiles(raw: UInt64, expected: String) {
        #expect(PictureProfile(rawValue: raw).description == expected)
        #expect(PictureProfile.labels.count == 13)
    }

    @Test(arguments: [(UInt64(1), "ST"), (0xA, "SE"), (0x101, "Custom 1"), (0x106, "Custom 6")])
    func namesLooks(raw: UInt64, expected: String) {
        #expect(CreativeLook(rawValue: raw).description == expected)
        #expect(CreativeLook.labels.count == 16)
    }

    // What the A6700 reported while its screen showed these icons, 2026-11-30.
    @Test func namesWhatTheScreenShowed() {
        #expect(RecognitionTarget(rawValue: 2).description == "Animal + Bird")
        #expect(TouchFunction(rawValue: 5).description == "Touch AE")
        #expect(SoftSkinEffect(rawValue: 1).description == "Off")
        #expect(OffOnFromZero(rawValue: 0).description == "Off")
        #expect(OffOnFromOne(rawValue: 2).description == "On")
    }

    // Both sides have an AUTO, M, …: only the category tells them apart.
    @Test func tellsMovieModesFromPhotoModes() {
        let movieModes = ExposureMode.movieModes.filter(\.isMovie)
        #expect(movieModes == ExposureMode.movieModes)
        #expect(ExposureMode(rawValue: 0x7_8054).isMovie)
        #expect(!ExposureMode.intelligentAuto.isMovie)
        #expect(!ExposureMode.manual.isMovie)
        #expect(!ExposureMode(rawValue: 0x5_8011).isMovie)
    }

    @Test func offersOnlyNamedDriveModes() {
        #expect(DriveMode(rawValue: 1).description == "Single")
        #expect(DriveMode(rawValue: 0x38005).isOffered)
        #expect(!DriveMode(rawValue: 0x48537).isOffered)
    }
}
