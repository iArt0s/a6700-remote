import Foundation
import Testing

@testable import CaptureCore

struct SonyAdvertisementTests {
    // An A6700 renamed by its owner, 2026-11-29.
    private let a6700 = Data([0x2D, 0x01, 0x03, 0x00, 0x65, 0x00, 0x55, 0x31, 0x22, 0xBB])

    @Test func recognisesACameraWhateverItsName() { #expect(SonyAdvertisement.isCamera(a6700)) }

    @Test(arguments: [[], [0x2D, 0x01], [0x2D, 0x01, 0x02, 0x00], [0x4C, 0x00, 0x03, 0x00]] as [[UInt8]])
    func ignoresEverythingElse(bytes: [UInt8]) { #expect(!SonyAdvertisement.isCamera(Data(bytes))) }

    @Test func worksOnASlice() { #expect(SonyAdvertisement.isCamera((Data([9, 9]) + a6700).dropFirst(2))) }

    @Test func readsThePowerSwitch() {
        #expect(SonyAdvertisement.isSwitchOn(Data([3, 0, 0, 1])) == true)
        #expect(SonyAdvertisement.isSwitchOn(Data([3, 0, 0, 0])) == false)
        #expect(SonyAdvertisement.isSwitchOn(Data([3])) == nil)
    }
}
