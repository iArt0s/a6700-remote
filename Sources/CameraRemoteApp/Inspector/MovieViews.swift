import CaptureCore
import SonyProtocol
import SonyRemote
import SwiftUI

/// Photo or video, always on top of the inspector.
struct ModeSwitch: View {
    let camera: SonyCamera
    let movie: MovieModel
    let capture: CaptureModel

    var body: some View {
        PanelSegmented(
            label: "Photo or video",
            selection: Binding(
                get: { camera.isMovieMode }, set: { movie.switchMode(toMovie: $0, on: camera) }),
            options: [(false, "Photo"), (true, "Video")]
        )
        .disabled(movie.isBusy || camera.isRecording || capture.isCapturing)
        .padding(Layout.inspectorPadding)
        .overlay(alignment: .bottom) { Theme.divider.frame(height: 1) }
        .help("Switches the camera; its mode dial is locked while the app sets the exposure")
    }
}

/// What the camera records in video.
struct MovieSection: View {
    let camera: SonyCamera
    let controls: CameraControls

    var body: some View {
        InspectorSection("Video", id: "movie", summary: summary) {
            CameraPropertyRow(label: "Format", code: .movieFormat, camera: camera, controls: controls)
            CameraPropertyRow(label: "Frames", code: .movieFrameRate, camera: camera, controls: controls)
            CameraPropertyRow(label: "Quality", code: .movieQuality, camera: camera, controls: controls)
        }
        .disabled(camera.isRecording)
    }

    private var summary: Text {
        let parts = [SonyPropertyCode.movieFormat, .movieFrameRate].map { code in
            controls.value(of: code, on: camera).map { CameraSettingFormat.display($0, of: code) } ?? "—"
        }
        return Text(parts.joined(separator: " · "))
    }
}

/// The dock in video: the recording light and time, as the camera reports
/// them, and the record button.
struct RecordPanel: View {
    let camera: SonyCamera
    let movie: MovieModel
    let controls: CameraControls

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(camera.isRecording ? Theme.failure : Theme.textSecondary).frame(width: 10, height: 10)
                Text(camera.isRecording ? "REC" : "Ready to record").fontWeight(.semibold)
                Spacer()
                if camera.isRecording, let start = movie.startedAt {
                    Text(start, style: .timer).monospacedDigit()
                }
            }
            .foregroundStyle(Theme.textPrimary)
            if let heat = camera.properties[.overheating]?.currentValue.integerValue, heat > 0 {
                Label(heat > 1 ? "The camera is overheating" : "The camera is getting hot", systemImage: "thermometer.high")
                    .foregroundStyle(Theme.warning)
            }
            HStack(spacing: Layout.labelGap) {
                HoldButton(
                    title: "Autofocus", help: "Half press while held: autofocus (key A)", height: 38, tint: Theme.focus
                ) { pressed in
                    controls.autofocus(pressed, on: camera)
                } label: {
                    Label("AF", systemImage: "scope").labelStyle(.titleAndIcon)
                }
                .frame(width: Layout.inspectorLabelWidth)
                Button {
                    movie.toggleRecording(on: camera)
                } label: {
                    HStack {
                        if movie.isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: camera.isRecording ? "stop.fill" : "record.circle")
                        }
                        Text(camera.isRecording ? "Stop" : "Record")
                        Spacer(minLength: 0)
                        Text("Space").font(.caption)
                    }
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 38)
                }
                .buttonStyle(ShutterButtonStyle())
                .disabled(movie.isBusy)
                .keyboardShortcut(.space, modifiers: [])
                .help("Start or stop recording to the camera's card (Space)")
            }
        }
        .padding(Layout.inspectorPadding)
        .background(Theme.dock)
        .overlay(alignment: .top) { Theme.divider.frame(height: 1) }
    }
}
