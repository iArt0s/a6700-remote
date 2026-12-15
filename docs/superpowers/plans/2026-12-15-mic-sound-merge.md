# Microphone Sound Merge Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make, beside a downloaded clip, `<stem>_mic.MP4` whose only sound is the Mac microphone's WAV, lined up by sound, with every other byte of the camera's file kept.

**Architecture:** Pure logic in `CaptureCore` (sync, pairing, MP4 boxes, the merge job), tested with Swift Testing; the app adds a queue model, a window and a switch in the card window.

**Commits:** only when the user asks (their standing rule); each task's commit step means "ready to commit".

**Tech Stack:** Swift 6.2 SwiftPM, warnings as errors; AVFoundation, Accelerate, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-15-mic-sound-merge-design.md`

## Global Constraints

- The original clip is never written, moved or deleted.
- Output: MP4, same folder, `<stem>_mic.MP4`, then `-2`, `-3`…; never overwrite; work in `<name>.partial`, deleted on stop/failure.
- Sound: one track, LPCM 48 kHz stereo 24-bit, `ipcm` sample entry with `pcmC` (little endian, 24) and `chnl`, as AVAssetWriter writes it (seen 2026-12-15).
- Every box except the sound track's `trak` is copied byte for byte; old `moov` becomes `free` of equal size.
- 64-bit offsets (`co64`, 64-bit `mdat` size); clips over 4 GB.
- Mic starts up to 10 s before / 2 s after the clip; windows 30 s at start, middle, end.
- Drift only for clips ≥ 120 s whose three offsets lie on a line within 2 ms; a window off that line by > 40 ms → not sure.
- Manual offset: absolute ms, "mic starts N ms before the clip", drift 0.
- Logs: `Log.mic` category, `privacy: .public` for numbers and file names.
- Build: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build --scratch-path .build/xcode`; tests `swift test --scratch-path .build/xcode --no-parallel`.

## Review Focus

