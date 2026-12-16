@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing

/// Small MP4s made in a test: H.264 picture, 16-bit sound and, like Sony's
/// files, a timed metadata track that isn't picture or sound.
enum MP4Fixture {
    static let frameRate: Int32 = 25

    /// `sound` is mono at 48 kHz and goes to both channels; its length sets
    /// the clip's.
    ///
    /// AVAssetWriter's calls block, and on CI's virtual Macs they have been
    /// seen never to return. So the file is written on a thread of its own,
    /// not on the test pool, and a stall fails this test after a minute
    /// instead of freezing the whole run.
    static func make(sound: [Float], withMetadata: Bool = true, moovFirst: Bool = false) async throws -> URL {
        let once = Once()
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<URL, Error>) in
            let thread = Thread {
                let result = Result { try write(sound: sound, withMetadata: withMetadata, moovFirst: moovFirst) }
                once.run { done.resume(with: result) }
            }
            thread.start()
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
                once.run { done.resume(throwing: Stalled()) }
            }
        }
    }

    struct Stalled: Error, CustomStringConvertible {
        var description: String { "the test MP4 wasn't written within a minute" }
    }

    private static func write(sound: [Float], withMetadata: Bool, moovFirst: Bool) throws -> URL {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".MP4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = moovFirst
        // JPEG, not H.264: CI's virtual Macs may have no H.264 encoder.
        let video = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: video,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
            ])
        let audio = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
        // Otherwise the writer holds one input back until the others catch up,
        // and appending one after another in one loop waits forever.
        video.expectsMediaDataInRealTime = true
        audio.expectsMediaDataInRealTime = true
        writer.add(video)
        writer.add(audio)
        var metadata: AVAssetWriterInputMetadataAdaptor?
        if withMetadata {
            let spec: [String: Any] = [
                kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/local.test.frame",
                kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:
                    kCMMetadataBaseDataType_UTF8 as String,
            ]
            var description: CMFormatDescription?
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
                allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
                metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &description)
            let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            metadata = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
        }
        guard writer.startWriting() else { throw writer.error! }
        writer.startSession(atSourceTime: .zero)

        let perFrame = 48_000 / Int(frameRate)
        let frames = sound.count / perFrame
        for frame in 0..<frames {
            let time = CMTime(value: CMTimeValue(frame), timescale: frameRate)
            try ready(video, of: writer)
            pixels.append(try picture(shade: UInt8(frame * 9 % 256)), withPresentationTime: time)
            try ready(audio, of: writer)
            audio.append(try soundBuffer(Array(sound[frame * perFrame..<(frame + 1) * perFrame]), at: frame * perFrame))
            if let metadata {
                try ready(metadata.assetWriterInput, of: writer)
                let item = AVMutableMetadataItem()
                item.identifier = AVMetadataIdentifier("mdta/local.test.frame")
                item.dataType = kCMMetadataBaseDataType_UTF8 as String
                item.value = "frame \(frame)" as NSString
                metadata.append(
                    AVTimedMetadataGroup(
                        items: [item],
                        timeRange: CMTimeRange(start: time, duration: CMTime(value: 1, timescale: frameRate))))
            }
        }
        video.markAsFinished()
        audio.markAsFinished()
        metadata?.assetWriterInput.markAsFinished()
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        if writer.status != .completed { throw writer.error ?? Stalled() }
        return url
    }

    private static func ready(_ input: AVAssetWriterInput, of writer: AVAssetWriter) throws {
        let limit = Date.now + 10
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed { throw writer.error ?? Stalled() }
            guard Date.now < limit else { throw Stalled() }
            Thread.sleep(forTimeInterval: 0.001)
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ body: () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            done = true
            body()
        }
    }

    private static func picture(shade: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), Int32(shade), CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return pixels
    }

    private static func soundBuffer(_ samples: [Float], at start: Int) throws -> CMSampleBuffer {
        var stream = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 4,
            mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &description)
        var interleaved = [Int16](repeating: 0, count: samples.count * 2)
        for (index, sample) in samples.enumerated() {
            let value = Int16(max(-1, min(1, sample)) * 32_767)
            interleaved[2 * index] = value
            interleaved[2 * index + 1] = value
        }
        let bytes = interleaved.count * 2
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        _ = interleaved.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes)
        }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: description!, sampleCount: samples.count,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48_000), packetDescriptions: nil,
            sampleBufferOut: &buffer)
        return try #require(buffer)
    }
}
