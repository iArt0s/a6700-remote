import CaptureCore
import SonyProtocol
import SonyRemote
import SwiftUI

/// The icons on the camera's photo and movie screens. A touch sent over USB doesn't
/// press them, so a click here opens the setting itself.
enum ScreenSpot: CaseIterable, Identifiable {
    case mode, selfTimer, focus, profile, look
    case record, softSkin, subject, touchFunction, playback
    case shutter, aperture, metered, iso, whiteBalance
    // The photo screen's own, as its AUTO mode draws them.
    case drive, photoFocus, photoBalance, photoSoftSkin, photoShoot, photoRecord
    case photoExposure

    static func spots(isMovie: Bool) -> [Self] {
        isMovie
            ? [
                .mode, .selfTimer, .focus, .profile, .look, .record, .softSkin, .subject, .touchFunction, .playback,
                .shutter, .aperture, .metered, .iso, .whiteBalance,
            ]
            : [
                .mode, .drive, .photoFocus, .photoBalance, .photoSoftSkin, .photoShoot, .photoRecord, .subject,
                .touchFunction, .playback, .photoExposure,
            ]
    }

    var id: Self { self }

    /// Where it is, in the screen's 640 × 480 (measured on an A6700).
    var box: CGRect {
        switch self {
        case .mode: Self.side(0, left: true)
        case .selfTimer, .drive: Self.side(1, left: true)
        case .focus, .photoFocus: Self.side(2, left: true)
        case .profile, .photoBalance: Self.side(3, left: true)
        case .look, .photoSoftSkin: Self.side(4, left: true)
        case .record, .photoShoot: Self.side(0, left: false)
        case .softSkin, .photoRecord: Self.side(1, left: false)
        case .subject: Self.side(2, left: false)
        case .touchFunction: Self.side(3, left: false)
        case .playback: Self.side(4, left: false)
        case .photoExposure: CGRect(x: 1, y: 444, width: 584, height: 36)
        case .shutter: CGRect(x: 1, y: 444, width: 95, height: 36)
        case .aperture: CGRect(x: 97, y: 444, width: 72, height: 36)
        case .metered: CGRect(x: 170, y: 444, width: 85, height: 36)
        case .iso: CGRect(x: 259, y: 444, width: 178, height: 36)
        case .whiteBalance: CGRect(x: 439, y: 444, width: 146, height: 36)
        }
    }

    private static func side(_ row: CGFloat, left: Bool) -> CGRect {
        CGRect(x: left ? 2 : 566, y: 72 + row * 68, width: 72, height: 64)
    }

    var settings: [(label: String, code: SonyPropertyCode)] {
        switch self {
        case .mode: [("Mode", .exposureProgramMode)]
        case .focus, .photoFocus: [("Focus mode", .focusMode), ("Focus area", .focusArea)]
        case .profile: [("Picture Profile", .pictureProfile)]
        case .look: [("Creative Look", .creativeLook)]
        case .shutter: [("Shutter", .shutterSpeed)]
        case .aperture: [("Aperture", .fNumber)]
        case .iso: [("ISO", .isoSensitivity)]
        case .metered: [("Exposure comp.", .exposureCompensation)]
        case .drive: [("Drive", .driveMode)]
        // The numbers' places vary with the mode, so they share one panel.
        case .photoExposure:
            [
                ("Shutter", .shutterSpeed), ("Aperture", .fNumber), ("Exposure comp.", .exposureCompensation),
                ("ISO", .isoSensitivity),
            ]
        case .whiteBalance, .photoBalance: [("White balance", .whiteBalance), ("Kelvin", .colorTemperature)]
        case .selfTimer:
            [("Self-timer", .movieSelfTimer), ("Seconds", .movieSelfTimerSeconds), ("Every clip", .movieSelfTimerContinuous)]
        case .softSkin, .photoSoftSkin: [("Soft skin", .softSkinEffect)]
        case .subject: [("Recognition", .subjectRecognition), ("Target", .recognitionTarget)]
        case .touchFunction: [("Touch", .touchFunction)]
        case .record, .playback, .photoShoot, .photoRecord: []
        }
    }

    /// The camera leaves these numbers out of its image, so they're drawn
    /// over it. Which place is which follows the order on its screen.
    var number: SonyPropertyCode? {
        switch self {
        case .shutter: .shutterSpeed
        case .aperture: .fNumber
        case .iso: .isoSensitivity
        default: nil
        }
    }

    var title: String {
        switch self {
        case .mode: "Mode"
        case .selfTimer: "Self-timer"
        case .focus, .photoFocus: "Focus"
        case .drive: "Drive"
        case .photoExposure: "Exposure"
        case .photoShoot: "Shutter button"
        case .profile: "Picture Profile"
        case .look: "Creative Look"
        case .record, .photoRecord: "Record"
        case .softSkin, .photoSoftSkin: "Soft Skin Effect"
        case .subject: "Subject recognition"
        case .touchFunction: "Touch function"
        case .playback: "Playback"
        case .shutter: "Shutter speed"
        case .aperture: "Aperture"
        case .iso: "ISO"
        case .metered: "Exposure compensation"
        case .whiteBalance, .photoBalance: "White balance"
        }
    }
}

/// The settings behind an icon, with the values the camera takes now.
struct SpotPanel: View {
    let spot: ScreenSpot
    let camera: SonyCamera
    let model: MenuModel
    let movie: MovieModel
    let controls: CameraControls

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(spot.title).font(.headline)
            switch spot {
            case .mode:
                PanelSegmented(
                    label: "Photo or video",
                    selection: Binding(
                        get: { camera.isMovieMode }, set: { movie.switchMode(toMovie: $0, on: camera) }),
                    options: [(false, "Photo"), (true, "Video")]
                )
                .disabled(movie.isBusy || camera.isRecording || controls.isCapturing())
                // Photo and video have modes of the same names: only this
                // side's, so picking one never leaves it.
                CameraPropertyRow(
                    label: "Mode", code: .exposureProgramMode, camera: camera, controls: controls,
                    isShown: { value in
                        value.bitPattern.map { ExposureMode(rawValue: $0).isMovie } == camera.isMovieMode
                    })
            case .photoShoot:
                Text("Take pictures with Shoot in the main window.")
            case .photoRecord:
                Text("Switch to Video in Mode to record.")
            case .record:
                Button(camera.isRecording ? "Stop Recording" : "Start Recording") { movie.toggleRecording(on: camera) }
                    .disabled(movie.isBusy)
            case .playback:
                Button("Open Playback") { model.press(.playback) }.disabled(!model.canPress(.playback))
            default:
                ForEach(spot.settings, id: \.code) { setting in
                    CameraPropertyRow(label: setting.label, code: setting.code, camera: camera, controls: controls)
                }
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }
}
