import AppKit
import CaptureCore
import Observation
import UniformTypeIdentifiers
import os

/// Copies of clips with the microphone's sound, made one at a time.  The
/// microphone file is proposed by name and length; the sound decides the
/// sync.  A clip the app isn't sure about waits for the user.
@MainActor
@Observable
final class MicSoundModel {
    enum State: Equatable {
        case finding, waiting, needsCheck, noMic, merging, done(URL), failed(String), stopped
    }

    struct Job: Identifiable {
        let id = UUID()
        let clip: URL
        var mic: URL?
        var sync: SyncResult?
        /// Shown and edited when not sure: "mic starts N ms before the clip".
        var offsetMS: Int = 0
        var state: State = .finding
        var progress = 0.0
    }

    private(set) var jobs: [Job] = []
    private(set) var isPaused = false

    /// Where microphone files may be: the clips' folder and the mic's.
    @ObservationIgnored var micFolders: () -> [URL] = { [] }
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var running: (id: Job.ID, merge: SoundMerge, task: Task<URL, any Error>)?
    @ObservationIgnored private let messages: MessageLog
    private static let offsetsKey = "camera-remote.micSound.clockOffsets.v1"

    init(messages: MessageLog) { self.messages = messages }

    var isMerging: Bool { running != nil }

    /// `automatic`: from a download, so a clip without a microphone file is
    /// left out quietly.
    func add(_ clips: [URL], automatic: Bool) {
        let fresh = clips.filter { clip in !jobs.contains { $0.clip == clip && !$0.isFinished } }
        guard !fresh.isEmpty else { return }
        Task {
            for clip in fresh {
                var job = Job(clip: clip)
                job.mic = await proposeMic(for: clip)
                if job.mic == nil {
                    if automatic {
                        Log.mic.notice("no mic file for \(clip.lastPathComponent, privacy: .public)")
                        continue
                    }
                    job.state = .noMic
                }
                jobs.append(job)
            }
            pump()
        }
    }

