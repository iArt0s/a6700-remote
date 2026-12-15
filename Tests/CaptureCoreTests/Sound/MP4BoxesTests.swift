@preconcurrency import AVFoundation
import Foundation
import Testing

@testable import CaptureCore

struct MP4BoxesTests {
    private func moov(of url: URL) throws -> (box: MP4Box, bytes: Data) {
        let box = try #require(try MP4Boxes.top(in: url).first { $0.type == "moov" })
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: box.offset)
        return (box, try #require(try handle.read(upToCount: Int(box.size))))
    }

    @Test(arguments: [false, true])
    func roundTripsUntouched(moovFirst: Bool) async throws {
        let url = try await MP4Fixture.make(sound: [Float](repeating: 0.1, count: 48_000), moovFirst: moovFirst)
        defer { try? FileManager.default.removeItem(at: url) }
        let top = try MP4Boxes.top(in: url)
        #expect(top.map(\.type).contains("mdat"))
        let size = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64)
        #expect(top.reduce(0) { $0 + $1.size } == size)
        let (_, bytes) = try moov(of: url)
        let traks = try SoundTrackEdit.traks(in: bytes)
        #expect(traks.map(\.handler).sorted() == ["meta", "soun", "vide"])
    }

    @Test func noSoundTrackThrows() async throws {
        let url = try await MP4Fixture.make(sound: [Float](repeating: 0.1, count: 48_000))
        defer { try? FileManager.default.removeItem(at: url) }
        var (_, bytes) = try moov(of: url)
        // Rename the sound handler so no track is sound.
        let range = try #require(bytes.firstRange(of: Data("soun".utf8)))
        bytes.replaceSubrange(range, with: Data("xxxx".utf8))
        #expect(throws: SoundTrackEdit.Failure.noSoundTrack) {
            try SoundTrackEdit.rewrite(moov: bytes, chunks: [], sampleRate: 48_000, channels: 2, bits: 24)
        }
    }

    @Test(arguments: [false, true])
    func rewritesSoundOnly(moovFirst: Bool) async throws {
        let url = try await MP4Fixture.make(sound: [Float](repeating: 0.1, count: 96_000), moovFirst: moovFirst)
        defer { try? FileManager.default.removeItem(at: url) }
        let (box, old) = try moov(of: url)
        let duration = try SoundTrackEdit.soundDuration(in: old)
        #expect(duration.seconds == 2)

        // New sound: 2 s of 24-bit stereo in two chunks after the end of the file.
        let frames = 96_000
        let handle = try FileHandle(forUpdating: url)
        let end = try handle.seekToEnd()
        let header = MP4Boxes.mdatHeader(payload: UInt64(frames * 6))
        try handle.write(contentsOf: header)
        try handle.write(contentsOf: Data(count: frames * 6))
        let first = end + UInt64(header.count)
        let chunks = [
            SoundChunk(offset: first, frames: 48_000), SoundChunk(offset: first + 48_000 * 6, frames: 48_000),
        ]
        let new = try SoundTrackEdit.rewrite(moov: old, chunks: chunks, sampleRate: 48_000, channels: 2, bits: 24)
        try handle.write(contentsOf: new)
        try handle.seek(toOffset: box.offset + 4)
        try handle.write(contentsOf: Data("free".utf8))
        try handle.close()

        let before = try SoundTrackEdit.traks(in: old).filter { $0.handler != "soun" }
        let after = try SoundTrackEdit.traks(in: new).filter { $0.handler != "soun" }
        #expect(before.map(\.bytes) == after.map(\.bytes))

        let asset = AVURLAsset(url: url)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        #expect(sounds.count == 1)
        let format = try #require(try await sounds[0].load(.formatDescriptions).first)
        let stream = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee)
        #expect(stream.mBitsPerChannel == 24)
        #expect(stream.mSampleRate == 48_000)
        #expect(stream.mChannelsPerFrame == 2)
        #expect(try await sounds[0].load(.timeRange).duration.seconds == 2)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .metadata).count == 1)
        // The sound can be read back.
        let read = try await SoundReader.mono(url: url, from: 0, seconds: 2)
        #expect(read.count == frames)
    }
}
