import SonyRemote
import SwiftUI

/// The clips on the card: first frame, when, how long, how big — and which
/// to download.
struct ClipsView: View {
    @Bindable var model: ClipsModel
    @State private var confirmsDelete = false

    static let windowID = "clips"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Refresh") { model.load() }.disabled(model.isBusy || model.blocked != nil)
                if model.isLoading { ProgressView().controlSize(.small) }
                Spacer()
                Text(model.folder.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
                Button("Folder…") { model.chooseFolder() }.disabled(model.isBusy)
            }
            .padding(10)
            Divider()
            if model.clips.isEmpty {
                ContentUnavailableView(
                    model.blocked ?? (model.isLoading ? "Reading the card…" : "No clips on the card."),
                    systemImage: "film")
            } else {
                List(model.clips) { clip in
                    row(clip)
                }
            }
            Divider()
            HStack {
                Button(model.selection.count == model.clips.count ? "Select None" : "Select All") {
                    model.selection = model.selection.count == model.clips.count ? [] : Set(model.clips.map(\.id))
                }
                .disabled(model.clips.isEmpty || model.isDownloading || model.isDeleting)
                Text(model.message ?? (model.clips.isEmpty ? "" : model.blocked ?? "")).foregroundStyle(.secondary)
                Spacer()
                if model.isDownloading || model.isDeleting {
                    Button("Stop") { model.cancel() }
                } else {
                    Button("Delete \(model.selection.count)…", role: .destructive) { confirmsDelete = true }
                        .disabled(model.selection.isEmpty || model.isBusy || model.blocked != nil)
                        .help("Deletes the chosen clips from the camera's card")
                    Button("Download \(model.selection.count) (\(Self.size(model.selectedSize)))") { model.download() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.selection.isEmpty || model.isBusy || model.blocked != nil)
                }
            }
            .padding(10)
        }
        .frame(minWidth: 620, minHeight: 420)
        .preferredColorScheme(.dark)
        .confirmationDialog(deleteTitle, isPresented: $confirmsDelete) {
            Button("Delete from Card", role: .destructive) { model.deleteSelected() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .onAppear { model.load() }
        .onChange(of: model.blocked) { _, blocked in if blocked == nil, model.clips.isEmpty { model.load() } }
    }

    private var deleteTitle: String {
        let count = model.selection.count
        return "Delete \(count) clip\(count == 1 ? "" : "s") from the camera's card?"
    }

    private var deleteMessage: String {
        let names = model.selectedClips.prefix(6).map(\.name).joined(separator: ", ")
            + (model.selectedClips.count > 6 ? "…" : "")
        let missing = model.selectedNotDownloaded
        let warning =
            missing == 0
            ? "Every one of them is on this Mac."
            : "\(missing) of them \(missing == 1 ? "isn't" : "aren't") on this Mac and will be lost."
        return "\(names)\n\n\(warning) This can't be undone."
    }

    private func row(_ clip: CardClip) -> some View {
        HStack(spacing: 12) {
            Toggle(
                clip.name,
                isOn: Binding(
                    get: { model.selection.contains(clip.id) },
                    set: { if $0 { model.selection.insert(clip.id) } else { model.selection.remove(clip.id) } })
            )
            .labelsHidden()
            .disabled(model.isDownloading || model.isDeleting)
            Group {
                if let image = model.thumbnails[clip.id] {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            }
            .frame(width: 120, height: 68)
            .background(.black)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 3) {
                Text(clip.name).fontWeight(.semibold)
                Text(Self.date.string(from: clip.created)).foregroundStyle(.secondary)
            }
            Spacer()
            if let progress = model.progress[clip.id] {
                ProgressView(value: progress).frame(width: 110)
                Text("\(Int(progress * 100))%").monospacedDigit().frame(width: 40, alignment: .trailing)
            } else if model.downloaded.contains(clip.id) {
                Button("Show") { model.reveal(clip) }.help("Already on this Mac")
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Text(model.durations[clip.id].map(Self.length) ?? "—").monospacedDigit()
                .frame(width: 64, alignment: .trailing)
            Text(Self.size(clip.size)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }

    /// The camera's own clock, which the dates hold as if it were UTC.
    private static let date: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()

    private static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private static func length(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let (hours, minutes) = (total / 3600, total / 60 % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, total % 60)
            : String(format: "%d:%02d", minutes, total % 60)
    }
}
