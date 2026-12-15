@preconcurrency import AVFoundation
import Darwin
import Foundation
import os

/// Makes `<clip>_mic.MP4`: the clip as it is, with the microphone's sound as
/// its only sound.  The original is never written.  The work happens in a
/// `.partial` file that only gets its name once it's checked.
public final class SoundMerge: @unchecked Sendable {
    public enum Failure: Error, Equatable {
        case noSpace
        case noSoundTrack
        case check(String)
    }

    /// The new sound: 48 kHz stereo, 24-bit.
    static let rate = 48_000.0
    static let channels = 2
    static let bytesPerFrame = 6

    public let clip: URL
    public let mic: URL
    public let sync: SyncResult

    private struct State {
        var progress = 0.0
        var isPaused = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(clip: URL, mic: URL, sync: SyncResult) {
        self.clip = clip
        self.mic = mic
        self.sync = sync
    }

    /// From 0 to 1.
    public var progress: Double { state.withLock(\.progress) }
    public var isPaused: Bool { state.withLock(\.isPaused) }
    public func pause() { state.withLock { $0.isPaused = true } }
    public func resume() { state.withLock { $0.isPaused = false } }

    /// `<stem>_mic.<extension>` beside the clip; `run` adds `-2`, `-3`… if taken.
    public static func outputURL(for clip: URL, number: Int = 1) -> URL {
        let stem = clip.deletingPathExtension().lastPathComponent + "_mic" + (number > 1 ? "-\(number)" : "")
        return clip.deletingLastPathComponent().appending(path: stem + "." + clip.pathExtension)
    }

    /// Cancel the task to stop; the `.partial` is removed.
    public func run() async throws -> URL {
        let partial = URL(fileURLWithPath: Self.outputURL(for: clip).path + ".partial")
        do {
            let url = try await make(partial)
            return url
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    private func make(_ partial: URL) async throws -> URL {
        let original = try readMoov(of: clip)
        let duration: TrackDuration
        do { duration = try SoundTrackEdit.soundDuration(in: original.bytes) } catch SoundTrackEdit.Failure.noSoundTrack {
            throw Failure.noSoundTrack
        }
        let frames = Int((duration.seconds * Self.rate).rounded())
        let soundBytes = UInt64(frames * Self.bytesPerFrame)

        try? FileManager.default.removeItem(at: partial)
        let clipSize = try size(of: clip)
        let cloned = clonefile(clip.path, partial.path, 0) == 0
        try checkSpace(soundBytes + 16 + UInt64(original.bytes.count) + 1_048_576 + (cloned ? 0 : clipSize))
        if !cloned { try FileManager.default.copyItem(at: clip, to: partial) }
        try await waitWhilePaused()

        let handle = try FileHandle(forUpdating: partial)
        defer { try? handle.close() }
        try closeOpenEndedBox(in: partial, handle: handle)
        let trailing = try MP4Boxes.top(in: partial).filter {
            $0.offset > original.box.offset && !["mdat", "free", "skip"].contains($0.type)
        }
        let start = try handle.seekToEnd()
        let header = MP4Boxes.mdatHeader(payload: soundBytes)
        try handle.write(contentsOf: header)

        var chunks: [SoundChunk] = []
        var offset = start + UInt64(header.count)
        let source = try MicSound(url: mic, sync: sync, rate: Self.rate)
        var written = 0
        while written < frames {
            try await waitWhilePaused()
            try Task.checkCancellation()
            let count = min(Int(Self.rate), frames - written)
            let bytes = try source.next(count)
            try handle.write(contentsOf: bytes)
            chunks.append(SoundChunk(offset: offset, frames: UInt32(count)))
            offset += UInt64(bytes.count)
            written += count
            let done = Double(written) / Double(max(frames, 1)) * 0.98
            state.withLock { $0.progress = done }
        }

        let moov = try SoundTrackEdit.rewrite(
            moov: original.bytes, chunks: chunks, sampleRate: UInt32(Self.rate), channels: UInt16(Self.channels),
            bits: 24)
        try handle.write(contentsOf: moov)
        // Boxes that followed the old `moov` (Sony's XML `meta`) follow the
        // new one, byte for byte: macOS can't read that `meta` before a `moov`.
        for box in trailing { try handle.write(contentsOf: try read(box, from: clip)) }
        for box in [original.box] + trailing {
            try handle.seek(toOffset: box.offset + 4)
            try handle.write(contentsOf: Data("free".utf8))
        }
        try handle.synchronize()
        try handle.close()

        try await check(partial, against: original.bytes, duration: duration)
        let output = try moveToFreeName(partial)
        let dates = try FileManager.default.attributesOfItem(atPath: clip.path)
        try? FileManager.default.setAttributes(
            [.creationDate: dates[.creationDate] as Any, .modificationDate: dates[.modificationDate] as Any]
                .filter { !($0.value is NSNull) }, ofItemAtPath: output.path)
        state.withLock { $0.progress = 1 }
        return output
    }

    private func waitWhilePaused() async throws {
        while isPaused { try await Task.sleep(for: .milliseconds(50)) }
    }

    private func readMoov(of url: URL) throws -> (box: MP4Box, bytes: Data) {
        let moovs = try MP4Boxes.top(in: url).filter { $0.type == "moov" }
        guard moovs.count == 1, let box = moovs.first else { throw MP4Boxes.Failure.malformed }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: box.offset)
        guard let bytes = try handle.read(upToCount: Int(box.size)), bytes.count == Int(box.size) else {
            throw MP4Boxes.Failure.malformed
        }
        return (box, bytes)
    }

    private func read(_ box: MP4Box, from url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: box.offset)
        guard let bytes = try handle.read(upToCount: Int(box.size)), bytes.count == Int(box.size) else {
            throw MP4Boxes.Failure.malformed
        }
        return bytes
    }

