import Foundation
import Testing

@testable import CaptureCore

struct MicPairingTests {
    private func wav(_ name: String, _ duration: Double) -> MicCandidate {
        let url = URL(fileURLWithPath: "/clips/\(name)_mic.wav")
        return MicCandidate(url: url, start: MicFile.date(fromName: url.lastPathComponent)!, duration: duration)
    }

    private let clipStart = ClipFile.date(fromName: "2026-12-15_20-33-30_C0022.MP4")!

    @Test func parsesNames() {
        let utc = TimeZone(identifier: "UTC")!
        let parts = Calendar(identifier: .gregorian).dateComponents(in: utc, from: clipStart)
        #expect([parts.hour, parts.minute, parts.second] == [20, 33, 30])
        #expect(MicFile.date(fromName: "2026-12-15_20-45-37_mic.wav")!.timeIntervalSince(clipStart) == 727)
        #expect(MicFile.date(fromName: "2026-12-15_20-45-37_mic-2.wav")!.timeIntervalSince(clipStart) == 727)
        #expect(MicFile.date(fromName: "holiday.wav") == nil)
        #expect(ClipFile.date(fromName: "C0022.MP4") == nil)
    }

    @Test func prefersLearnedClockOffset() {
        let right = wav("2026-12-15_20-45-37", 5.75)
        let near = wav("2026-12-15_20-34-00", 5.5)
        let proposed = MicPairing.propose(
            clipStart: clipStart, clipDuration: 5.28, candidates: [near, right], clockOffset: 727)
        #expect(proposed.first == right)
        let unknown = MicPairing.propose(
            clipStart: clipStart, clipDuration: 5.28, candidates: [right, near], clockOffset: nil)
        #expect(unknown.first == near)
    }

    @Test func durationRule() {
        let short = wav("2026-12-15_20-45-30", 3)
        let long = wav("2026-12-15_20-45-31", 15.5)
        let fits = wav("2026-12-15_20-45-32", 6)
        let proposed = MicPairing.propose(
            clipStart: clipStart, clipDuration: 5.28, candidates: [short, long, fits], clockOffset: nil)
        #expect(proposed == [fits])
    }

    @Test func withinAnHour() {
        let late = wav("2026-12-15_21-40-00", 5.5)
        #expect(
            MicPairing.propose(clipStart: clipStart, clipDuration: 5.28, candidates: [late], clockOffset: nil).isEmpty)
    }

    @Test func clockOffsetIsMedianOfLastFive() {
        #expect(MicPairing.clockOffset(from: []) == nil)
        #expect(MicPairing.clockOffset(from: [0, 0, 0, 727, 726, 728, 900]) == 727)
    }
}
