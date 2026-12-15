# A6700 Remote

Control a **Sony A6700** from a Mac over USB: live view, photo and video,
the camera's own menu, presets, clips off the card, a Mac microphone recorded
beside the video, and turning the camera on and off without touching it. Free, native (SwiftUI), no Sony software needed.

[По-русски](README.ru.md)

> A fork of [Simple Camera Remote](https://github.com/MarecekW/simple-camera-remote)
> by Marek Kramár (MIT), which does the hard part: live view, exposure, focus,
> stills and presets over USB. This project adds what's listed below.
> Not affiliated with, endorsed by or supported by Sony.

## What this fork adds

| | |
|---|---|
| **Video** | Photo/Video switch, record and stop, REC light and timer from the camera's own report, format, frame rate, quality, exposure, video settings in presets |
| **Card** | The photos or the videos on the card, one switch between them — picture, date, length or format, size — and downloading the ones you pick, resumable, never overwriting; deleting the ones you pick from the card, after a confirmation that says which aren't on the Mac yet |
| **Camera Menu** | The camera's own menu in a window, driven by the mouse: click a setting or use the on-screen pad; *Save to Camera…* and *Recall M1–M4…* |
| **Focus** | Click the live view or use the arrow keys to move the AF point; when the camera locks the focus area, the app says so |
| **S-Log** | Log Shooting on and off from the Video section, through the camera's menu |
| **Microphone** | Records a Mac microphone while video records: a lossless 32-bit WAV at the microphone's own rate, in the clips' folder, named by date and time |
| **Microphone sound** | Makes `<clip>_mic.MP4` beside a downloaded clip: the microphone's WAV as its only sound (24-bit), lined up by comparing it with the camera's sound, clock drift corrected. The picture, Sony's metadata track (lens, gyro) and its XML are kept byte for byte; the original isn't touched. In the Export window (Card…): *Add Clips…* under Microphone sound, or *Replace sound with mic* to do it after each download. A clip it isn't sure about waits for an offset typed by hand |
| **Photos** | *Save to*: each photo to the Mac and the card, or to the card only |
| **Video Out** | A window with the bare live view, for OBS to capture (*macOS Screen Capture → Window Capture*) and pass on to other apps as its Virtual Camera. Live-view quality, no sound |
| **Keep Live** | Off, the live view pauses a few seconds after its window is covered or minimised; on, or with Video Out open, it keeps running |
| **Power** | *Turn Off* by command, *Turn On* over Bluetooth |
| **Safety** | Mode, presets and power are blocked while recording; quitting asks first; lost connections are logged with battery and heat |

## What was tested

On one camera only: an A6700 on macOS 27 (Apple silicon), with a Viltrox 16mm
F1.8, in November 2026. Recording, the clip list, downloading and the power
cycle were checked on the camera, and in December 2026 clicking to focus in
the Camera Menu, the microphone recording, *Card only* photos, deleting a
clip from the card, Video Out through OBS's Virtual Camera, and replacing a
clip's sound with the microphone's on two recorded pairs (one of 4.8 GB, in
sync within a millisecond); the logic
has automated tests.

Not working or not checked: the aperture couldn't be set with that lens;
S&Q; the S-Log switch and picture profiles; saving to and recalling the
camera's memory slots; clips over 4 GB; waking the camera with its
power switch at OFF (it wakes only partly). **Other cameras are untested.**

## Setup

1. On the camera: **MENU › Setup › USB › USB Connection Mode › PC Remote**.
   Set it with the cable out: it's greyed out while connected.
2. Connect the camera by USB and open the app.

For *Turn On* / *Turn Off*:

1. **MENU › Network › Cnct./PC Remote › Cnct. while Power OFF › On**.
2. Start Bluetooth pairing on the camera, unplug USB, press **Turn On Camera**
   in the app and accept the pairing request on both.
3. Leave the camera's power switch **ON** and use the app's buttons. Waking
   took about 11 seconds. The battery charged while the camera was off.

The first time a microphone is chosen (Video › Mic), macOS asks to allow it.

Quit other camera software: the camera takes one remote at a time.

## Build

Needs macOS 14+, **Xcode** (the Command Line Tools lack SwiftUI's macros).

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
./scripts/make-app.sh
open "build/A6700 Remote.app"
```

The app is signed ad hoc, so on another Mac it has to be allowed in
System Settings › Privacy & Security.

## How it works

The camera speaks Sony's PTP extension; the app sends it through macOS's
ImageCaptureCore. Notes: [hardware](docs/HARDWARE_NOTES.md),
[values](docs/PROPERTY_VALUES.md), [video, clips and power](docs/superpowers/specs/2026-11-29-video-mode-design.md).

**Careful when experimenting:** wrong parameters crash the A6700. `0x923C`
with guessed parameters and preset slots outside 1–3 are known to.

## Credits

- [Simple Camera Remote](https://github.com/MarecekW/simple-camera-remote) — Marek Kramár; the base of this app.
- [alpha2go](https://github.com/Knallli/alpha2go) — card contents, movie button.
- [AlphaLink](https://github.com/nulltrope/alphalink) — waking over Bluetooth LE, power off by command.
- [libgphoto2](http://gphoto.org) and Sony's Camera Remote SDK documentation — names and values. No SDK code is used or shipped.

Written with Claude. Licence: [MIT](LICENSE).
