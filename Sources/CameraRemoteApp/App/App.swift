import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set once the window appears; consulted when quitting.
    var capture: CaptureModel?
    /// Set with `capture`; its dials are handed back when quitting.
    var camera: CameraModel?
    /// Set with `capture`; its file is closed before quitting.
    var mic: MicModel?
    /// Set with `capture`; a copy being made is stopped before quitting.
    var micSound: MicSoundModel?

    override init() {
        // A bare Swift Package executable has no bundle name, so AppKit would
        // title the menu bar "camera-remote-app"; set the real name before
        // NSApp builds it.
        ProcessInfo.processInfo.processName = "A6700 Remote"
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Dark AppKit controls (menus, pickers) to match the SwiftUI views.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // A bare executable has no bundle .icns, so the Dock would show the
        // generic one; the art comes from scripts/make-icon.swift.
        if !AppInfo.isAssembledApp, let icon = AppInfo.icon { NSApp.applicationIconImage = icon }
        // A bare executable started from a terminal isn't a regular app until
        // told so: without this its window looks active but keystrokes go to
        // the terminal.  Harmless in the assembled .app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// A capture still transferring or saving finishes first: quitting
    /// mid-transfer would leave its files only on the card.  Then the
    /// camera's dials are handed back, so the camera works on its own again.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard
            capture?.isCapturing == true || camera?.state == .connected || mic?.isRecording == true
                || micSound?.isMerging == true
        else { return .terminateNow }
        let recording = camera?.camera.flatMap { $0.isConnected && $0.isRecording ? $0 : nil }
        if recording != nil, !Self.confirmsStopping() { return .terminateCancel }
        if micSound?.isMerging == true, !Self.confirmsStoppingCopy() { return .terminateCancel }
        Task {
            await micSound?.stopAndWait()
            if let recording {
                do {
                    try await recording.setRecording(false)
                } catch {
                    // Handing the dials back could cut the clip: stay open.
                    Self.reportNotStopped()
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
            }
            await mic?.stop()
            await capture?.waitUntilIdle()
            await camera?.handBackDials()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private static func confirmsStopping() -> Bool {
        let alert = NSAlert()
        alert.messageText = "The camera is recording."
        alert.informativeText = "Stop recording and quit?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Stop and Quit")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static func confirmsStoppingCopy() -> Bool {
        let alert = NSAlert()
        alert.messageText = "A copy with the microphone's sound is being made."
        alert.informativeText = "Stop it and quit? Its unfinished file is removed; the original clip stays as it is."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Stop and Quit")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static func reportNotStopped() {
        let alert = NSAlert()
        alert.messageText = "The camera didn't confirm that it stopped recording."
        alert.informativeText = "Stop it on the camera, then quit again."
        alert.runModal()
    }
}

@main
struct CameraRemoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var camera: CameraModel
    @State private var settings: AppSettings
    @State private var capture: CaptureModel
    @State private var liveView: LiveViewModel
    @State private var messages: MessageLog
    @State private var controls: CameraControls
    @State private var zoomPositions: ZoomPositions
    @State private var keyboardShortcuts: KeyboardShortcuts
    @State private var review: ReviewModel
    @State private var shortcutBindings: ShortcutBindings
    @State private var presets: PresetModel
    @State private var movie: MovieModel
    @State private var waker: CameraWaker
    @State private var clips: ClipsModel
    @State private var menu: MenuModel
    @State private var videoOut = VideoOut()
    @State private var micSound: MicSoundModel

    init() {
        let messages = MessageLog()
        let camera = CameraModel(messages: messages)
        let settings = AppSettings()
        let capture = CaptureModel(camera: camera, settings: settings, messages: messages)
        let controls = CameraControls(messages: messages)
        controls.isCapturing = { capture.isCapturing }
        _camera = State(initialValue: camera)
        _settings = State(initialValue: settings)
        _messages = State(initialValue: messages)
        _capture = State(initialValue: capture)
        _controls = State(initialValue: controls)
        _zoomPositions = State(initialValue: ZoomPositions(messages: messages))
        let presets = PresetModel(messages: messages)
        capture.isShutterInUse = { controls.isUsingShutter }
        capture.isRecallingPreset = { presets.isApplying }
        _presets = State(initialValue: presets)
        let clips = ClipsModel(cameraModel: camera, capture: capture, settings: settings)
        _clips = State(initialValue: clips)
        let mic = MicModel(messages: messages)
        mic.folder = { clips.folder(for: .video) }
        let micSound = MicSoundModel(messages: messages)
        micSound.micFolders = { [clips.folder(for: .video)] }
        clips.onClipDownloaded = { micSound.add([$0], automatic: true) }
        _micSound = State(initialValue: micSound)
        _waker = State(initialValue: CameraWaker { camera.state != .noCamera })
        let movie = MovieModel(cameraModel: camera, messages: messages, mic: mic)
        let menu = MenuModel(cameraModel: camera, movie: movie)
        movie.isMenuOpen = { menu.isOpen }
        _movie = State(initialValue: movie)
        _menu = State(initialValue: menu)
        let review = ReviewModel()
        let liveView = LiveViewModel()
        _liveView = State(initialValue: liveView)
        controls.currentFrames = { liveView.cameraFrames }
        menu.moveAFPoint = { x, y, camera in
            controls.moveAFPoint(x: x, y: y, frames: liveView.cameraFrames, on: camera)
        }
        let shortcutBindings = ShortcutBindings()
        _review = State(initialValue: review)
        _shortcutBindings = State(initialValue: shortcutBindings)
        _keyboardShortcuts = State(
            initialValue: KeyboardShortcuts(
                camera: camera, capture: capture, controls: controls, bindings: shortcutBindings, review: review,
                liveView: liveView, messages: messages, menu: menu))
    }

    var body: some Scene {
        Window("A6700 Remote", id: "main") {
            ContentView(
                camera: camera, liveView: liveView, capture: capture, settings: settings, messages: messages,
                controls: controls, zoomPositions: zoomPositions, review: review, presets: presetContext, movie: movie,
                waker: waker, clips: clips
            )
            .environment(videoOut)
            .frame(minWidth: Layout.minimumWindowSize.width, minHeight: Layout.minimumWindowSize.height)
            .onAppear {
                appDelegate.capture = capture
                appDelegate.camera = camera
                appDelegate.mic = movie.mic
                appDelegate.micSound = micSound
                keyboardShortcuts.install()
            }
        }
        .commands {
            CameraCommands(camera: camera, capture: capture, controls: controls, zoomPositions: zoomPositions)
            CommandMenu("Presets") {
                PresetMenuItems(context: presetContext, showsShortcuts: true)
            }
        }
        Window("Export", id: ClipsView.windowID) {
            ClipsView(model: clips, micSound: micSound)
        }
        Window("A6700 Video Out", id: VideoOut.windowID) {
            VideoOutView(liveView: liveView, videoOut: videoOut)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        Window("Camera Menu", id: MenuView.windowID) {
            MenuView(model: menu, liveView: liveView, movie: movie, controls: controls)
        }
        Settings {
            SettingsView(settings: settings, shortcuts: shortcutBindings)
        }
    }

    private var presetContext: PresetContext {
        PresetContext(
            presets: presets, cameraModel: camera, liveView: liveView, controls: controls, capture: capture)
    }
}
