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

    init(cameraModel: CameraModel, messages: MessageLog) {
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
            try await camera.setRecording(start)
        }
    }

    /// Follows the camera's own report, so recording started or stopped on
    /// the camera counts too.
    func recordingChanged(to isRecording: Bool, wasKnown: Bool) {
        startedAt = isRecording && wasKnown ? .now : nil
        Log.ptp.notice("camera recording: \(isRecording, privacy: .public)")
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
