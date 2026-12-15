# Replace a clip's sound with the Mac microphone's recording

Date: 2026-12-15. Status: draft, waiting for the user's approval.
Reference: https://github.com/gyroflow/mp4-merge (MIT/Apache-2.0) for Sony MP4 layout.

## Intent

The app already records a Mac microphone to a WAV beside each clip
(`MicModel`, `MicRecording`, `MicFile`), because the external microphone
sounds better than the camera's. Today the user has to line the WAV up with
the clip by hand in an editor. This feature makes, inside the app, a copy of
a downloaded clip whose sound is the microphone's, lined up in time, with
the picture untouched.

## Decided with the user

- Optional: the original clip is never changed; a new file is made beside it.
- The new file has **only** the microphone's sound. The camera's sound is not
  kept as a second track: the original still has it.
- Container stays **MP4**, like the camera's own files.
- Picture is copied as is (no re-encode), so quality is identical.
- **Everything else in the camera's file is kept too** (user's choice,
  2026-12-15): the Sony real-time metadata track with gyro and lens data and
  the XML block. So the new file is made by editing the MP4's structure, not
  by AVAssetWriter.
- Sound: uncompressed LPCM, 48 kHz, **24-bit** (my call, the user did not
  object; the camera writes 16-bit, the mic WAV is 32-bit float).
- Progress bar with pause, resume and stop.
- Entry points: **both** a window that works on any clip already on the Mac
  (A) and a switch in the card window that runs it right after a download
  (B), which hands the clips to the same window and queue.

## Goals

- Lined-up sound without the user measuring anything, when the recording
  has sound the camera also heard.
- Same picture, same frame rate and length as the original; plays in
  QuickTime and opens in Resolve / Final Cut / Premiere.
- Never a silently wrong sync: when the app isn't sure, it says so and
  waits for the user.

## Non-goals

- Re-encoding video, changing resolution or codec.
- Mixing camera and microphone, levels, noise reduction.
- A built-in player to audition the sync (the user checks the result in
  QuickTime).
- Setting the camera's clock (no documented command; never guess commands).
- Photos.

## Anti-goals (a failure even if it "works")

- The original clip changed, moved or deleted.
- A finished-looking file with sound off by more than a frame and no warning.
- A half-written file left with the final name after stop, failure or quit.

## Facts found (2026-12-15, on the user's files in `~/Documents/App's Folder/Sony A6700/videos`)

- Camera clips: MP4, H.264 3840×2160 25 fps, sound LPCM 48 kHz 2 ch 16-bit.
  Downloaded names: `<camera date>_<camera name>.MP4`, e.g.
  `2026-12-15_20-33-30_C0022.MP4` (`ClipFile` in `ClipsModel`).
- Mic WAVs: `<Mac date>_mic.wav`, LPCM 48 kHz 2 ch 32-bit float, in the
  clips' folder.
- **The camera's clock is about 12 minutes behind the Mac's** (C0022 named
  20-33-30, its WAV 20-45-37; C0021 16-49-32 vs 17-01-33). Names can't line
  the files up; they only help find the pair.
- AVAssetWriter writes MP4 with 24-bit LPCM and reads it back as LPCM
  (tested on this Mac).
- Sync by comparing sound envelopes (1 kHz mean |x|, normalised,
  cross-correlation), prototype on the two pairs:
  - C0021 (264 s, speech): mic starts 464 ms before the clip, peak 0.72 vs
    next best 0.55. Measured again at 120 s → 466 ms, at 230 s → 468 ms:
    clocks drift about 17 ppm (≈ 60 ms an hour, more than a frame).
  - C0022 (5 s, near silence): 652 ms, peak 0.15 vs 0.14 — not trustworthy.
  - In both pairs the WAV ends about 0.19 s before the clip ends.
- Besides picture and sound, the camera's MP4 has a Sony real-time metadata
  track (handler `meta`, samples `rtmd`: per-frame lens, exposure and, on
  this body, gyro data used by Catalyst Browse / Gyroflow) and a file-level
  XML block (`nrtm`). AVFoundation doesn't show the `rtmd` track, so an
  AVAssetWriter copy drops both. **Open question for the user.**
- Earlier hand-made merges of C0021 exist (`_mic.mov`, `_mic.mp4` with ALAC);
  they are not touched.

