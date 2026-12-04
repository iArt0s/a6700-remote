import AppKit
import CaptureCore
import Observation
import SonyRemote

/// The clips on the card, and downloading the chosen ones.
@MainActor
@Observable
final class ClipsModel {
    private(set) var clips: [CardClip] = []
    private(set) var thumbnails: [CardClip.ID: NSImage] = [:]
    private(set) var durations: [CardClip.ID: Double] = [:]
    private(set) var downloaded: Set<CardClip.ID> = []
    /// 0…1, for the clip being downloaded.
    private(set) var progress: [CardClip.ID: Double] = [:]
    private(set) var isLoading = false
    private(set) var isDownloading = false
    private(set) var isDeleting = false
    private(set) var message: String?
    var selection: Set<CardClip.ID> = []
    private(set) var folder: URL

    @ObservationIgnored private let cameraModel: CameraModel
    @ObservationIgnored private let capture: CaptureModel
    @ObservationIgnored private var task: Task<Void, Never>?
    private static let folderKey = "camera-remote.clips.folder.v1"
    /// Left free on the Mac.
    private static let reserve: Int64 = 2_000_000_000

    init(cameraModel: CameraModel, capture: CaptureModel) {
        self.cameraModel = cameraModel
        self.capture = capture
        folder =
            UserDefaults.standard.string(forKey: Self.folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL.moviesDirectory.appending(path: "A6700 Remote", directoryHint: .isDirectory)
    }

    var isBusy: Bool { isLoading || isDownloading || isDeleting }
    var selectedSize: UInt64 { clips.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.size } }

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
            defer { isLoading = false }
            do {
                let listed = try await camera.listClips().sorted { $0.created > $1.created }
                // Another card may reuse the IDs.
                if listed != clips {
                    thumbnails = [:]
                    durations = [:]
                }
                clips = listed
                selection.formIntersection(listed.map(\.id))
                refreshDownloaded()
            } catch {
                report("The camera didn't list its clips", error)
                return
            }
            // Pictures first: they're quick, the durations aren't.  One
            // unreadable clip doesn't keep the others from showing.
            for clip in clips where thumbnails[clip.id] == nil {
                guard !Task.isCancelled, blocked == nil, camera.isConnected else { return }
                do {
                    if let image = NSImage(data: try await camera.thumbnail(of: clip)) { thumbnails[clip.id] = image }
                } catch {
                    Log.ptp.error("thumbnail: \(String(describing: error), privacy: .public)")
                }
            }
            for clip in clips where durations[clip.id] == nil {
                guard !Task.isCancelled, blocked == nil, camera.isConnected else { return }
                do {
                    durations[clip.id] = try await camera.duration(of: clip)
                } catch {
                    Log.ptp.error("duration: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    func download() {
        guard !isBusy, blocked == nil, let camera = cameraModel.camera else { return }
        let chosen = clips.filter { selection.contains($0.id) && !file(for: $0).isDownloaded }
        guard !chosen.isEmpty else {
            message = "Already on this Mac."
            return
        }
        let needed = chosen.reduce(Int64(0)) { $0 + Int64($1.size - file(for: $1).partialSize) }
        if let free = freeSpace, free - Self.reserve < needed {
            message = "Not enough space on this Mac."
            return
        }
        isDownloading = true
        message = nil
        task = Task {
            defer {
                isDownloading = false
                progress = [:]
                refreshDownloaded()
            }
            for clip in chosen {
                do {
                    let file = file(for: clip)
                    let handle = try file.openForWriting()
                    defer { try? handle.close() }
                    var done = file.partialSize
                    progress[clip.id] = Double(done) / Double(max(clip.size, 1))
                    try await camera.download(clip, from: done) { data in
                        try handle.write(contentsOf: data)
                        done += UInt64(data.count)
                        progress[clip.id] = Double(done) / Double(max(clip.size, 1))
                    }
                    try handle.synchronize()
                    try file.finish()
                    progress[clip.id] = nil
                    refreshDownloaded()
                } catch is CancellationError {
                    message = "Stopped. Download again to go on from here."
                    return
                } catch {
                    report("\(clip.name) wasn't downloaded", error)
                    return
                }
            }
            message = "Downloaded \(chosen.count) clip\(chosen.count == 1 ? "" : "s")."
        }
    }

    /// The chosen clips, for the confirmation.
    var selectedClips: [CardClip] { clips.filter { selection.contains($0.id) } }

    /// How many of the chosen clips aren't on this Mac.
    var selectedNotDownloaded: Int { selectedClips.count { !downloaded.contains($0.id) } }

    /// Deletes the chosen clips from the card, one at a time, each confirmed
    /// by the camera; stops at the first that isn't, then re-reads the card.
    func deleteSelected() {
        guard !isBusy, blocked == nil, let camera = cameraModel.camera else { return }
        let chosen = selectedClips
        guard !chosen.isEmpty else { return }
        isDeleting = true
        message = nil
        task = Task {
            var deleted = 0
            defer {
                isDeleting = false
                selection.subtract(chosen.map(\.id))
                load()
            }
            for clip in chosen {
                guard !Task.isCancelled, blocked == nil else {
                    message = "Stopped after \(deleted) of \(chosen.count)."
                    return
                }
                do {
                    // Sony asks for 600 ms between deletes.
                    if deleted > 0 { try await Task.sleep(for: .milliseconds(600)) }
                    try await camera.delete(clip)
                    deleted += 1
                    Log.ptp.info("deleted \(clip.name, privacy: .public) from the card")
                } catch is CancellationError {
                    message = "Stopped after \(deleted) of \(chosen.count)."
                    return
                } catch SonyCamera.ContentsError.deleteNotAllowed {
                    message = "The camera doesn't allow deleting now (\(deleted) of \(chosen.count) deleted)."
                    return
                } catch SonyCamera.ContentsError.deleteUnconfirmed {
                    message = "The camera didn't confirm deleting \(clip.name); the list shows what's left."
                    Log.ptp.error("delete of \(clip.name, privacy: .public) unconfirmed")
                    return
                } catch {
                    report("\(clip.name) wasn't deleted (\(deleted) of \(chosen.count) deleted)", error)
                    return
                }
            }
            message = "Deleted \(deleted) clip\(deleted == 1 ? "" : "s") from the card."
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
        folder = url
        UserDefaults.standard.set(url.path, forKey: Self.folderKey)
        refreshDownloaded()
    }

    func reveal(_ clip: CardClip) {
        NSWorkspace.shared.activateFileViewerSelecting([file(for: clip).destination])
    }

    private func file(for clip: CardClip) -> ClipFile {
        ClipFile(name: clip.name, created: clip.created, size: clip.size, folder: folder)
    }

    private func refreshDownloaded() {
        downloaded = Set(clips.filter { file(for: $0).isDownloaded }.map(\.id))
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
