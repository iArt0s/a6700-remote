import AppKit
import CaptureCore
import Observation
import SonyRemote

/// The photos and clips on the card, one kind shown at a time, and
/// downloading or deleting the chosen ones.
@MainActor
@Observable
final class ClipsModel {
    /// Both kinds, newest first.
    private var all: [CardItem] = []
    /// What's shown.  The choice never reaches what isn't: it's cleared when
    /// the kind changes.
    var kind: CardItem.Kind {
        didSet {
            guard kind != oldValue else { return }
            UserDefaults.standard.set(kind.rawValue, forKey: Self.kindKey)
            selection = []
            message = nil
            refreshDownloaded()
            readDetails()
        }
    }
    /// For photos saved as RAW and JPEG: download the JPEG alone.
    var jpegOnly: Bool {
        didSet {
            UserDefaults.standard.set(jpegOnly, forKey: Self.jpegOnlyKey)
            refreshDownloaded()
        }
    }
    private(set) var thumbnails: [CardItem.ID: NSImage] = [:]
    private(set) var durations: [CardItem.ID: Double] = [:]
    /// Those with every file a download would bring already on this Mac.
    private(set) var downloaded: Set<CardItem.ID> = []
    /// 0…1, for the item being downloaded.
    private(set) var progress: [CardItem.ID: Double] = [:]
    private(set) var isLoading = false
    /// Thumbnails and lengths are still coming; anything else goes first.
    private(set) var isReadingDetails = false
    private(set) var isDownloading = false
    private(set) var isDeleting = false
    private(set) var message: String?
    var selection: Set<CardItem.ID> = []
    /// After a clip downloads, make a copy with the microphone's sound.
    var replacesSound: Bool {
        didSet { UserDefaults.standard.set(replacesSound, forKey: Self.replacesSoundKey) }
    }
    /// Gets each clip downloaded while `replacesSound` is on.
    @ObservationIgnored var onClipDownloaded: (URL) -> Void = { _ in }
    private var folders: [CardItem.Kind: URL] = [:]

    @ObservationIgnored private let cameraModel: CameraModel
    @ObservationIgnored private let capture: CaptureModel
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var details: Task<Void, Never>?
    private static let kindKey = "camera-remote.clips.kind.v1"
    private static let jpegOnlyKey = "camera-remote.clips.jpegOnly.v1"
    private static let replacesSoundKey = "camera-remote.clips.replaceSound.v1"
    private static let folderKeys: [CardItem.Kind: String] = [
        .video: "camera-remote.clips.folder.v1", .photo: "camera-remote.clips.photoFolder.v1",
    ]
    /// Left free on the Mac.
    private static let reserve: Int64 = 2_000_000_000

