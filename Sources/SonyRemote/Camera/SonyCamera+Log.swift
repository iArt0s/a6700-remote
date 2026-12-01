import Foundation
import SonyProtocol

/// What the camera's screen shows, as read from its image.
public struct MenuScreen: Equatable, Sendable {
    public var title: String
    /// Every other text on the screen, top to bottom.
    public var rows: [String]
    /// The index in `rows` of the highlighted row's label.
    public var selected: Int?

    public init(title: String, rows: [String], selected: Int?) {
        self.title = title
        self.rows = rows
        self.selected = selected
    }
}

/// Log Shooting. The A6700 lists no property that switches it, so its menu
/// is walked with the body's buttons, reading the screen before every press
/// and stopping at anything unexpected.
extension SonyCamera {
    public enum LogError: Error, Equatable, Sendable {
        case notInMovieMode, recording, overheating, unavailable
        /// A screen that isn't a known step on the way.
        case unexpectedScreen(String)
        /// The menu was walked, but the camera's state didn't follow.
        case notConfirmed
    }

    public typealias ScreenReader = @MainActor (Data) async throws -> MenuScreen

    private static let menuTabs = [
        "my menu", "main", "shooting", "exposure/color", "focus", "playback", "network", "setup",
    ]

    /// Whether Log Shooting is on, from two properties that swap
    /// availability with it; nil when they disagree.
    public var isLogShooting: Bool? {
        guard isMovieMode, let profile = properties[.pictureProfile]?.availability,
            let dependent = properties[.embedLUTFile]?.availability
        else { return nil }
        switch (profile, dependent) {
        case (.disabled, .enabled): return true
        case (.enabled, .disabled): return false
        default: return nil
        }
    }

    public func setLogShooting(
        _ isOn: Bool, timeout: Duration = .seconds(5), pause: Duration = .milliseconds(500), read: ScreenReader
    ) async throws {
        try await refreshProperties()
        try checkMenuIsSafe()
        guard let current = isLogShooting, deviceInfo?.controlCodes.contains(.remoteKey) == true,
            canShowScreen
        else { throw LogError.unavailable }
        guard current != isOn else { return }
        do {
            try await beginScreen()
            try await walkMenu(to: isOn, pause: pause, read: read)
            try await waitForLog(isOn, timeout: timeout)
        } catch {
            await leaveMenu(pause: pause, read: read)
            throw error
        }
        await leaveMenu(pause: pause, read: read)
    }

