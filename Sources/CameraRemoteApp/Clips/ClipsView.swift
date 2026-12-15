import SonyRemote
import SwiftUI

/// The photos or the clips on the card: a picture, when, how long, how big —
/// and which to download or delete.
struct ClipsView: View {
    @Bindable var model: ClipsModel
    var micSound: MicSoundModel
    @State private var confirmsDelete = false

    static let windowID = "clips"

    private var icon: String { model.kind == .photo ? "photo" : "film" }

    var body: some View {
        let items = model.items
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $model.kind) {
                    Text("Photos \(model.count(of: .photo))").tag(CardItem.Kind.photo)
                    Text("Videos \(model.count(of: .video))").tag(CardItem.Kind.video)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(model.isBusy)
                Button("Refresh") { model.load() }.disabled(model.isBusy || model.blocked != nil)
                if model.isLoading || model.isReadingDetails { ProgressView().controlSize(.small) }
                Spacer()
                Text(model.folder.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
                Button("Folder…") { model.chooseFolder() }.disabled(model.isBusy)
            }
            .padding(10)
            Divider()
            if items.isEmpty {
                ContentUnavailableView(
                    model.blocked ?? (model.isLoading ? "Reading the card…" : "No \(model.kind == .photo ? "photos" : "videos") on the card."),
                    systemImage: icon)
            } else {
                List(items) { item in
                    row(item)
                }
            }
            if model.kind == .video {
                Divider()
                MicSoundSection(model: micSound)
            }
            Divider()
            HStack {
                Button(model.selection.count == items.count ? "Select None" : "Select All") {
                    model.selection = model.selection.count == items.count ? [] : Set(items.map(\.id))
                }
                .disabled(items.isEmpty || model.isDownloading || model.isDeleting)
                Text(model.message ?? (items.isEmpty ? "" : model.blocked ?? "")).foregroundStyle(.secondary)
                Spacer()
                if model.kind == .video {
                    Toggle("Replace sound with mic", isOn: $model.replacesSound)
                        .help("After each clip downloads, makes a copy with the microphone's sound beside it")
                }
                if model.kind == .photo, model.hasRAWAndJPEG {
                    Toggle("JPEG only", isOn: $model.jpegOnly)
                        .disabled(model.isBusy)
                        .help("Downloads photos without their RAW files")
                }
                if model.isDownloading || model.isDeleting {
                    Button("Stop") { model.cancel() }
                } else {
                    Button("Delete \(model.selection.count)…", role: .destructive) { confirmsDelete = true }
                        .disabled(model.selection.isEmpty || model.isBusy || model.blocked != nil)
                        .help("Deletes the chosen ones, RAW and JPEG together, from the camera's card")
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
        .onChange(of: model.blocked) { _, blocked in if blocked == nil, model.isEmpty { model.load() } }
    }

    private var deleteTitle: String {
        "Delete \(ClipsModel.counted(model.selection.count, model.kind)) from the camera's card?"
    }

    private var deleteMessage: String {
        let names = model.selected.prefix(6).map(\.name).joined(separator: ", ")
            + (model.selected.count > 6 ? "…" : "")
        let missing = model.selectedNotDownloaded
        let warning =
            missing == 0
            ? "Every one of them was downloaded."
            : "\(missing) of them \(missing == 1 ? "isn't" : "aren't") fully in the download folder."
        let pairs = model.selected.contains { $0.files.count > 1 } ? " RAW and JPEG are deleted together." : ""
        return "\(names)\n\n\(warning)\(pairs) This can't be undone."
    }

    private func row(_ item: CardItem) -> some View {
        HStack(spacing: 12) {
            Toggle(
                item.name,
                isOn: Binding(
                    get: { model.selection.contains(item.id) },
                    set: { if $0 { model.selection.insert(item.id) } else { model.selection.remove(item.id) } })
            )
            .labelsHidden()
            .disabled(model.isDownloading || model.isDeleting)
            Group {
                if let image = model.thumbnails[item.id] {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: icon).foregroundStyle(.secondary)
                }
            }
            .frame(width: 120, height: 68)
            .background(.black)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).fontWeight(.semibold)
                Text(Self.date.string(from: item.created)).foregroundStyle(.secondary)
            }
            Spacer()
            if let progress = model.progress[item.id] {
                ProgressView(value: progress).frame(width: 110)
                Text("\(Int(progress * 100))%").monospacedDigit().frame(width: 40, alignment: .trailing)
            } else if model.downloaded.contains(item.id) {
                Button("Show") { model.reveal(item) }.help("Already on this Mac")
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Text(item.kind == .video ? model.durations[item.id].map(Self.length) ?? "—" : Self.formats(item))
                .monospacedDigit()
                .frame(width: 90, alignment: .trailing)
            Text(Self.size(item.size)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }

    private static func formats(_ item: CardItem) -> String {
        item.files.map { $0.isRAW ? "RAW" : $0.name.uppercased().hasSuffix(".HIF") ? "HEIF" : "JPEG" }
            .sorted(by: >).joined(separator: " + ")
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