    init(cameraModel: CameraModel, capture: CaptureModel, settings: AppSettings) {
        self.cameraModel = cameraModel
        self.capture = capture
        self.settings = settings
        let defaults = UserDefaults.standard
        kind = defaults.string(forKey: Self.kindKey).flatMap(CardItem.Kind.init(rawValue:)) ?? .video
        jpegOnly = defaults.bool(forKey: Self.jpegOnlyKey)
        replacesSound = defaults.bool(forKey: Self.replacesSoundKey)
        for (kind, key) in Self.folderKeys {
            folders[kind] = defaults.string(forKey: key).map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
    }

    var items: [CardItem] { all.filter { $0.kind == kind } }
    var isEmpty: Bool { all.isEmpty }
    func count(of kind: CardItem.Kind) -> Int { all.count { $0.kind == kind } }
    var hasRAWAndJPEG: Bool { items.contains { $0.files.count > 1 } }

    /// Where `kind` is downloaded: photos beside the app's own by default.
    func folder(for kind: CardItem.Kind) -> URL {
        folders[kind]
            ?? (kind == .video
                ? URL.moviesDirectory.appending(path: "A6700 Remote", directoryHint: .isDirectory)
                : settings.rootFolder.appending(path: "From Card", directoryHint: .isDirectory))
    }
    var folder: URL { folder(for: kind) }

    var isBusy: Bool { isLoading || isDownloading || isDeleting }
    /// What downloading the chosen ones would bring.
    var selectedSize: UInt64 { selected.flatMap(wanted).reduce(0) { $0 + $1.size } }

    /// Why the card can't be read now.
    var blocked: String? {
        guard let camera = cameraModel.camera, cameraModel.state == .connected else { return "Connect the camera." }
        if camera.isRecording { return "The camera is recording." }
        if capture.isCapturing { return "A picture is being taken." }
        return nil
    }

    func load() {
        guard !isBusy, blocked == nil, let camera = cameraModel.camera else { return }
        isLoading = true
        message = nil
        task = Task {
            await stopDetails()
            do {
                let listed = try await camera.listCard().sorted { $0.created > $1.created }
                // Another card may reuse the IDs.
                let known = Set(all).intersection(listed).map(\.id)
                thumbnails = thumbnails.filter { known.contains($0.key) }
                durations = durations.filter { known.contains($0.key) }
                all = listed
                selection.formIntersection(items.map(\.id))
                refreshDownloaded()
            } catch {
                report("The camera didn't list its card", error)
            }
            isLoading = false
            readDetails()
        }
    }

    /// Thumbnails, then the lengths of clips, for the kind shown.  Pictures
    /// first: they're quick, the lengths aren't.  One unreadable file
    /// doesn't keep the others from showing.
    private func readDetails() {
        guard !isBusy, blocked == nil, let camera = cameraModel.camera else { return }
        let shown = items
        let previous = details
        previous?.cancel()
        isReadingDetails = true
        details = Task {
            await previous?.value
            for item in shown where thumbnails[item.id] == nil {
                guard !Task.isCancelled, blocked == nil, camera.isConnected else { break }
                do {
                    if let image = NSImage(data: try await camera.thumbnail(of: item.thumbnailFile)) {
                        thumbnails[item.id] = image
                    }
                } catch {
                    Log.ptp.error("thumbnail: \(String(describing: error), privacy: .public)")
                }
            }
            for item in shown where item.kind == .video && durations[item.id] == nil {
                guard !Task.isCancelled, blocked == nil, camera.isConnected else { break }
                do {
                    durations[item.id] = try await camera.duration(of: item.files[0])
                } catch {
                    Log.ptp.error("duration: \(String(describing: error), privacy: .public)")
                }
            }
            // Cancelled, whoever did it has taken over.
            if !Task.isCancelled { isReadingDetails = false }
        }
    }

    private func stopDetails() async {
        details?.cancel()
        await details?.value
        details = nil
        isReadingDetails = false
    }

    func download() {
        guard !isBusy, blocked == nil, let camera = cameraModel.camera else { return }
        let chosen = selected.filter { !isDownloaded($0) }
        guard !chosen.isEmpty else {
            message = "Already on this Mac."
            return
        }
        let needed = chosen.flatMap(wanted).filter { !file(for: $0).isDownloaded }
            .reduce(Int64(0)) { $0 + Int64($1.size - file(for: $1).partialSize) }
        if let free = freeSpace, free - Self.reserve < needed {
            message = "Not enough space on this Mac."
            return
        }
        isDownloading = true
        message = nil
        task = Task {
            await stopDetails()
            defer {
                isDownloading = false
                progress = [:]
                refreshDownloaded()
                readDetails()
            }
            for item in chosen {
                do {
                    try await download(item, from: camera)
                    progress[item.id] = nil
                    refreshDownloaded()
                    if item.kind == .video, replacesSound {
                        for file in wanted(item) { onClipDownloaded(self.file(for: file).destination) }
                    }
                } catch is CancellationError {
                    message = "Stopped. Download again to go on from here."
                    return
                } catch {
                    report("\(item.name) wasn't downloaded", error)
                    return
                }
            }
            message = "Downloaded \(Self.counted(chosen.count, chosen[0].kind))."
        }
    }

    private func download(_ item: CardItem, from camera: SonyCamera) async throws {
        let files = wanted(item)
        let total = Double(max(files.reduce(0) { $0 + $1.size }, 1))
        var done: UInt64 = 0
        for cardFile in files {
            let file = file(for: cardFile)
            if file.isDownloaded {
                done += cardFile.size
                continue
            }
            let handle = try file.openForWriting()
            defer { try? handle.close() }
            let start = file.partialSize
            done += start
            progress[item.id] = Double(done) / total
            try await camera.download(cardFile, from: start) { data in
                try handle.write(contentsOf: data)
                done += UInt64(data.count)
                progress[item.id] = Double(done) / total
            }
            try handle.synchronize()
            try file.finish()
        }
    }

    /// The chosen ones, as shown.
    var selected: [CardItem] { items.filter { selection.contains($0.id) } }

    /// How many of the chosen ones have a file that wasn't downloaded: a
    /// delete takes the RAW too, whatever `jpegOnly` says.
    var selectedNotDownloaded: Int {
        selected.count { !$0.files.allSatisfy { file(for: $0).isDownloaded } }
    }

    /// Deletes the chosen ones from the card, one at a time, each confirmed
    /// by the camera; stops at the first that isn't, then re-reads the card.
    func deleteSelected() {
        guard !isBusy, blocked == nil, let camera = cameraModel.camera else { return }
        let chosen = selected
        guard !chosen.isEmpty else { return }
        isDeleting = true
        message = nil
        task = Task {
            await stopDetails()
            var deleted = 0
            defer {
                isDeleting = false
                selection.subtract(chosen.map(\.id))
                let outcome = message
                load()
                message = outcome
            }
            for item in chosen {
                guard !Task.isCancelled, blocked == nil else {
                    message = "Stopped after \(deleted) of \(chosen.count)."
                    return
                }
                do {
                    // Sony asks for 600 ms between deletes.
                    if deleted > 0 { try await Task.sleep(for: .milliseconds(600)) }
                    try await camera.delete(item)
                    deleted += 1
                    Log.ptp.info("deleted \(item.name, privacy: .public) from the card")
                } catch is CancellationError {
                    message = "Stopped after \(deleted) of \(chosen.count)."
                    return
                } catch SonyCamera.ContentsError.deleteNotAllowed {
                    message = "The camera doesn't allow deleting now (\(deleted) of \(chosen.count) deleted)."
                    return
                } catch SonyCamera.ContentsError.deleteUnconfirmed {
                    message = "The camera didn't confirm deleting \(item.name); the list shows what's left."
                    Log.ptp.error("delete of \(item.name, privacy: .public) unconfirmed")
                    return
                } catch {
                    report("\(item.name) wasn't deleted (\(deleted) of \(chosen.count) deleted)", error)
                    return
                }
            }
            message = "Deleted \(Self.counted(deleted, chosen[0].kind)) from the card."
        }
    }

    func cancel() { task?.cancel() }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folders[kind] = url
        if let key = Self.folderKeys[kind] { UserDefaults.standard.set(url.path, forKey: key) }
        refreshDownloaded()
    }