## Approaches considered

1. **Edit the MP4 ourselves (picked by the user).** The new file is a copy of
   the original with the microphone's sound appended and only the sound
   track's index replaced; every other track and block stays byte for byte.
   Small own MP4 box code in Swift; Accelerate and AVFoundation for reading
   sound and measuring sync.
1a. AVAssetReader/AVAssetWriter passthrough copy: simpler, but drops the
   Sony `rtmd` track (gyro, lens) and the XML, which AVFoundation doesn't
   see. Dropped after the user said that data must stay.
2. AVMutableComposition + AVAssetExportSession passthrough: less code, but
   coarse progress, no pause, and passthrough can't take a 32-bit float WAV
   into MP4. Doesn't meet the request.
3. Bundled ffmpeg: an extra dependency, and it drops Sony's `rtmd` track
   too. Dropped.
4. Existing tools, searched 2026-12-15: no Swift library edits MP4 indexes
   (DigiDNA/ISOBMFF reads only; mp4box, mp4-atom are Rust, mp4ff Go).
   gyroflow/mp4-merge (Rust, MIT/Apache-2.0) joins Sony/GoPro files keeping
   all tracks; it doesn't replace sound, but its code is a reference for how
   these files are laid out. LosslessCut drives ffmpeg. Nothing to reuse
   directly; bundling Rust into this SwiftPM app isn't worth it.

## Design

### Core (in `CaptureCore`, unit-tested, no UI)

- **`SoundSync`**: from two mono Float streams at a common rate, finds the
  lag of the mic relative to the clip by envelope cross-correlation (coarse,
  1 ms), refined at sample level around the peak. Measures in three windows
  (start, middle, end; 30 s each, or the whole clip if shorter) and returns
  offset, drift (ppm, from the windows' offsets) and a confidence (peak vs
  best elsewhere, and agreement between windows). Search range: mic may
  start up to 10 s before or 2 s after the clip.
- **`MicPairing`**: among the WAVs in the clip's folder, proposes the one for
  a clip: duration close to the clip's (WAV from 1 s shorter to 10 s longer)
  and start-time difference close to the camera-clock offset learned from
  earlier pairs (default: any difference within ±1 h, nearest first). The
  user can always pick another WAV.
- **`MP4Boxes`**: reads the box tree of an MP4 (32- and 64-bit sizes) and
  writes a changed `moov`. Only what this feature needs: find the sound
  `trak`, rebuild its `stsd` entry, `stts`, `stsc`, `stsz`, `co64`, and its
  `mdhd`/`tkhd` durations; everything else is copied as raw bytes.
- **`SoundMerge`** (async, cancellable, pausable):
  1. Clone the original to `<clip stem>_mic.MP4.partial` in the same folder
     (APFS clone: instant, no extra space; a plain copy with progress if the
     volume can't clone).
  2. Append one new `mdat` (64-bit size) with the microphone's sound:
     read the WAV, convert to 48 kHz stereo (mono duplicated; another rate
     converted), apply offset and drift correction (resampling by the
     measured ppm), pad with silence where the mic started late or stopped
     early, exactly the clip's sound duration, 24-bit LPCM, in chunks of
     about 1 s. Progress = sound written / clip duration.
  3. Append a new `moov` equal to the old one except the sound track now
     points at the new chunks with a 24-bit sample entry; turn the old
     `moov` into a `free` box of the same size. The old camera sound stays
     in the file as unused bytes (about 0.7 GB per hour of clip).
  4. Check: AVFoundation opens it, sees picture and exactly one sound track, 24-bit, of the
     clip's duration; the `rtmd` track and XML bytes are identical to the
     original's. Then rename to `<stem>_mic.MP4` (`-2`, `-3`… if taken:
     nothing is overwritten) and set the file's dates to the original's.
  On stop or failure the `.partial` is deleted. Free-space check before
  starting: sound size plus a margin (plus the clip's size if it can't be
  cloned). Must handle clips over 4 GB (C0021 is 4.8 GB): 64-bit offsets.
  Which sample entry to write for 24-bit LPCM (the form Sony uses for its
  16-bit sound, or the one AVAssetWriter wrote in the 2026-12-15 test) is
  chosen by checking that QuickTime, AVFoundation and Resolve read it.

