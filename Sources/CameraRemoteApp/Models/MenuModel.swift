import CoreGraphics
import Foundation
import ImageIO
import Observation
import SonyRemote

/// The Camera Menu window: the camera's screen, and presses sent to it.
@MainActor
@Observable
final class MenuModel {
    private(set) var image: CGImage?
    /// A shooting screen, whose icons can be clicked.
    private(set) var showsIcons = false
    private(set) var problem: String?
    /// Why the last click did nothing.
    private(set) var hint: String?
    private(set) var isOpen = false

    @ObservationIgnored private let cameraModel: CameraModel
    @ObservationIgnored private let movie: MovieModel
    /// Presses wait here, so quick ones keep their order.
    @ObservationIgnored private var queue: [Action] = []

    @ObservationIgnored private var running: Task<Void, Never>?
    /// The last run, which a new one waits for.
    @ObservationIgnored private var lastRun: Task<Void, Never>?
    /// Covered, the window has nothing to show: no pictures are read.
    @ObservationIgnored private var isSeen = false

    private enum Action {
        case key(SonyCamera.RemoteKey)
        case dial(SonyCamera.RemoteDial, clockwise: Bool)
        case click(CGPoint)
        case open(Page)
    }
    /// The camera's own memories: three per shooting mode (photo, video,
    /// S&Q) and four on the card. There's no command for them, only the menu.
    enum Page: String {
        case saveMemory = "Camera Set. Memory"
        case recallMemory = "Recall Camera Setting"
    }
    /// Set while a page is being opened.
    private(set) var isOpening = false
    @ObservationIgnored private let reader = MenuReader()

    func open(_ page: Page) {
        guard isOpen, blocked == nil, image != nil, queue.isEmpty, !isOpening else { return }
        queue.append(.open(page))
    }

    private func open(_ page: Page, on camera: SonyCamera) async {
        isOpening = true
        defer { isOpening = false }
        hint = "Opening \(page.rawValue)…"
        await reader.warmUp()
        do {
            try await camera.openShootingPage(group: "Shooting Mode", item: page.rawValue) { png in
                self.image = Self.decode(png)
                return try await self.reader.read(png)
            }
            hint =
                page == .saveMemory
                ? "Pick a number; Enter overwrites it." : "Pick a number on the card; Enter recalls it."
        } catch {
            hint = "Couldn't find \(page.rawValue) in the menu now."
            Log.ptp.error("menu page: \(String(describing: error), privacy: .public)")
        }
    }

    /// The most presses one click may take.
    private static let longestWalk = 14

    private static let refreshInterval: Duration = .milliseconds(400)
    private static let longestQueue = 4

    init(cameraModel: CameraModel, movie: MovieModel) {
        self.cameraModel = cameraModel
        self.movie = movie
    }

    var camera: SonyCamera? { cameraModel.state == .connected ? cameraModel.camera : nil }

    /// Why the screen can't be shown now.
    var blocked: String? {
        guard let camera else { return "Connect the camera." }
        if camera.isRecording { return "The camera is recording." }
        if cameraModel.isTurningOff { return "The camera is turning off." }
        if movie.isBusy { return "Busy with the camera…" }
        return camera.canShowScreen ? nil : "This camera doesn't show its screen over USB."
    }

    func canPress(_ key: SonyCamera.RemoteKey) -> Bool {
        blocked == nil && image != nil && !isOpening && camera?.accepts(key) == true
    }

    /// Moves the AF point; set by the app.
    @ObservationIgnored var moveAFPoint: (_ x: Double, _ y: Double, SonyCamera) -> Void = { _, _, _ in }
    private static let pointStep = 0.04

    func press(_ key: SonyCamera.RemoteKey) {
        // Over the picture the arrows move the AF point; in a menu or a list
        // they're the camera's own.
        if isOpen, showsIcons, image != nil, blocked == nil, !isOpening, let camera,
            let (x, y) = Self.direction(of: key)
        {
            moveAFPoint(x * Self.pointStep, y * Self.pointStep, camera)
            return
        }
        guard isOpen, canPress(key), queue.count < Self.longestQueue else { return }
        queue.append(.key(key))
    }

    private static func direction(of key: SonyCamera.RemoteKey) -> (Double, Double)? {
        switch key {
        case .up: (0, -1)
        case .down: (0, 1)
        case .left: (-1, 0)
        case .right: (1, 0)
        default: nil
        }
    }

    func canTurn(_ dial: SonyCamera.RemoteDial) -> Bool {
        blocked == nil && image != nil && camera?.accepts(dial) == true
    }

