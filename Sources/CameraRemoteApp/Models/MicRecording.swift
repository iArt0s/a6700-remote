@preconcurrency import AVFoundation
import CaptureCore
import Foundation
import os

/// One sound file being recorded from a microphone.  The sound is written
/// here, not by AVCaptureAudioFileOutput: that one ends the whole app over a
/// setting it doesn't like.
final class MicRecording: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Failure: Error { case unavailable, timedOut, noSound, formatChanged, interrupted }

    let url: URL
    private let device: AVCaptureDevice
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    /// Called when the recording ended on its own.
    private let onFailure: @Sendable (any Error) -> Void

    /// Starting and stopping the session blocks, so it has a queue.
    private let queue = DispatchQueue(label: "local.a6700remote.mic")
    /// On `queue`.
    private var formatBefore: AVCaptureDevice.Format?
    private var isEnded = false
    private var observers: [any NSObjectProtocol] = []

    private let sampleQueue = DispatchQueue(label: "local.a6700remote.mic.samples")
    /// On `sampleQueue`.
    private var file: SoundFile?
    private var isClosed = false

    private let starting = OSAllocatedUnfairLock<CheckedContinuation<Void, any Error>?>(uncheckedState: nil)

    init(device: AVCaptureDevice, url: URL, onFailure: @escaping @Sendable (any Error) -> Void) {
        self.device = device
        self.url = url
        self.onFailure = onFailure
    }

    /// Returns once sound is in the file.  After an error, call `stop`.
    func start(timeout: Duration = .seconds(6)) async throws {
        let limit = Task { [self] in
            try await Task.sleep(for: timeout)
            started(.failure(Failure.timedOut))
        }
        defer { limit.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            starting.withLockUnchecked { $0 = continuation }
            queue.async { [self] in
                do { try begin() } catch { started(.failure(error)) }
            }
        }
    }

    private func begin() throws {
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw Failure.unavailable }
        session.addInput(input)
        session.addOutput(output)
        useBestFormat()
        output.setSampleBufferDelegate(self, queue: sampleQueue)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
            ) { [weak self] _ in self?.failed(Failure.interrupted) },
            center.addObserver(
                forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil
            ) { [weak self] _ in self?.failed(Failure.interrupted) },
        ]
        session.startRunning()
        guard session.isRunning else { throw Failure.unavailable }
    }

    /// Closes the file and returns; throws if what was recorded isn't complete.
    func stop() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                end()
                let result = sampleQueue.sync { Result { try close() } }
                continuation.resume(with: result)
            }
        }
    }

    /// The loudest channel, in dBFS.
    var level: Float? {
        output.connections.flatMap(\.audioChannels).map(\.averagePowerLevel).max()
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        guard !isClosed else { return }
        do {
            try write(sampleBuffer)
            started(.success(()))
        } catch {
            started(.failure(error))
            failed(error)
        }
    }

    /// The first buffer decides the format: what the microphone really sends.
    private func write(_ sample: CMSampleBuffer) throws {
        guard let description = CMSampleBufferGetFormatDescription(sample) else { throw Failure.noSound }
        let frames = CMSampleBufferGetNumSamples(sample)
        guard frames > 0 else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let stream = format.streamDescription.pointee
        let file = try self.file ?? SoundFile(url: url, source: stream)
        if self.file == nil {
            self.file = file
            Log.mic.notice(
                "recording \(stream.mSampleRate, privacy: .public) Hz, \(stream.mChannelsPerFrame, privacy: .public) ch, \(stream.mBitsPerChannel, privacy: .public) bit"
            )
        }
        guard stream.mSampleRate == file.source.mSampleRate, stream.mFormatFlags == file.source.mFormatFlags,
            stream.mChannelsPerFrame == file.source.mChannelsPerFrame,
            stream.mBitsPerChannel == file.source.mBitsPerChannel
        else { throw Failure.formatChanged }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            throw Failure.noSound
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        guard status == noErr else { throw SoundFile.Failure(status: status) }
        try file.write(buffer.audioBufferList, frames: UInt32(frames))
    }

    /// On `sampleQueue`.
    private func close() throws {
        isClosed = true
        guard let file else { throw Failure.noSound }
        try file.close()
    }

    private func failed(_ error: any Error) {
        started(.failure(error))
        queue.async { [self] in
            guard !isEnded else { return }
            end()
            sampleQueue.sync { try? close() }
            onFailure(error)
        }
    }

    /// The microphone's best format while recording; on the queue.
    private func useBestFormat() {
        let formats = device.formats
        guard let best = MicFormat.best(of: formats.map(MicFormat.init)), formats[best] != device.activeFormat,
            (try? device.lockForConfiguration()) != nil
        else { return }
        formatBefore = device.activeFormat
        device.activeFormat = formats[best]
        device.unlockForConfiguration()
    }

    /// Ends the session and puts the microphone's format back; on the queue.
    private func end() {
        guard !isEnded else { return }
        isEnded = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        session.stopRunning()
        guard let format = formatBefore, device.isConnected, (try? device.lockForConfiguration()) != nil else { return }
        device.activeFormat = format
        device.unlockForConfiguration()
    }

    private func started(_ result: Result<Void, any Error>) {
        let waiting = starting.withLockUnchecked { waiting in
            defer { waiting = nil }
            return waiting
        }
        waiting?.resume(with: result)
    }
}

extension MicFormat {
    init(_ format: AVCaptureDevice.Format) {
        let description = CMAudioFormatDescriptionGetStreamBasicDescription(format.formatDescription)?.pointee
        self.init(
            sampleRate: description?.mSampleRate ?? 48_000,
            channels: max(Int(description?.mChannelsPerFrame ?? 1), 1), bits: Int(description?.mBitsPerChannel ?? 0),
            isMixable: (description?.mFormatFlags ?? 0) & kAudioFormatFlagIsNonMixable == 0)
    }
}
