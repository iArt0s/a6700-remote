@preconcurrency import AVFoundation
import Foundation
import Testing

@testable import CaptureCore

struct SoundMergeTests {
    private func sync(_ offset: Double) -> SyncResult {
        SyncResult(offset: offset, driftPPM: 0, isSure: true, windows: [])
    }

    /// Silence with one loud stretch from `from` to `to` seconds.
    private func step(seconds: Double, from: Double, to: Double, rate: Double = 48_000) -> [Float] {
        (0..<Int(seconds * rate)).map { index in
            let t = Double(index) / rate
            return t >= from && t < to ? 0.8 : 0
        }
    }

    private func moov(of url: URL) throws -> Data {
        let boxes = try MP4Boxes.top(in: url).filter { $0.type == "moov" }
        let box = try #require(boxes.count == 1 ? boxes.first : nil)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: box.offset)
        return try #require(try handle.read(upToCount: Int(box.size)))
    }

    private func loud(_ samples: [Float]) -> (first: Int, last: Int)? {
        guard let first = samples.firstIndex(where: { abs($0) > 0.3 }),
            let last = samples.lastIndex(where: { abs($0) > 0.3 })
        else { return nil }
        return (first, last)
    }

    private func cleanUp(_ urls: URL...) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: SoundMerge.outputURL(for: url))
        }
    }

    @Test func mergesKeepingOtherTracks() async throws {
        let clip = try await MP4Fixture.make(sound: [Float](repeating: 0.05, count: 96_000))
        let mic = try SoundFixture.wav(step(seconds: 3, from: 0.5, to: 1.0), rate: 48_000, channels: 2)
        defer { cleanUp(clip, mic) }
        let output = try await SoundMerge(clip: clip, mic: mic, sync: sync(0.5)).run()
        #expect(output.lastPathComponent == clip.deletingPathExtension().lastPathComponent + "_mic.MP4")

        let before = try SoundTrackEdit.traks(in: try moov(of: clip)).filter { $0.handler != "soun" }
        let after = try SoundTrackEdit.traks(in: try moov(of: output)).filter { $0.handler != "soun" }
        #expect(before.map(\.bytes) == after.map(\.bytes))

        let sounds = try await AVURLAsset(url: output).loadTracks(withMediaType: .audio)
        #expect(sounds.count == 1)
        let format = try #require(try await sounds[0].load(.formatDescriptions).first)
        #expect(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mBitsPerChannel == 24)
        #expect(try await sounds[0].load(.timeRange).duration.seconds == 2)

        let heard = try await SoundReader.mono(url: output, from: 0, seconds: 2)
        let stretch = try #require(loud(heard))
        #expect(stretch.first <= 48)
        #expect(abs(stretch.last - 24_000) <= 48)
        #expect(!FileManager.default.fileExists(atPath: output.path + ".partial"))
    }

    @Test func monoAndOtherRates() async throws {
        let clip = try await MP4Fixture.make(sound: [Float](repeating: 0.05, count: 96_000), withMetadata: false)
        let mic = try SoundFixture.wav(
            step(seconds: 3, from: 1.0, to: 1.5, rate: 44_100), rate: 44_100, channels: 1)
        defer { cleanUp(clip, mic) }
        let output = try await SoundMerge(clip: clip, mic: mic, sync: sync(0.5)).run()
        let heard = try await SoundReader.mono(url: output, from: 0, seconds: 2)
        #expect(heard.count == 96_000)
        let stretch = try #require(loud(heard))
        #expect(abs(stretch.first - 24_000) <= 48)
    }

    @Test func padsShortWav() async throws {
        let clip = try await MP4Fixture.make(sound: [Float](repeating: 0.05, count: 96_000), withMetadata: false)
        let mic = try SoundFixture.wav(step(seconds: 1, from: 0, to: 1), rate: 48_000, channels: 2)
        defer { cleanUp(clip, mic) }
        // The microphone started 0.3 s after the clip and stopped at 1.3 s.
        let output = try await SoundMerge(clip: clip, mic: mic, sync: sync(-0.3)).run()
        let heard = try await SoundReader.mono(url: output, from: 0, seconds: 2)
        #expect(heard.count == 96_000)
        let stretch = try #require(loud(heard))
        #expect(abs(stretch.first - 14_400) <= 48)
        #expect(abs(stretch.last - 62_400) <= 48)
    }

    @Test func stopRemovesPartial() async throws {
        let clip = try await MP4Fixture.make(sound: [Float](repeating: 0.05, count: 96_000), withMetadata: false)
        let mic = try SoundFixture.wav(step(seconds: 3, from: 0, to: 1), rate: 48_000, channels: 2)
        defer { cleanUp(clip, mic) }
        let merge = SoundMerge(clip: clip, mic: mic, sync: sync(0))
        merge.pause()
        let task = Task { try await merge.run() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(merge.isPaused)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let output = SoundMerge.outputURL(for: clip)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: output.path + ".partial"))
    }

    @Test func neverOverwrites() async throws {
        let clip = try await MP4Fixture.make(sound: [Float](repeating: 0.05, count: 48_000), withMetadata: false)
        let mic = try SoundFixture.wav(step(seconds: 2, from: 0, to: 1), rate: 48_000, channels: 2)
        let taken = SoundMerge.outputURL(for: clip)
        try Data("keep".utf8).write(to: taken)
        defer { cleanUp(clip, mic) }
        let second = clip.deletingLastPathComponent().appending(
            path: clip.deletingPathExtension().lastPathComponent + "_mic-2.MP4")
        defer { try? FileManager.default.removeItem(at: second) }
        let output = try await SoundMerge(clip: clip, mic: mic, sync: sync(0)).run()
        #expect(output == second)
        #expect(try Data(contentsOf: taken) == Data("keep".utf8))
    }

    @Test func originalIsUntouched() async throws {
        let clip = try await MP4Fixture.make(sound: [Float](repeating: 0.05, count: 48_000))
        let mic = try SoundFixture.wav(step(seconds: 2, from: 0, to: 1), rate: 48_000, channels: 2)
        defer { cleanUp(clip, mic) }
        let original = try Data(contentsOf: clip)
        _ = try await SoundMerge(clip: clip, mic: mic, sync: sync(0)).run()
        #expect(try Data(contentsOf: clip) == original)
    }

    @Test func mergesWhenIndexComesFirst() async throws {
        let clip = try await MP4Fixture.make(sound: [Float](repeating: 0.05, count: 48_000), moovFirst: true)
        let mic = try SoundFixture.wav(step(seconds: 2, from: 0, to: 0.5), rate: 48_000, channels: 2)
        defer { cleanUp(clip, mic) }
        #expect(try MP4Boxes.top(in: clip).firstIndex { $0.type == "moov" }! < MP4Boxes.top(in: clip).firstIndex { $0.type == "mdat" }!)
        let output = try await SoundMerge(clip: clip, mic: mic, sync: sync(0)).run()
        let heard = try await SoundReader.mono(url: output, from: 0, seconds: 1)
        let stretch = try #require(loud(heard))
        #expect(stretch.first <= 48)
        #expect(abs(stretch.last - 24_000) <= 48)
        #expect(try await AVURLAsset(url: output).loadTracks(withMediaType: .video).count == 1)
    }

    /// Sony puts an XML `meta` box after `moov`; macOS can't read it when a
    /// `moov` comes after it, so it must follow the new `moov`, unchanged.
    @Test func keepsTrailingBoxesAfterIndex() async throws {
        let clip = try await MP4Fixture.make(sound: [Float](repeating: 0.05, count: 48_000))
        let mic = try SoundFixture.wav(step(seconds: 2, from: 0, to: 0.5), rate: 48_000, channels: 2)
        defer { cleanUp(clip, mic) }
        var xml = Data([0, 0, 0, 0])
        xml.append(MP4Boxes.box("hdlr", Data(count: 8) + Data("nrtm".utf8) + Data(count: 13)))
        xml.append(MP4Boxes.box("xml ", Data(count: 4) + Data("<NonRealTimeMeta/>".utf8)))
        let meta = MP4Boxes.box("meta", xml)
        let handle = try FileHandle(forUpdating: clip)
        try handle.seekToEnd()
        try handle.write(contentsOf: meta)
        try handle.close()
        #expect(try MP4Boxes.top(in: clip).last?.type == "meta")

        let output = try await SoundMerge(clip: clip, mic: mic, sync: sync(0)).run()
        let top = try MP4Boxes.top(in: output)
        let moovIndex = try #require(top.firstIndex { $0.type == "moov" })
        let metas = top.filter { $0.type == "meta" }
        #expect(metas.count == 1)
        let kept = try #require(metas.first)
        #expect(top.firstIndex { $0 == kept }! > moovIndex)
        let file = try Data(contentsOf: output)
        #expect(file.subdata(in: Int(kept.offset)..<Int(kept.end)) == meta)
        #expect(try await AVURLAsset(url: output).loadTracks(withMediaType: .audio).count == 1)
    }
}