    func turn(_ dial: SonyCamera.RemoteDial, clockwise: Bool) {
        guard isOpen, canTurn(dial), queue.count < Self.longestQueue else { return }
        queue.append(.dial(dial, clockwise: clockwise))
    }

    /// A click on the screen; `point` is in the image's pixels.
    func click(_ point: CGPoint) {
        // One at a time: a second click would be aimed at a stale screen.
        guard isOpen, blocked == nil, image != nil, queue.isEmpty else { return }
        queue.append(.click(point))
    }

    private func perform(_ action: Action, on camera: SonyCamera) async throws {
        switch action {
        case .key(let key): try await camera.pressRemoteKey(key)
        case .dial(let dial, let clockwise): try await camera.turn(dial, clockwise: clockwise)
        case .open(let page): await open(page, on: camera)
        case .click(let point): try await follow(point, on: camera)
        }
    }

    /// In a menu: moves the highlight to the click, or enters when it's
    /// there already, so nothing is confirmed by a first click. On the
    /// shooting screen: a touch.
    private func follow(_ point: CGPoint, on camera: SonyCamera) async throws {
        for pressed in 0..<Self.longestWalk {
            try Task.checkCancellation()
            guard let screen = Self.decode(try await camera.screenImage()) else { return }
            image = screen
            let seen = MenuReader.highlight(in: screen)
            guard seen.isMenu else {
                guard pressed == 0 else { return }
                if camera.acceptsTouch {
                    try await camera.touch(x: Int(point.x), y: Int(point.y))
                    hint = nil
                } else {
                    hint = "The camera takes no touch here now."
                }
                return
            }
            // The footer: only its MENU label, at the right, does something.
            if point.y > CGFloat(screen.height) * 0.89 {
                if pressed == 0, point.x > CGFloat(screen.width) * 0.78 { try await camera.pressRemoteKey(.menu) }
                return
            }
            guard let box = seen.box else {
                hint = "Nothing is highlighted here: use the arrows."
                return
            }
            hint = nil
            switch MenuPointer.step(from: box, to: point) {
            case .arrived:
                if pressed == 0 { try await camera.pressRemoteKey(.enter) }
                return
            case .press(let key):
                try await camera.pressRemoteKey(key)
                // At the edge, or wrapped: don't wander.
                guard let next = Self.decode(try await camera.screenImage()) else { return }
                image = next
                if MenuReader.highlight(in: next).box == box { return }
            }
        }
    }

    func windowChanged(_ window: WindowState) {
        isSeen = window.isSeen
        if window.isOpen, running == nil {
            let previous = lastRun
            let task = Task {
                await previous?.value
                await self.run()
            }
            running = task
            lastRun = task
        } else if !window.isOpen {
            running?.cancel()
            running = nil
        }
    }

    /// Runs while the window is open: one loop does both the presses and
    /// the pictures, so they never overlap.
    private func run() async {
        guard !Task.isCancelled else { return }
        isOpen = true
        Log.ptp.notice("menu window: reading the camera's screen")
        var active: SonyCamera?
        while !Task.isCancelled {
            if blocked != nil {
                queue = []
                image = nil
                if blocked != "Busy with the camera…" { active = nil }
            } else if let camera, isSeen || !queue.isEmpty {
                do {
                    if active !== camera { try await camera.beginScreen() }
                    active = camera
                    if let action = queue.first {
                        queue.removeFirst()
                        try await perform(action, on: camera)
                    }
                    let screen = Self.decode(try await camera.screenImage())
                    image = screen
                    showsIcons = screen.map(MenuReader.showsIcons) == true
                    problem = nil
                } catch is CancellationError {
                    break
                } catch {
                    // Nothing is retried blindly: the next round starts over
                    // from a fresh read of the camera's state.
                    queue = []
                    image = nil
                    active = nil
                    problem = "The camera's screen isn't available now."
                    Log.ptp.error("menu: \(String(describing: error), privacy: .public)")
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            // Woken early by a press.
            let wake = ContinuousClock.now + Self.refreshInterval
            while queue.isEmpty, !Task.isCancelled, ContinuousClock.now < wake {
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        Log.ptp.notice("menu window: stopped")
        queue = []
        image = nil
        // `run` was cancelled: cleaning up in a task of its own. Open until done.
        let camera = camera
        await Task {
            if let camera, !movie.isBusy { await camera.endScreen() }
            isOpen = false
        }.value
    }

    private static func decode(_ png: Data) -> CGImage? {
        CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
}
