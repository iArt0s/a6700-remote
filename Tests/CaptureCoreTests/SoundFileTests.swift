import AVFAudio
import Foundation
import Testing

@testable import CaptureCore

struct SoundFileTests {
    private let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".wav")

    private func read() throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return buffer
    }

    @Test(arguments: [44_100.0, 48_000, 96_000])
    func keepsEverySixteenBitSample(rate: Double) throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 2, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768))
        buffer.frameLength = 32_768
        let samples = try #require(buffer.int16ChannelData)[0]
        for index in 0..<65_536 { samples[index] = Int16(truncatingIfNeeded: index) }
        let file = try SoundFile(url: url, source: format.streamDescription.pointee)
        try file.write(buffer.audioBufferList, frames: 32_768)
        try file.close()

        let back = try read()
        #expect(back.frameLength == 32_768)
        #expect(back.format.sampleRate == rate)
        let channels = try #require(back.floatChannelData)
        let same = withExtendedLifetime((back, buffer)) {
            (0..<32_768).allSatisfy { frame in
                (0..<2).allSatisfy { channels[$0][frame] * 32_768 == Float(samples[frame * 2 + $0]) }
            }
        }
        #expect(same)
    }

    @Test func keepsFloatSamplesAndStoresFloat() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 96_000, channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1000))
        buffer.frameLength = 1000
        let samples = try #require(buffer.floatChannelData)[0]
        for index in 0..<1000 { samples[index] = sin(Float(index)) * 1.3 }
        let file = try SoundFile(url: url, source: format.streamDescription.pointee)
        try file.write(buffer.audioBufferList, frames: 1000)
        try file.close()

        #expect(try AVAudioFile(forReading: url).fileFormat.commonFormat == .pcmFormatFloat32)
        let back = try read()
        let same = try withExtendedLifetime((back, buffer)) {
            let channel = try #require(back.floatChannelData)[0]
            return (0..<1000).allSatisfy { channel[$0] == samples[$0] }
        }
        #expect(same)
        // Never replaces a file.
        #expect(throws: SoundFile.Failure.self) {
            try SoundFile(url: url, source: format.streamDescription.pointee)
        }
    }
}
