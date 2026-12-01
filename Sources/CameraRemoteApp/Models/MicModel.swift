import AVFoundation
import CaptureCore
import Foundation
import Observation

/// Records a microphone of the Mac while the camera records, into a file of
/// its own beside the clips.  Never keeps the video from being recorded.
@MainActor
@Observable
final class MicModel {
    /// What to record from.
    enum Source: Hashable {
        case off
        case systemDefault
        case device(String)
    }

    private(set) var source: Source
    private(set) var devices: [(id: String, name: String)] = []
    private(set) var isRecording = false

    /// Where the clips are saved; set by the app.
    @ObservationIgnored var folder: () -> URL = { URL.moviesDirectory }
    @ObservationIgnored private let messages: MessageLog
    @ObservationIgnored private var recording: MicRecording?
    /// Starts and stops one after another.
    @ObservationIgnored private var last: Task<Void, Never>?
    private static let sourceKey = "camera-remote.mic.source.v1"

    init(messages: MessageLog) {
        self.messages = messages
        source =
            switch UserDefaults.standard.string(forKey: Self.sourceKey) {
            case nil, "": .off
            case "default": .systemDefault
            case let id?: .device(id)
            }
        refreshDevices()
        // A new build may have lost the access; asked now, not at a take.
        if source != .off { askForAccess() }
    }

    func refreshDevices() {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
        devices = found.devices.map { ($0.uniqueID, $0.localizedName) }
    }

    /// Choosing a microphone asks for access at once, not when a take starts.
    func choose(_ new: Source) {
        source = new
        let stored: String =
            switch new {
            case .off: ""
            case .systemDefault: "default"
            case .device(let id): id
            }
        UserDefaults.standard.set(stored, forKey: Self.sourceKey)
        if new != .off { askForAccess() }
    }

    private func askForAccess() {
        Task {
            if await !AVCaptureDevice.requestAccess(for: .audio) { postNoAccess() }
        }
    }

    var options: [(value: Source, title: String)] {
        var options: [(value: Source, title: String)] = [(.off, "Off"), (.systemDefault, "System default")]
        options += devices.map { (.device($0.id), $0.name) }
        if case .device(let id) = source, !devices.contains(where: { $0.id == id }) {
            options.append((source, "Not connected"))
        }
        return options
    }

    var level: Float? { recording?.level }

    /// Returns once sound is being written, or it couldn't be.
    func start() async {
        await inOrder { await self.begin() }
    }

    func stop() async {
        await inOrder { await self.end() }
    }

    private func inOrder(_ work: @escaping @MainActor () async -> Void) async {
        let previous = last
        let task = Task {
            await previous?.value
            await work()
        }
        last = task
        await task.value
    }

    private func begin() async {
        guard source != .off, recording == nil else { return }
        refreshDevices()
        // Never asked for here: the dialog would hold up the take.
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            postNoAccess()
            return
        }
        let device: AVCaptureDevice? =
            switch source {
            case .off: nil
            case .systemDefault: AVCaptureDevice.default(for: .audio)
            case .device(let id): AVCaptureDevice(uniqueID: id)
            }
        guard let device else {
            messages.post(.warning, "The microphone isn't connected: only the camera's sound is recorded.")
            return
        }
        do {
            let folder = folder()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = MicFile.url(in: folder, startedAt: .now)
            let new = MicRecording(device: device, url: url) { [weak self] error in
                Task { @MainActor in
                    if let self, let current = self.recording, current.url == url { self.failed(current, error) }
                }
            }
            recording = new
            try await new.start()
            isRecording = true
            Log.mic.notice("recording")
        } catch {
            let failed = recording
            recording = nil
            try? await failed?.stop()
            messages.post(.warning, "The microphone didn't start: only the camera's sound is recorded.")
            Log.mic.error("start: \(String(describing: error), privacy: .public)")
        }
    }

    private func end() async {
        guard let current = recording else { return }
        let result: Result<Void, any Error>
        do {
            try await current.stop()
            result = .success(())
        } catch {
            result = .failure(error)
        }
        guard recording === current else { return }
        recording = nil
        isRecording = false
        if case .failure(let error) = result {
            Log.mic.error("stop: \(String(describing: error), privacy: .public)")
            messages.post(.failure, "The microphone's file may be incomplete: \(current.url.lastPathComponent)")
            return
        }
        messages.post(.success, "Microphone saved: \(current.url.lastPathComponent)")
    }

    private func failed(_ failed: MicRecording, _ error: any Error) {
        Log.mic.error("ended: \(String(describing: error), privacy: .public)")
        // While starting, `begin` reports it.
        guard recording === failed, isRecording else { return }
        recording = nil
        isRecording = false
        messages.post(.failure, "The microphone recording ended early. What was recorded is kept.")
    }

    private func postNoAccess() {
        messages.post(
            .warning, "No microphone access: allow A6700 Remote in System Settings › Privacy & Security › Microphone.")
    }
}
