import AVFAudio
import Foundation
import Testing

@testable import CaptureCore

/// Bursts of noise at changing loudness, like speech in a room.
struct Bursts {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(Int64(bitPattern: state >> 11) % 2_000_000) / 1_000_000 - 1
    }

    /// `seconds` of sound at `rate`; `longest` is the longest burst.
    mutating func sound(seconds: Double, rate: Double = 48_000, longest: Double = 0.3) -> [Float] {
        var samples: [Float] = []
        let count = Int(seconds * rate)
        samples.reserveCapacity(count)
        while samples.count < count {
            let length = Int((0.05 + (longest - 0.05) * Double(abs(next()))) * rate)
            let loudness = abs(next()) < 0.3 ? 0.02 : abs(next())
            for _ in 0..<length where samples.count < count { samples.append(next() * loudness) }
        }
        return samples
    }
}

struct SoundSyncTests {
    private let rate = 48_000.0

    /// The same sound heard by a second microphone: quieter, with its own hiss.
    private func heardAgain(_ sound: [Float], seed: UInt64) -> [Float] {
        var hiss = Bursts(seed: seed)
        return sound.map { $0 * 0.5 + hiss.next() * 0.01 }
    }

    @Test func findsMicStartingBefore() {
        var bursts = Bursts(seed: 1)
        let clip = bursts.sound(seconds: 20)
        let mic = bursts.sound(seconds: 1.5) + heardAgain(clip, seed: 2)
        let window = SoundSync.lag(clip: clip, mic: mic, rate: rate, range: -2...10)
        #expect(abs(window.lag - 1.5) < 0.002)
        #expect(window.isSure)
    }

    /// Long sounds make a wide peak; its own slope isn't a second match
    /// (C0023, 2026-12-15: 0.72 at the peak, 0.63 just 20 ms away).
    @Test func widePeakIsSure() {
        var bursts = Bursts(seed: 9)
        let clip = bursts.sound(seconds: 20, longest: 0.8)
        let mic = bursts.sound(seconds: 0.4, longest: 0.8) + heardAgain(clip, seed: 10)
        let window = SoundSync.lag(clip: clip, mic: mic, rate: rate, range: -2...10)
        #expect(abs(window.lag - 0.4) < 0.003)
        #expect(window.isSure)
    }

    @Test func findsMicStartingAfter() {
        var bursts = Bursts(seed: 3)
        let clip = bursts.sound(seconds: 20)
        let mic = Array(heardAgain(clip, seed: 4).dropFirst(Int(0.3 * rate)))
        let window = SoundSync.lag(clip: clip, mic: mic, rate: rate, range: -2...10)
        #expect(abs(window.lag + 0.3) < 0.002)
        #expect(window.isSure)
    }

    @Test func silenceIsNotSure() {
        var hiss = Bursts(seed: 5)
        let clip = (0..<Int(5 * rate)).map { _ in hiss.next() * 0.001 }
        let mic = (0..<Int(6 * rate)).map { _ in hiss.next() * 0.001 }
        let window = SoundSync.lag(clip: clip, mic: mic, rate: rate, range: -2...10)
        #expect(!window.isSure)
        #expect(!SoundSync.combine([window], clipDuration: 5).isSure)
    }

    private func sure(at: Double, lag: Double) -> SyncWindow {
        SyncWindow(at: at, lag: lag, peak: 0.7, runnerUp: 0.5)
    }

    /// C0021, 2026-12-07: 464, 466 and 468 ms at 0, 120 and 230 s.
    @Test func driftFromThreeWindows() {
        let result = SoundSync.combine(
            [sure(at: 0, lag: 0.464), sure(at: 120, lag: 0.466), sure(at: 230, lag: 0.468)], clipDuration: 264)
        #expect(result.isSure)
        #expect(abs(result.driftPPM - 17.4) < 1)
        #expect(abs(result.offset - 0.464) < 0.0005)
    }

    @Test func noDriftUnderTwoMinutes() {
        let result = SoundSync.combine(
            [sure(at: 0, lag: 0.464), sure(at: 30, lag: 0.466), sure(at: 60, lag: 0.468)], clipDuration: 90)
        #expect(result.driftPPM == 0)
        #expect(result.isSure)
    }

    @Test func outlierWindowNotSure() {
        let result = SoundSync.combine(
            [sure(at: 0, lag: 0.464), sure(at: 120, lag: 0.566), sure(at: 230, lag: 0.468)], clipDuration: 264)
        #expect(!result.isSure)
    }

    /// An hour-long clip with a silent end: drift from the two sure stretches,
    /// or the end would be more than a frame off.
    @Test func driftFromTwoWindowsOnLongClip() {
        let weak = SyncWindow(at: 3_570, lag: 7.1, peak: 0.12, runnerUp: 0.11)
        let result = SoundSync.combine(
            [sure(at: 0, lag: 0.464), sure(at: 1_785, lag: 0.464 + 0.0000174 * 1_785), weak], clipDuration: 3_600)
        #expect(result.isSure)
        #expect(abs(result.driftPPM - 17.4) < 0.5)
        #expect(abs(result.micTime(at: 3_600) - 3_600 - (0.464 + 0.0000174 * 3_600)) < 0.002)
    }

    @Test func weakWindowIsLeftOut() {
        let weak = SyncWindow(at: 120, lag: 3.2, peak: 0.12, runnerUp: 0.11)
        let result = SoundSync.combine([sure(at: 0, lag: 0.464), weak, sure(at: 230, lag: 0.468)], clipDuration: 264)
        #expect(result.isSure)
        #expect(abs(result.offset - 0.464) < 0.003)
    }

    @Test func measuresFiles() async throws {
        var bursts = Bursts(seed: 7)
        let clipSound = bursts.sound(seconds: 12)
        let micSound = bursts.sound(seconds: 0.7) + heardAgain(clipSound, seed: 8) + bursts.sound(seconds: 1)
        let clip = try SoundFixture.wav(clipSound, rate: rate, channels: 2)
        let mic = try SoundFixture.wav(micSound, rate: rate, channels: 1)
        defer { [clip, mic].forEach { try? FileManager.default.removeItem(at: $0) } }
        #expect(abs(try await SoundReader.duration(url: clip) - 12) < 0.001)
        let result = try await SoundSync.measure(clip: clip, mic: mic)
        #expect(result.isSure)
        #expect(abs(result.offset - 0.7) < 0.002)
        #expect(result.driftPPM == 0)
    }
}

/// Sound files made in a test.
enum SoundFixture {
    /// A 32-bit float WAV, the same sound in every channel.
    static func wav(_ samples: [Float], rate: Double, channels: AVAudioChannelCount) throws -> URL {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for channel in 0..<Int(channels) {
            samples.withUnsafeBufferPointer { source in
                buffer.floatChannelData![channel].update(from: source.baseAddress!, count: samples.count)
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }
}
