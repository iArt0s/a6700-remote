import Foundation
import Testing

@testable import CaptureCore

/// On real files, only when asked: `MIC_MERGE_CLIP=… MIC_MERGE_WAV=… swift test --filter RealPairTests`.
struct RealPairTests {
    static let clip = ProcessInfo.processInfo.environment["MIC_MERGE_CLIP"]
    static let wav = ProcessInfo.processInfo.environment["MIC_MERGE_WAV"]

    @Test(.enabled(if: clip != nil && wav != nil))
    func mergesRealPair() async throws {
        let clip = URL(fileURLWithPath: Self.clip!)
        let wav = URL(fileURLWithPath: Self.wav!)
        let started = ContinuousClock.now
        let sync = try await SoundSync.measure(clip: clip, mic: wav)
        print("sync: offset \(sync.offset) s, drift \(sync.driftPPM) ppm, sure \(sync.isSure)")
        for window in sync.windows { print("  window at \(window.at): \(window.lag) peak \(window.peak) / \(window.runnerUp)") }
        let measured = ContinuousClock.now
        if ProcessInfo.processInfo.environment["MIC_MERGE_MEASURE_ONLY"] != nil { return }
        let output = try await SoundMerge(clip: clip, mic: wav, sync: sync).run()
        print("measured in \(measured - started), merged in \(ContinuousClock.now - measured): \(output.path)")
    }
}

/// Builds the file like `SoundMerge` but keeps it unchecked, for looking at.
struct RealPairDebug {
    static let out = ProcessInfo.processInfo.environment["MIC_MERGE_DEBUG_OUT"]

    @Test(.enabled(if: RealPairTests.clip != nil && RealPairTests.wav != nil && out != nil))
    func buildsUnchecked() async throws {
        let clip = URL(fileURLWithPath: RealPairTests.clip!)
        let wav = URL(fileURLWithPath: RealPairTests.wav!)
        let out = URL(fileURLWithPath: Self.out!)
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.copyItem(at: clip, to: out)
        let moovBox = try #require(try MP4Boxes.top(in: out).first { $0.type == "moov" })
        let handle = try FileHandle(forUpdating: out)
        try handle.seek(toOffset: moovBox.offset)
        let moov = try #require(try handle.read(upToCount: Int(moovBox.size)))
        let duration = try SoundTrackEdit.soundDuration(in: moov)
        let frames = Int((duration.seconds * 48_000).rounded())
        let start = try handle.seekToEnd()
        let header = MP4Boxes.mdatHeader(payload: UInt64(frames * 6))
        try handle.write(contentsOf: header)
        let sound = try MicSound(url: wav, sync: SyncResult(offset: 0.434, driftPPM: 0, isSure: true, windows: []), rate: 48_000)
        try handle.write(contentsOf: try sound.next(frames))
        let new = try SoundTrackEdit.rewrite(
            moov: moov, chunks: [SoundChunk(offset: start + 16, frames: UInt32(frames))], sampleRate: 48_000,
            channels: 2, bits: 24)
        try handle.write(contentsOf: new)
        try handle.seek(toOffset: moovBox.offset + 4)
        try handle.write(contentsOf: Data("free".utf8))
        try handle.close()
        print("duration \(duration.value)/\(duration.timescale), frames \(frames)")
    }
}

/// Prints how the match falls off around the peak, for tuning.
struct RealPairLobe {
    @Test(.enabled(if: RealPairTests.clip != nil && RealPairTests.wav != nil && ProcessInfo.processInfo.environment["MIC_MERGE_LOBE"] != nil))
    func lobeProfile() async throws {
        let clipURL = URL(fileURLWithPath: RealPairTests.clip!)
        let micURL = URL(fileURLWithPath: RealPairTests.wav!)
        let length = min(30, try await SoundReader.duration(url: clipURL))
        let micLength = min(length + 12, try await SoundReader.duration(url: micURL))
        let clip = try await SoundReader.mono(url: clipURL, from: 0, seconds: length)
        let mic = try await SoundReader.mono(url: micURL, from: 0, seconds: micLength)
        for away in [20, 50, 100, 150, 200, 300, 500] {
            let w = SoundSync.lag(clip: clip, mic: mic, rate: 48_000, range: -2...10, away: away)
            print("away \(away) ms: lag \(w.lag) peak \(w.peak) runnerUp \(w.runnerUp)")
        }
    }
}
