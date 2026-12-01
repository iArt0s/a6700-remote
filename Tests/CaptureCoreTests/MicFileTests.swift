import Foundation
import Testing

@testable import CaptureCore

struct MicFileTests {
    @Test func picksTheBestMixableFormat() {
        // What the FIFINE K658D lists.
        let fifine = [
            MicFormat(sampleRate: 48_000, channels: 2, bits: 16), MicFormat(sampleRate: 44_100, channels: 2, bits: 16),
            MicFormat(sampleRate: 96_000, channels: 2, bits: 16, isMixable: false),
        ]
        #expect(MicFormat.best(of: fifine) == 0)
        let builtIn = [96_000.0, 88_200, 48_000].map { MicFormat(sampleRate: $0, channels: 1, bits: 32) }
        #expect(MicFormat.best(of: builtIn) == 0)
        #expect(MicFormat.best(of: []) == nil)
    }

    @Test func namesByTheClockAndNeverReusesAName() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let date = Date(timeIntervalSince1970: 1_795_991_352)
        let utc = try #require(TimeZone(identifier: "UTC"))
        let first = MicFile.url(in: folder, startedAt: date, timeZone: utc)
        #expect(first.lastPathComponent == "2026-11-29_22-29-12_mic.wav")
        try Data([1]).write(to: first)
        let second = MicFile.url(in: folder, startedAt: date, timeZone: utc)
        #expect(second.lastPathComponent == "2026-11-29_22-29-12_mic-2.wav")
    }
}