    /// A last box "to the end of the file" would swallow what's appended:
    /// give it its real size.
    private func closeOpenEndedBox(in url: URL, handle: FileHandle) throws {
        guard let last = try MP4Boxes.top(in: url).last else { throw MP4Boxes.Failure.malformed }
        try handle.seek(toOffset: last.offset)
        guard let head = try handle.read(upToCount: 4), head.bigEndian32(at: 0) == 0 else { return }
        guard last.size <= UInt64(UInt32.max) else { throw MP4Boxes.Failure.malformed }
        var size = Data()
        size.appendBigEndian(UInt32(last.size))
        try handle.seek(toOffset: last.offset)
        try handle.write(contentsOf: size)
    }

    private func check(_ url: URL, against original: Data, duration: TrackDuration) async throws {
        let written = try readMoov(of: url).bytes
        let before = try SoundTrackEdit.traks(in: original).filter { $0.handler != "soun" }.map(\.bytes)
        let after = try SoundTrackEdit.traks(in: written).filter { $0.handler != "soun" }.map(\.bytes)
        guard before == after else { throw Failure.check("other tracks changed") }
        let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        guard sounds.count == 1 else { throw Failure.check("\(sounds.count) sound tracks") }
        guard let format = try await sounds[0].load(.formatDescriptions).first,
            CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mBitsPerChannel == 24
        else { throw Failure.check("sound isn't 24-bit") }
        let length = try await sounds[0].load(.timeRange).duration.seconds
        guard abs(length - duration.seconds) < 0.001 else {
            throw Failure.check("sound is \(length) s, the clip's \(duration.seconds) s")
        }
    }

    private func moveToFreeName(_ partial: URL) throws -> URL {
        var number = 1
        while true {
            let url = Self.outputURL(for: clip, number: number)
            do {
                // moveItem never replaces an existing file.
                try FileManager.default.moveItem(at: partial, to: url)
                return url
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }

    private func size(of url: URL) throws -> UInt64 {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
    }

    private func checkSpace(_ needed: UInt64) throws {
        let values = try clip.deletingLastPathComponent().resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey
        ])
        if let free = values.volumeAvailableCapacityForImportantUsage, free < Int64(needed) { throw Failure.noSpace }
    }
}

/// The microphone's sound as the clip hears it: 48 kHz stereo, shifted by
/// the offset, stretched by the drift, silence where there is none.
///
/// One merge uses it from one task. `@unchecked Sendable` only because
/// newer SDKs mark AVAudioConverter's input block `@Sendable`, though the
/// converter calls it synchronously inside `convert`.
final class MicSound: @unchecked Sendable {
    private let file: AVAudioFile
    private let converter: AVAudioConverter?
    private let input: AVAudioPCMBuffer
    private let output: AVAudioFormat
    private var silenceFirst: Int
    private var ended = false