### App

- **Window "Microphone Sound"** (new `Window` scene, opened from the Video
  menu and from the card window). Shows a queue of clips; for each: clip,
  proposed WAV (changeable), found offset and confidence, state (waiting /
  measuring / merging with progress / done / needs a check / failed /
  stopped). Buttons: Add Clips…, Start, Pause/Resume, Stop, Show in Finder.
  A manual offset field (ms) per clip for when the sync isn't sure.
- **Card window (Videos)**: a switch "Replace sound with mic after download",
  remembered. After each clip downloads, it's added to the queue and the
  window opens; downloads and merging can run at the same time.
- **Not sure** (low confidence or no WAV found): the clip waits in the queue
  as "needs a check" with the best guess filled in; nothing is written until
  the user confirms or edits the offset and presses Start. Confident ones
  start on their own.
- Pause holds the writer open; quitting the app during a merge stops it
  (deletes the `.partial`) after asking.
- Logs under the app's subsystem: pair chosen, offset, drift, confidence,
  timings, result.

### Tests

- `SoundSync` with synthetic signals: known offset (positive, negative),
  drift, mono vs stereo, silence → low confidence.
- `MicPairing` with made-up names and durations, including the 12-minute
  camera clock offset.
- `MP4Boxes`: read and write back a generated MP4 unchanged byte for byte;
  32/64-bit sizes; `stco` → `co64`.
- `SoundMerge` end to end on a tiny MP4 generated in the test (video +
  16-bit sound + an extra metadata track) and a generated WAV: video and
  metadata bytes unchanged, 24-bit stereo sound, same duration, `.partial`
  gone after stop.
- By hand, on the user's real pairs C0021 and C0022.

## Settled after the builder check (my calls unless marked)

- **Where WAVs are looked for:** the clip's folder and the microphone's
  recording folder (`MicModel.folder`); "Choose WAV…" opens a file panel
  anywhere.
- **Camera-clock offset:** remembered across launches (one value, not per
  camera), taken as the median of the last 5 confident pairs; the ±1 h
  default until there is one. A stale value only reorders proposals; the
  sync itself comes from the sound.
- **Mode B and clips without a WAV:** a downloaded clip with no candidate WAV
  is not queued and nothing opens; the window opens only when something was
  queued. Clips added by hand with no WAV show "no WAV" and wait.
- **Queue:** one merge at a time; a download may run alongside. Pause, Stop
  and the free-space check are per running job; Stop all clears the queue.
- **Drift:** applied only for clips of 2 min or longer when the three windows
  agree (offsets on one line within 2 ms); otherwise drift 0. If a window
  disagrees by more than one frame (40 ms at 25 fps) beyond the drift line,
  the clip "needs a check".
- **Manual offset:** absolute, in ms, "mic starts N ms before the clip"
  (negative = after), prefilled with the found value; drift 0 for manual
  entries.
- **Quit during a merge:** folded into the existing quit alert in
  `applicationShouldTerminate`.
- **Picture and metadata:** untouched bytes, so colour tags, timescale,
  frame timing, edit lists, `rtmd` and XML stay as the camera wrote them.

## Left to the builder

- The confidence threshold: start from the two real pairs (0.72/0.55 good,
  0.15/0.14 bad) and tune on more recordings.
- How to compute correlation fast (vDSP / FFT) and the refining step.
- Exact UI layout and wording, following the app's existing windows.

## Follow-ups noticed (not part of this feature)

- The mic stops about 0.19 s before the clip ends: stopping the mic after
  the camera confirms the stop would remove the padded silence.

## Change after the user's check (2026-12-15): one Export window

The user found the separate window popping up after each download too much
("очень много всплывающих окон") and wants everything in the export window.
Approved layout:

- The card window is titled **Export**; "Card…" opens it as before.
- A **Microphone sound** section at the bottom of that window (videos) holds
  the queue: rows, progress, Pause/Stop, manual offset, Show in Finder, and
  "Add Clips…" for clips already on the Mac. It works without a camera.
- The separate Microphone Sound window and its Window-menu item are removed;
  nothing opens after a download.
- Camera Menu and Video Out stay separate windows (Video Out is captured by OBS).
