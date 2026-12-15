@preconcurrency import AVFoundation
import Foundation

/// Reads the sound of a clip or a WAV for comparing.
public enum SoundReader {
    public enum Failure: Error, Equatable { case noSound, unreadable }

    /// The first sound track's length in seconds.
    public static func duration(url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure.noSound }
        return try await track.load(.timeRange).duration.seconds
    }

    /// `seconds` of sound from `from`, mixed to one channel at `rate`.  Read
    /// as 16-bit integers: asking for floats gave NaN on the camera's files.
    public static func mono(url: URL, from: Double, seconds: Double, rate: Double = 48_000) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure.noSound }
        let reader = try AVAssetReader(asset: asset)
        let scale: CMTimeScale = 48_000
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(from, 0), preferredTimescale: scale),
            duration: CMTime(seconds: seconds, preferredTimescale: scale))
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1,
                AVSampleRateKey: rate,
            ])
        guard reader.canAdd(output) else { throw Failure.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure.unreadable }
        var samples: [Float] = []
        samples.reserveCapacity(Int(seconds * rate))
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / 2
            var raw = [Int16](repeating: 0, count: count)
            let status = raw.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 2, destination: $0.baseAddress!)
            }
            guard status == noErr else { throw Failure.unreadable }
            samples += raw.map { Float($0) / 32_768 }
        }
        if reader.status == .failed { throw reader.error ?? Failure.unreadable }
        return samples
    }
}

extension SoundSync {
    /// Compares the clip's own sound with the microphone's: one stretch for
    /// clips under 2 minutes, else three (start, middle, end).
    public static func measure(clip: URL, mic: URL) async throws -> SyncResult {
        let duration = try await SoundReader.duration(url: clip)
        let length = min(windowLength, duration)
        let starts =
            duration < 120 ? [0] : [0, (duration - length) / 2, duration - length]
        let rate = 48_000.0
        var windows: [SyncWindow] = []
        for start in starts {
            let clipSound = try await SoundReader.mono(url: clip, from: start, seconds: length, rate: rate)
            // The microphone from where the earliest lag would put it.
            let micStart = max(0, start + micStarts.lowerBound)
            let micSound = try await SoundReader.mono(
                url: mic, from: micStart, seconds: length + micStarts.upperBound - micStarts.lowerBound, rate: rate)
            // mic time = micStart + t + L = start + t + offset.
            let shift = start - micStart
            let found = lag(
                clip: clipSound, mic: micSound, rate: rate,
                range: (micStarts.lowerBound + shift)...(micStarts.upperBound + shift))
            windows.append(SyncWindow(at: start, lag: found.lag - shift, peak: found.peak, runnerUp: found.runnerUp))
        }
        return combine(windows, clipDuration: duration)
    }
}