    /// Opens a page of the Shooting tab and leaves it open. Nothing on the
    /// page itself is pressed: what's confirmed there is the user's to see.
    public func openShootingPage(
        group: String, item: String, pause: Duration = .milliseconds(500), read: ScreenReader
    ) async throws {
        let (group, item) = (group.lowercased(), item.lowercased())
        var screen = try await readScreen(read)
        if !Self.isMenu(screen) {
            try await press(.menu, pause: pause, inMovie: false)
            screen = try await readScreen(read)
        }
        for _ in 0..<40 {
            let path = screen.title.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }
            let key: RemoteKey
            if screen.title == "log shooting" {
                key = .menu
            } else if path.count >= 2, path[0] == "shooting", path[1] == group, path.count == 2 {
                key = try Self.key(toward: item, in: screen)
                try await press(key, pause: pause, inMovie: false)
                if key == .enter { return }
                screen = try await readScreen(read)
                continue
            } else if let tab = path.first, Self.menuTabs.contains(tab) {
                if path.count >= 2 {
                    key = .left
                } else if tab != "shooting" {
                    key = screen.selected != nil ? .left : Self.menuTabs.firstIndex(of: tab)! < 2 ? .down : .up
                } else if screen.selected == nil {
                    key = .right
                } else {
                    let step = try Self.key(toward: group, in: screen)
                    key = step == .enter ? .right : step
                }
            } else {
                throw LogError.unexpectedScreen(screen.title)
            }
            try await press(key, pause: pause, inMovie: false)
            screen = try await readScreen(read)
        }
        throw LogError.unexpectedScreen(screen.title)
    }

    private func walkMenu(to isOn: Bool, pause: Duration, read: ScreenReader) async throws {
        var screen = try await readScreen(read)
        if !Self.isMenu(screen) {
            try await press(.menu, pause: pause)
            screen = try await readScreen(read)
        }
        for _ in 0..<40 {
            let key: RemoteKey
            if screen.title == "log shooting" {
                key = try Self.key(toward: isOn ? "on (flexible iso)" : "off", in: screen)
                try await press(key, pause: pause)
                if key == .enter { return }
                screen = try await readScreen(read)
                continue
            }
            let path = screen.title.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }
            switch path.count {
            case 3 where path[2] == "log shooting setting": key = try Self.key(toward: "log shooting", in: screen)
            case 2 where path == ["shooting", "image quality/rec"]:
                key = try Self.key(toward: "log shooting setting", in: screen)
            case 2 where Self.menuTabs.contains(path[0]): key = .left
            case 1 where Self.menuTabs.contains(path[0]):
                if path[0] == "shooting" {
                    if screen.selected == nil {
                        key = .right
                    } else {
                        // Entering the group's list is as good with right.
                        key = try Self.key(toward: "image quality/rec", in: screen) == .enter ? .right : .up
                    }
                } else if screen.selected != nil {
                    key = .left
                } else {
                    key = Self.menuTabs.firstIndex(of: path[0])! < 2 ? .down : .up
                }
            default: throw LogError.unexpectedScreen(screen.title)
            }
            try await press(key, pause: pause)
            screen = try await readScreen(read)
        }
        throw LogError.unexpectedScreen(screen.title)
    }

    /// Up, down or, on the row itself, enter.
    private static func key(toward label: String, in screen: MenuScreen) throws -> RemoteKey {
        guard let selected = screen.selected, screen.rows.indices.contains(selected),
            let target = screen.rows.firstIndex(where: { Self.isLabel($0, label) })
        else { throw LogError.unexpectedScreen(screen.title) }
        return target == selected ? .enter : target < selected ? .up : .down
    }

    /// Icons before a label are read as a stray character or two.
    private static func isLabel(_ row: String, _ label: String) -> Bool {
        row == label || (row.hasSuffix(" " + label) && row.count - label.count <= 3)
    }

    private static func isMenu(_ screen: MenuScreen) -> Bool {
        let first = screen.title.split(separator: ">").first.map { $0.trimmingCharacters(in: .whitespaces) }
        return screen.title == "log shooting" || first.map(menuTabs.contains) == true
    }

    private func readScreen(_ read: ScreenReader) async throws -> MenuScreen {
        var screen = try await read(try await screenImage())
        screen.title = screen.title.lowercased()
        screen.rows = screen.rows.map { $0.lowercased() }
        return screen
    }

    private func press(_ key: RemoteKey, pause: Duration, inMovie: Bool = true) async throws {
        try Task.checkCancellation()
        try await refreshProperties()
        try checkMenuIsSafe(inMovie: inMovie)
        try await pressRemoteKey(key, pause: pause)
    }

    private func checkMenuIsSafe(inMovie: Bool = true) throws {
        guard !isRecording else { throw LogError.recording }
        guard isMovieMode || !inMovie else { throw LogError.notInMovieMode }
        guard (properties[.overheating]?.currentValue.integerValue ?? 0) == 0 else { throw LogError.overheating }
    }

    private func waitForLog(_ isOn: Bool, timeout: Duration) async throws {
        let deadline = ContinuousClock.now + timeout
        while true {
            try await refreshProperties()
            if isLogShooting == isOn { return }
            guard ContinuousClock.now < deadline else { throw LogError.notConfirmed }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Best effort: closes the menu, only while it's seen to be open, and
    /// turns the screen image off.
    private func leaveMenu(pause: Duration, read: ScreenReader) async {
        for _ in 0..<4 {
            guard let screen = try? await readScreen(read), Self.isMenu(screen) else { break }
            guard (try? await press(.menu, pause: pause)) != nil else { break }
        }
        await endScreen()
    }
}