    init(url: URL, sync: SyncResult, rate: Double) throws {
        file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        let channels = source.channelCount
        // Declaring a slightly different rate stretches the sound by the drift.
        guard
            let declared = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: source.sampleRate * (1 + sync.driftPPM / 1e6),
                channels: channels, interleaved: false),
            let output = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false),
            let input = AVAudioPCMBuffer(pcmFormat: declared, frameCapacity: 8_192)
        else { throw SoundReader.Failure.unreadable }
        self.output = output
        self.input = input
        converter = AVAudioConverter(from: declared, to: output)
        if sync.offset >= 0 {
            silenceFirst = 0
            let start = AVAudioFramePosition((sync.offset * source.sampleRate).rounded())
            if start >= file.length { ended = true } else { file.framePosition = start }
        } else {
            silenceFirst = Int((-sync.offset * rate).rounded())
        }
    }

    /// The next `frames` frames as 24-bit little-endian interleaved stereo.
    func next(_ frames: Int) throws -> Data {
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        let quiet = min(silenceFirst, frames)
        silenceFirst -= quiet
        var filled = quiet
        while filled < frames, !ended {
            let wanted = AVAudioFrameCount(frames - filled)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: wanted) else { break }
            try convert(into: buffer)
            let got = Int(buffer.frameLength)
            if got == 0 { break }
            let data = buffer.floatChannelData!
            left.withUnsafeMutableBufferPointer { $0.baseAddress!.advanced(by: filled).update(from: data[0], count: got) }
            right.withUnsafeMutableBufferPointer {
                $0.baseAddress!.advanced(by: filled).update(from: data[buffer.format.channelCount > 1 ? 1 : 0], count: got)
            }
            filled += got
        }
        return Self.pack(left, right)
    }

    private func convert(into buffer: AVAudioPCMBuffer) throws {
        guard let converter else { throw SoundReader.Failure.unreadable }
        var failure: NSError?
        let status = converter.convert(to: buffer, error: &failure) { [self] count, status in
            guard !ended else {
                status.pointee = .endOfStream
                return nil
            }
            do {
                let read = try readInput(min(count, input.frameCapacity))
                if read == 0 {
                    ended = true
                    status.pointee = .endOfStream
                    return nil
                }
                status.pointee = .haveData
                return input
            } catch {
                ended = true
                status.pointee = .endOfStream
                return nil
            }
        }
        if status == .error { throw failure ?? SoundReader.Failure.unreadable }
        if status == .endOfStream { ended = true }
    }

    /// Reads from the file into `input`, whose rate is only declared differently.
    private func readInput(_ count: AVAudioFrameCount) throws -> AVAudioFrameCount {
        guard let raw = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return 0 }
        try file.read(into: raw, frameCount: count)
        let frames = raw.frameLength
        for channel in 0..<Int(file.processingFormat.channelCount) {
            input.floatChannelData![channel].update(from: raw.floatChannelData![channel], count: Int(frames))
        }
        input.frameLength = frames
        return frames
    }

    static func pack(_ left: [Float], _ right: [Float]) -> Data {
        var bytes = Data(count: left.count * 6)
        bytes.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: UInt8.self)
            func put(_ sample: Float, at: Int) {
                let value = Int32((max(-1, min(1, sample)) * 8_388_607).rounded())
                out[at] = UInt8(truncatingIfNeeded: value)
                out[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
                out[at + 2] = UInt8(truncatingIfNeeded: value >> 16)
            }
            for index in left.indices {
                put(left[index], at: index * 6)
                put(right[index], at: index * 6 + 3)
            }
        }
        return bytes
    }
}
