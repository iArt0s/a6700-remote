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
    let movie: MovieModel

    var body: some View {
        InspectorSection("Video", id: "movie", summary: summary) {
            CameraPropertyRow(label: "Format", code: .movieFormat, camera: camera, controls: controls)
            CameraPropertyRow(label: "Frames", code: .movieFrameRate, camera: camera, controls: controls)
            CameraPropertyRow(label: "Quality", code: .movieQuality, camera: camera, controls: controls)
            InspectorRow("S-Log") {
                PanelSegmented(
                    label: "S-Log",
                    selection: Binding(
                        get: { camera.isLogShooting ?? false }, set: { movie.setLogShooting($0, on: camera) }),
                    options: [(false, "Off"), (true, "On")]
                )
                .disabled(movie.isBusy || camera.isLogShooting == nil)
                .help("Switches Log Shooting through the camera's menu; leave the camera's buttons alone meanwhile")
            }
            InspectorRow("Mic") {
                PanelPopUp(
                    label: "Microphone",
                    selection: Binding(get: { movie.mic.source }, set: { movie.mic.choose($0) }),
                    options: movie.mic.options
                )
                .help("Also records this microphone of the Mac, as a WAV file in the clips' folder")
                .onAppear { movie.mic.refreshDevices() }
            }
        }
        .disabled(camera.isRecording || movie.isBusy)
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
            if movie.mic.isRecording {
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    HStack(spacing: 8) {
                        Image(systemName: "mic.fill")
                        ProgressView(value: Double(min(max((movie.mic.level ?? -60) + 60, 0), 60)), total: 60)
                    }
                }
                .foregroundStyle(Theme.textPrimary)
                .accessibilityLabel("Microphone is recording")
            }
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
