import AudioToolbox
import Foundation

/// A WAV file being written: 32-bit float at the sound's own rate, so no
/// sample changes.  Not for several threads at once.
public final class SoundFile {
    public struct Failure: Error, Equatable {
        public let status: OSStatus

        public init(status: OSStatus) { self.status = status }
    }

    private var file: ExtAudioFileRef?
    public let source: AudioStreamBasicDescription

    /// Creates the file for sound that arrives as `source`; never replaces one.
    public init(url: URL, source: AudioStreamBasicDescription) throws {
        self.source = source
        let frame = UInt32(4 * source.mChannelsPerFrame)
        var stored = AudioStreamBasicDescription(
            mSampleRate: source.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: frame,
            mFramesPerPacket: 1, mBytesPerFrame: frame, mChannelsPerFrame: source.mChannelsPerFrame,
            mBitsPerChannel: 32, mReserved: 0)
        try Self.check(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileWAVEType, &stored, nil, 0, &file))
        var client = source
        try Self.check(
            ExtAudioFileSetProperty(
                file!, kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client))
    }

    public func write(_ buffers: UnsafePointer<AudioBufferList>, frames: UInt32) throws {
        guard let file else { return }
        try Self.check(ExtAudioFileWrite(file, frames, buffers))
    }

    public func close() throws {
        guard let file else { return }
        self.file = nil
        try Self.check(ExtAudioFileDispose(file))
    }

    deinit { if let file { ExtAudioFileDispose(file) } }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw Failure(status: status) }
    }
}
