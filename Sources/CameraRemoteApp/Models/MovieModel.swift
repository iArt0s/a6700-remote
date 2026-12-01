import CaptureCore
import Foundation
import Observation
import SonyProtocol
import SonyRemote

/// Switching between photo and video, and recording.
@MainActor
@Observable
final class MovieModel {
    /// Set while a switch, start or stop is under way.
    private(set) var isBusy = false
    /// When the camera was seen to start; nil when it was already recording.
    private(set) var startedAt: Date?

    @ObservationIgnored private let cameraModel: CameraModel
    @ObservationIgnored private let messages: MessageLog
    /// The modes to come back to, per side of the switch.
    @ObservationIgnored private var lastPhotoMode = ExposureMode.manual.rawValue
    @ObservationIgnored private var lastMovieMode = ExposureMode.movieManual.rawValue

    /// The menu window drives the same buttons.
    @ObservationIgnored var isMenuOpen: () -> Bool = { false }

    let mic: MicModel

    init(cameraModel: CameraModel, messages: MessageLog, mic: MicModel) {
        self.mic = mic
        self.cameraModel = cameraModel
        self.messages = messages
    }

    func switchMode(toMovie: Bool, on camera: SonyCamera) {
        guard !isBusy, !camera.isRecording, camera.isMovieMode != toMovie else { return }
        let current = camera.properties[.exposureProgramMode]?.currentValue.bitPattern
        if let current {
            if camera.isMovieMode { lastMovieMode = current } else { lastPhotoMode = current }
        }
        run("The camera didn't switch to \(toMovie ? "video" : "photo").") { [self] in
            try await cameraModel.takeExposure(on: camera)
            try await camera.setExposureMode(toMovie ? lastMovieMode : lastPhotoMode)
        }
    }

    func toggleRecording(on camera: SonyCamera) {
        let start = !camera.isRecording
        run(start ? "The camera didn't confirm that it's recording." : "The camera didn't confirm that it stopped.") {
            // First, so the sound is there from the video's first frame.
            if start { await self.mic.start() }
            do {
                try await camera.setRecording(start)
            } catch {
                if start, !camera.isRecording { await self.mic.stop() }
                throw error
            }
        }
    }

    /// Log Shooting has no property of its own, so this walks the camera's menu.
    func setLogShooting(_ isOn: Bool, on camera: SonyCamera) {
        guard !isMenuOpen() else {
            messages.post(.warning, "Close the Camera Menu window first.")
            return
        }
        run("Log wasn't switched. Check the camera's screen: its menu may be open.") {
            let reader = MenuReader()
            // Before any key is pressed: the first recognition can take long.
            await reader.warmUp()
            try await camera.setLogShooting(isOn) { try await reader.read($0) }
        }
    }

    /// Follows the camera's own report, so recording started or stopped on
    /// the camera counts too.
    func recordingChanged(to isRecording: Bool, wasKnown: Bool) {
        startedAt = isRecording && wasKnown ? .now : nil
        Log.ptp.notice("camera recording: \(isRecording, privacy: .public)")
    }

    /// The microphone follows the camera, also when recording is started or
    /// stopped on it.  Losing the camera ends the file: whether it still
    /// records isn't known then.
    func micFollows(_ isRecording: Bool) {
        Task {
            if isRecording {
                await mic.start()
            } else {
                await mic.stop()
            }
        }
    }

    private func run(_ failure: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                try await work()
            } catch {
                messages.post(.failure, failure)
                Log.ptp.error("movie: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