    func reveal(_ item: CardItem) {
        NSWorkspace.shared.activateFileViewerSelecting(wanted(item).map { file(for: $0).destination })
    }

    /// The files a download brings.
    private func wanted(_ item: CardItem) -> [CardFile] {
        let withoutRAW = item.files.filter { !$0.isRAW }
        return jpegOnly && !withoutRAW.isEmpty ? withoutRAW : item.files
    }

    private func isDownloaded(_ item: CardItem) -> Bool { wanted(item).allSatisfy { file(for: $0).isDownloaded } }

    private func file(for file: CardFile) -> ClipFile {
        ClipFile(name: file.name, created: file.created, size: file.size, folder: folder)
    }

    private func refreshDownloaded() {
        downloaded = Set(items.filter(isDownloaded).map(\.id))
    }

    static func counted(_ count: Int, _ kind: CardItem.Kind) -> String {
        "\(count) \(kind == .photo ? "photo" : "clip")\(count == 1 ? "" : "s")"
    }

    private var freeSpace: Int64? {
        // The folder itself may not exist yet.
        var url = folder
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
        }
        return try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    private func report(_ text: String, _ error: any Error) {
        message = text + "."
        Log.ptp.error("\(text, privacy: .public): \(String(describing: error), privacy: .public)")
    }
}