    func chooseClips() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        panel.directoryURL = micFolders().first
        panel.message = "Choose clips to copy with the microphone's sound"
        guard panel.runModal() == .OK else { return }
        add(panel.urls, automatic: false)
    }

    func chooseMic(for id: Job.ID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav]
        panel.directoryURL = jobs[index].mic?.deletingLastPathComponent() ?? micFolders().first
        guard panel.runModal() == .OK, let url = panel.url,
            let index = jobs.firstIndex(where: { $0.id == id })
        else { return }
        jobs[index].mic = url
        jobs[index].sync = nil
        jobs[index].state = .finding
        pump()
    }

    /// Starts a clip that waits for a check, with the offset as typed.
    func confirm(_ id: Job.ID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].mic != nil else { return }
        let offset = Double(jobs[index].offsetMS) / 1_000
        jobs[index].sync = SyncResult(offset: offset, driftPPM: 0, isSure: true, windows: jobs[index].sync?.windows ?? [])
        jobs[index].state = .waiting
        Log.mic.notice(
            "sound: \(self.jobs[index].clip.lastPathComponent, privacy: .public) confirmed by hand at \(self.jobs[index].offsetMS, privacy: .public) ms"
        )
        pump()
    }

    func setOffset(_ ms: Int, for id: Job.ID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].offsetMS = ms
    }

    func remove(_ id: Job.ID) {
        guard running?.id != id else { return }
        jobs.removeAll { $0.id == id }
    }

    func clearFinished() { jobs.removeAll(where: \.isFinished) }

    func pause() {
        isPaused = true
        running?.merge.pause()
    }

    func resume() {
        isPaused = false
        running?.merge.resume()
        pump()
    }

    /// Stops the running copy (its file is removed) and everything waiting.
    func stop() {
        isPaused = false
        running?.task.cancel()
        for index in jobs.indices where [.waiting, .finding].contains(jobs[index].state) {
            jobs[index].state = .stopped
        }
    }

    /// For quitting: stops and returns once nothing is measured or written
    /// and an unfinished file is gone.
    func stopAndWait() async {
        stop()
        await worker?.value
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    /// One step at a time: measure the next clip, or copy the next ready one.
    private func pump() {
        guard worker == nil else { return }
        worker = Task {
            defer { worker = nil }
            while true {
                if let index = jobs.firstIndex(where: { $0.state == .finding && $0.mic != nil }) {
                    await measure(jobs[index].id)
                } else if !isPaused, let index = jobs.firstIndex(where: { $0.state == .waiting && $0.sync != nil }) {
                    await merge(jobs[index].id)
                } else {
                    return
                }
            }
        }
    }

    private func measure(_ id: Job.ID) async {
        guard let job = jobs.first(where: { $0.id == id }), let mic = job.mic else { return }
        do {
            let sync = try await SoundSync.measure(clip: job.clip, mic: mic)
            Log.mic.notice(
                "sound: \(job.clip.lastPathComponent, privacy: .public) with \(mic.lastPathComponent, privacy: .public): offset \(sync.offset, privacy: .public) s, drift \(sync.driftPPM, privacy: .public) ppm, sure \(sync.isSure, privacy: .public), peaks \(sync.windows.map { "\($0.peak)/\($0.runnerUp)" }.joined(separator: " "), privacy: .public)"
            )
            // Only if nothing changed meanwhile: another file was chosen, or Stop.
            guard let now = jobs.first(where: { $0.id == id }), now.state == .finding, now.mic == mic else {
                Log.mic.notice("sound: \(job.clip.lastPathComponent, privacy: .public) changed while measuring; result dropped")
                return
            }
            update(id) {
                $0.sync = sync
                $0.offsetMS = Int((sync.offset * 1_000).rounded())
                $0.state = sync.isSure ? .waiting : .needsCheck
            }
            if sync.isSure { remember(clip: job.clip, mic: mic) }
        } catch {
            Log.mic.error("sound: measuring \(job.clip.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            update(id) { if $0.state == .finding, $0.mic == mic { $0.state = .failed("Couldn't read the sound.") } }
        }
    }

    private func merge(_ id: Job.ID) async {
        guard let job = jobs.first(where: { $0.id == id }), let mic = job.mic, let sync = job.sync else { return }
        let merge = SoundMerge(clip: job.clip, mic: mic, sync: sync)
        let task = Task.detached { try await merge.run() }
        running = (id, merge, task)
        update(id) { $0.state = .merging }
        let started = ContinuousClock.now
        let watcher = Task {
            while !Task.isCancelled {
                update(id) { $0.progress = merge.progress }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer {
            watcher.cancel()
            running = nil
        }
        do {
            let output = try await task.value
            Log.mic.notice(
                "sound: made \(output.lastPathComponent, privacy: .public) in \(String(describing: ContinuousClock.now - started), privacy: .public)"
            )
            update(id) {
                $0.state = .done(output)
                $0.progress = 1
            }
        } catch is CancellationError {
            Log.mic.notice("sound: stopped \(job.clip.lastPathComponent, privacy: .public)")
            update(id) { $0.state = .stopped }
        } catch {
            Log.mic.error("sound: \(job.clip.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            update(id) { $0.state = .failed(Self.describe(error)) }
            messages.post(.failure, "\(job.clip.lastPathComponent): the copy with the microphone's sound wasn't made.")
        }
    }

    private func update(_ id: Job.ID, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    // MARK: Pairing

    private func proposeMic(for clip: URL) async -> URL? {
        guard let clipStart = ClipFile.date(fromName: clip.lastPathComponent),
            let clipDuration = try? await SoundReader.duration(url: clip)
        else { return nil }
        var candidates: [MicCandidate] = []
        let folders = Set([clip.deletingLastPathComponent().standardizedFileURL] + micFolders().map(\.standardizedFileURL))
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files {
                guard let start = MicFile.date(fromName: file.lastPathComponent),
                    let duration = try? await SoundReader.duration(url: file)
                else { continue }
                candidates.append(MicCandidate(url: file, start: start, duration: duration))
            }
        }
        let offsets = UserDefaults.standard.array(forKey: Self.offsetsKey) as? [Double] ?? []
        return MicPairing.propose(
            clipStart: clipStart, clipDuration: clipDuration, candidates: candidates,
            clockOffset: MicPairing.clockOffset(from: offsets)
        ).first?.url
    }

    /// How far the Mac's clock was ahead of the camera's, for next time.
    private func remember(clip: URL, mic: URL) {
        guard let clipStart = ClipFile.date(fromName: clip.lastPathComponent),
            let micStart = MicFile.date(fromName: mic.lastPathComponent)
        else { return }
        var offsets = UserDefaults.standard.array(forKey: Self.offsetsKey) as? [Double] ?? []
        offsets.append(micStart.timeIntervalSince(clipStart))
        UserDefaults.standard.set(Array(offsets.suffix(5)), forKey: Self.offsetsKey)
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case SoundMerge.Failure.noSpace: "Not enough space on this Mac."
        case SoundMerge.Failure.noSoundTrack: "The clip has no sound track."
        case SoundMerge.Failure.check(let what): "The new file didn't check out: \(what)."
        default: "Couldn't make the copy."
        }
    }
}

extension MicSoundModel.Job {
    var isFinished: Bool {
        switch state {
        case .done, .failed, .stopped: true
        default: false
        }
    }
}
