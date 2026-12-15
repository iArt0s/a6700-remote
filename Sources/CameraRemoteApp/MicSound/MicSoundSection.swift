import CaptureCore
import SwiftUI

/// The bottom of the Export window: clips being copied with the
/// microphone's sound — which file goes with which, how they line up, and
/// how far along the copy is.
struct MicSoundSection: View {
    @Bindable var model: MicSoundModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Microphone sound", systemImage: "waveform").fontWeight(.semibold)
                if model.jobs.isEmpty {
                    Text("Copies of clips with the microphone's sound; the originals stay as they are.")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if model.isMerging || model.isPaused {
                    Button(model.isPaused ? "Resume" : "Pause") {
                        if model.isPaused { model.resume() } else { model.pause() }
                    }
                    Button("Stop") { model.stop() }
                        .help("Stops the copy being made and removes its unfinished file")
                }
                if model.jobs.contains(where: \.isFinished) {
                    Button("Clear Finished") { model.clearFinished() }
                }
                Button("Add Clips…") { model.chooseClips() }
                    .help("Clips already on this Mac to copy with the microphone's sound")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            if !model.jobs.isEmpty {
                List(model.jobs) { job in row(job) }
                    .frame(minHeight: 70, idealHeight: CGFloat(min(model.jobs.count, 3)) * 62 + 8, maxHeight: 220)
            }
        }
    }

    private func row(_ job: MicSoundModel.Job) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "film")
                Text(job.clip.lastPathComponent).fontWeight(.semibold)
                Image(systemName: "plus").foregroundStyle(.secondary)
                Image(systemName: "waveform")
                Text(job.mic?.lastPathComponent ?? "no microphone file").foregroundStyle(job.mic == nil ? .orange : .primary)
                Button("Choose…") { model.chooseMic(for: job.id) }
                    .controlSize(.small)
                    .disabled(job.state == .merging || job.state == .finding)
                Spacer()
                if job.state != .merging {
                    Button {
                        model.remove(job.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Remove from the list")
                }
            }
            HStack {
                status(job)
                Spacer()
                if let sync = job.sync, job.state != .needsCheck { Text(Self.describe(sync)).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func status(_ job: MicSoundModel.Job) -> some View {
        switch job.state {
        case .finding:
            HStack {
                ProgressView().controlSize(.small)
                Text("Lining up the sound…").foregroundStyle(.secondary)
            }
        case .noMic:
            Text("No microphone file found for this clip. Choose one.").foregroundStyle(.orange)
        case .needsCheck:
            HStack {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Not sure of the sync. Mic starts")
                TextField(
                    "ms", value: Binding(get: { job.offsetMS }, set: { model.setOffset($0, for: job.id) }),
                    format: .number
                )
                .frame(width: 70)
                .multilineTextAlignment(.trailing)
                Text("ms before the clip")
                Button("Make Copy") { model.confirm(job.id) }
                    .help("Uses this offset; check the result in QuickTime")
            }
        case .waiting:
            Text(model.isPaused ? "Paused" : "Waiting").foregroundStyle(.secondary)
        case .merging:
            HStack {
                ProgressView(value: job.progress).frame(width: 220)
                Text("\(Int(job.progress * 100))%").monospacedDigit()
                if model.isPaused { Text("Paused").foregroundStyle(.secondary) }
            }
        case .done(let url):
            HStack {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(url.lastPathComponent)
                Button("Show in Finder") { model.reveal(url) }.controlSize(.small)
            }
        case .failed(let reason):
            Label(reason, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
        case .stopped:
            Text("Stopped").foregroundStyle(.secondary)
        }
    }

    private static func describe(_ sync: SyncResult) -> String {
        let ms = Int((sync.offset * 1_000).rounded())
        let start = ms >= 0 ? "mic starts \(ms) ms before" : "mic starts \(-ms) ms after"
        let drift = sync.driftPPM == 0 ? "" : String(format: ", clocks drift %.1f ppm", sync.driftPPM)
        return start + drift
    }
}