1. Mono WAV, or a WAV at 44.1/96 kHz → converted to 48 kHz stereo, no crash.
2. WAV shorter than the clip at either end → silence padded, exact clip duration.
3. Clip whose `moov` is at the start (not Sony's layout) → still works: new `moov` appended, old one freed.
4. Disk full mid-write → failure reported, `.partial` removed, original untouched.
5. Stop while paused → stops at once, `.partial` removed.

---

### Task 1: Reading sound and finding the offset (`SoundSync`)

**Files:**
- Create: `Sources/CaptureCore/Sound/SoundReader.swift`, `Sources/CaptureCore/Sound/SoundSync.swift`
- Test: `Tests/CaptureCoreTests/Sound/SoundSyncTests.swift`

**Interfaces:**
- Produces:
  - `enum SoundReader { static func mono(url: URL, from: Double, seconds: Double, rate: Double = 48_000) async throws -> [Float]; static func duration(url: URL) async throws -> Double }` (AVAssetReader, output 16-bit int mono 48 kHz converted to Float — float output gave NaN on Sony files).
  - `struct SyncWindow: Sendable { let at: Double; let lag: Double; let peak: Float; let runnerUp: Float }`
  - `struct SyncResult: Sendable, Equatable { let offset: Double; let driftPPM: Double; let isSure: Bool; let windows: [SyncWindow] }` — `offset` seconds, positive = mic starts before clip, at clip time 0.
  - `enum SoundSync { static func lag(clip: [Float], mic: [Float], rate: Double, before: Double = 10, after: Double = 2) -> SyncWindow; static func combine(_ windows: [SyncWindow], clipDuration: Double) -> SyncResult; static func measure(clip: URL, mic: URL) async throws -> SyncResult }`
- [ ] Tests (synthetic noise bursts at 48 kHz): `findsMicStartingBefore` (mic = 1.5 s silence-ish noise + clip signal → lag 1.5 ± 0.001), `findsMicStartingAfter` (lag −0.3), `silenceIsNotSure` (both near-zero → `combine(...).isSure == false`), `driftFromThreeWindows` (lags 0.464, 0.466, 0.468 at 0, 120, 230 s, duration 264 → driftPPM ≈ 17.4 ± 1, offset 0.464), `noDriftUnderTwoMinutes` (duration 60 → driftPPM 0), `outlierWindowNotSure` (middle window off by 0.1 s → isSure false).
- [ ] Run, see them fail; implement: 1 kHz envelope (mean |x| per 48 samples, normalised), cross-correlation via vDSP over the lag range, then refine at sample level ±2 ms around the peak on the raw signal; sure when peak ≥ 0.3 and peak − runnerUp ≥ 0.1 (threshold from C0021 0.72/0.55 vs C0022 0.15/0.14; runner-up = best more than 20 ms from the peak).
- [ ] Tests pass; commit "Find the microphone's offset from the sound".

### Task 2: Proposing the WAV for a clip (`MicPairing`)

**Files:**
- Create: `Sources/CaptureCore/Sound/MicPairing.swift`
- Modify: `Sources/CaptureCore/Session/MicFile.swift` (add `static func date(fromName:) -> Date?`), `Sources/CaptureCore/Session/ClipFile.swift` (add `static func date(fromName:) -> Date?`); both parse `yyyy-MM-dd_HH-mm-ss` as wall time in UTC so the two compare as clocks.
- Test: `Tests/CaptureCoreTests/Sound/MicPairingTests.swift`

**Interfaces:**
- Produces: `struct MicCandidate: Sendable, Equatable { let url: URL; let start: Date; let duration: Double }`; `enum MicPairing { static func propose(clipStart: Date, clipDuration: Double, candidates: [MicCandidate], clockOffset: Double?) -> [MicCandidate]; static func clockOffset(from pairs: [Double]) -> Double? }` (median of last 5).
- [ ] Tests: `prefersTwelveMinuteOffset` (clip `2026-12-15_20-33-30`, 5.28 s; WAVs 20-45-37 5.75 s and 20-33-31 60 s; offset 727 → first is 20-45-37), `durationRule` (WAV 3 s for a 5.28 s clip rejected; 15 s rejected; 6 s kept), `withinAnHourWithoutOffset`, `parsesNames` (`2026-12-15_20-45-37_mic.wav`, `-2` suffix, `2026-12-15_20-33-30_C0022.MP4`).
- [ ] Fail → implement → pass; commit "Propose the microphone file for a clip".

### Task 3: MP4 boxes (`MP4Boxes`)

**Files:**
- Create: `Sources/CaptureCore/Sound/MP4Boxes.swift`
- Test: `Tests/CaptureCoreTests/Sound/MP4BoxesTests.swift`

**Interfaces:**
- Produces:
  - `struct MP4Box { let type: String; let offset: UInt64; let headerSize: Int; let size: UInt64 }`; `enum MP4Boxes { static func top(in: FileHandle) throws -> [MP4Box]; static func children(of: Data) throws -> [(type: String, range: Range<Int>)] }`
  - `enum SoundTrackEdit { static func rewrite(moov: Data, chunks: [(offset: UInt64, frames: UInt32)], sampleRate: UInt32, channels: UInt16, bits: UInt16) throws -> Data }` — finds the `trak` whose `hdlr` is `soun`, replaces its `stsd` with the `ipcm` entry, `stts` (one entry: count = total frames, delta 1), `stsc` (one entry per run of equal chunk sizes), `stsz` (sample size = bytes per frame), drops `stco`, writes `co64`; updates `mdhd` timescale/duration (48 000, total frames) and `tkhd` duration (in `mvhd` timescale); fixes sizes of every parent box; all other bytes identical.
- [ ] Tests: `roundTripsUntouched` (MP4 made by AVAssetWriter in the test: children parse and reassemble equal), `rewritesSoundOnly` (after rewrite, the video `trak` bytes are identical; AVFoundation reads one sound track, `ipcm`, 24-bit), `noSoundTrackThrows`.
- [ ] Fail → implement → pass; commit "Edit an MP4's sound track index".

### Task 4: The merge job (`SoundMerge`)

**Files:**
- Create: `Sources/CaptureCore/Sound/SoundMerge.swift`
- Test: `Tests/CaptureCoreTests/Sound/SoundMergeTests.swift`

**Interfaces:**
- Consumes: Tasks 1–3.
- Produces: `final class SoundMerge: @unchecked Sendable { init(clip: URL, mic: URL, sync: SyncResult); var progress: Double { get }; func pause(); func resume(); func run() async throws -> URL }` — cancellation via `Task.cancel()`; `static func outputURL(for clip: URL) -> URL`; `enum Failure: Error { case noSpace, noSoundTrack, check(String) }`.
- Steps inside `run`: free-space check; `clonefile` (fallback `copyItem`) to `.partial`; append 64-bit `mdat` with 1 s chunks of 24-bit little-endian interleaved stereo built from the WAV (AVAudioFile + AVAudioConverter to 48 kHz stereo Float, rate scaled by `1 + driftPPM/1e6`, offset applied, silence padding, exactly round(clipSoundDuration × 48 000) frames); append rewritten `moov`; mark old `moov` as `free`; check (AVFoundation: one sound track 24-bit, duration within 1 frame; every non-sound `trak` bytes equal); rename; set dates.
- [ ] Tests: `mergesKeepingOtherTracks` (generated MP4 with video + 16-bit sound, generated WAV with a tone starting 0.5 s in, sync offset 0.5: output has one sound track 24-bit 48 kHz, duration equal, video `trak` bytes equal, tone starts at clip time 0 ± 1 ms), `monoAndOtherRates` (mono 44.1 kHz WAV works), `padsShortWav`, `stopRemovesPartial` (cancel while paused → no `.partial`, no output), `neverOverwrites` (existing `_mic.MP4` → `_mic-2.MP4`).
- [ ] Fail → implement → pass; commit "Make a copy of a clip with the microphone's sound".

### Task 5: Queue model, window, card switch, quit

**Files:**
- Create: `Sources/CameraRemoteApp/Models/MicSoundModel.swift`, `Sources/CameraRemoteApp/MicSound/MicSoundView.swift`
- Modify: `App/App.swift` (scene `Window("Microphone Sound", id: MicSoundView.windowID)`, model wiring, quit alert in `applicationShouldTerminate` when a merge runs), `App/CameraCommands.swift` (menu item "Microphone Sound…"), `Models/ClipsModel.swift` (`var replacesSound: Bool` remembered under `camera-remote.clips.replaceSound.v1`; `var onClipDownloaded: (URL) -> Void`), `Clips/ClipsView.swift` (toggle "Replace sound with mic after download" in Videos), `README.md`, `README.ru.md` if present.
- Model: `@Observable @MainActor final class MicSoundModel { struct Job: Identifiable { id, clip, mic: URL?, sync: SyncResult?, manualOffsetMS: Int?, state } ; enum State { waiting, measuring, needsCheck, merging(Double), paused(Double), done(URL), failed(String), stopped }; func add(_ clips: [URL], automatic: Bool); func start(); func pause(); func resume(); func stop(); func chooseMic(for:); var isMerging: Bool }`; one job at a time; clock offset kept under `camera-remote.micSound.clockOffsets.v1`; automatic adds skip clips without a candidate; sure jobs start themselves, not-sure ones wait.
- [ ] Build; launch; by hand: Add Clips… with C0022 → WAV proposed, offset shown; window opens from the card window after a download with the switch on.
- [ ] Commit "Microphone Sound window and the card window's switch".

### Task 6: Check on the user's files

- [ ] Run on C0021 (4.8 GB) and C0022; outputs go beside the clips by design, originals untouched. Check: one sound track, 24-bit; `rtmd` track and XML bytes identical (compare `trak` bytes); plays in QuickTime; offset logged ≈ 464 ms for C0021; time taken; file size ≈ clip + 24-bit sound.
- [ ] Resolve opens the file (via the Resolve MCP if available) — else listed as for the user to check.
- [ ] Full test run; package `APP_VERSION=0.2.0-video.24`.
