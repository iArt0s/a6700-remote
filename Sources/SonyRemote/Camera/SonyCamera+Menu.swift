import Foundation
import SonyProtocol

/// The camera's own screen and buttons (verified on an A6700 over USB,
/// 2026-11-30). The screen is only asked for while its image mode freshly
/// reads as on.
extension SonyCamera {
    public enum RemoteKey: UInt64, CaseIterable, Sendable {
        case up = 1, down, left, right, enter, menu
        case function = 0x10, playback
        case custom1 = 0x14, custom2, custom3
        case afOn = 0x1C
    }

    public enum RemoteDial: UInt16, CaseIterable, Sendable {
        case wheel = 0x4001, front, rear
    }

    public enum ScreenError: Error, Equatable, Sendable {
        case unavailable, recording, keyNotOffered, busy
    }

    public var canShowScreen: Bool {
        deviceInfo?.controlCodes.contains(.remoteKey) == true && properties[.osdImageMode] != nil && !isRecording
    }

    public func accepts(_ key: RemoteKey) -> Bool {
        guard case .enumeration(let keys, _)? = properties[.remoteKeys]?.constraint else { return false }
        return keys.contains(.unsigned(key.rawValue))
    }

    public func beginScreen() async throws {
        try await refreshProperties()
        guard !isRecording else { throw ScreenError.recording }
        if properties[.osdImageMode]?.currentValue == .unsigned(1) { return }
        guard properties[.osdImageMode]?.accepts(.unsigned(1)) == true else { throw ScreenError.unavailable }
        try await setProperty(.osdImageMode, to: .unsigned(1))
        try await waitForProperty(.osdImageMode, toBe: .unsigned(1), timeout: .seconds(2))
    }

    public func endScreen() async {
        guard isConnected, properties[.osdImageMode]?.currentValue == .unsigned(1) else { return }
        try? await setProperty(.osdImageMode, to: .unsigned(0))
    }

    /// The screen as a PNG, transparent where the picture shows through.
    public func screenImage() async throws -> Data {
        try await refreshProperties()
        guard !isRecording else { throw ScreenError.recording }
        guard properties[.osdImageMode]?.currentValue == .unsigned(1) else { throw ScreenError.unavailable }
        let data = try await transport.send(PTPCommand(.getOSDImage))
        // Offset and size of the PNG, little-endian.
        guard data.count >= 8 else { throw ScreenError.unavailable }
        let bytes = [UInt8](data)
        let number = { (at: Int) in (0..<4).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        let (offset, size) = (number(0), number(4))
        guard offset <= bytes.count, size <= bytes.count - offset else { throw ScreenError.unavailable }
        return Data(bytes[offset..<offset + size])
    }

    public func accepts(_ dial: RemoteDial) -> Bool {
        guard deviceInfo?.controlCodes.contains(.remoteDial) == true,
            case .enumeration(let dials, _)? = properties[.remoteDials]?.constraint
        else { return false }
        return dials.contains(.unsigned(UInt64(dial.rawValue)))
    }

    public var acceptsTouch: Bool {
        deviceInfo?.controlCodes.contains(.remoteTouch) == true
            && properties[.remoteTouchUsable]?.currentValue == .unsigned(1) && !isRecording
    }

    /// Turns a dial one step.
    public func turn(_ dial: RemoteDial, clockwise: Bool, pause: Duration = .milliseconds(150)) async throws {
        try await refreshProperties()
        guard !isRecording else { throw ScreenError.recording }
        guard accepts(dial) else { throw ScreenError.keyNotOffered }
        let steps: UInt16 = clockwise ? 1 : 0xFFFF
        let value = Int32(bitPattern: UInt32(dial.rawValue) << 16 | UInt32(steps))
        try await perform(.remoteDial, value: .signed(Int64(value)), as: .int32)
        try? await Task.sleep(for: pause)
        try await refreshProperties()
    }

    /// Touches the screen; `x` and `y` are in its 640 × 480 grid.
    public func touch(x: Int, y: Int, pause: Duration = .milliseconds(150)) async throws {
        try await refreshProperties()
        guard !isRecording else { throw ScreenError.recording }
        guard acceptsTouch, (0..<640).contains(x), (0..<480).contains(y) else { throw ScreenError.keyNotOffered }
        try await perform(.remoteTouch, value: .unsigned(UInt64(x) << 16 | UInt64(y)), as: .uint32)
        try? await Task.sleep(for: pause)
        try await refreshProperties()
    }

    /// Presses and releases a button, once the camera is ready for it.
    public func pressRemoteKey(_ key: RemoteKey, pause: Duration = .milliseconds(150)) async throws {
        try await refreshProperties()
        guard !isRecording else { throw ScreenError.recording }
        guard accepts(key) else { throw ScreenError.keyNotOffered }
        let deadline = ContinuousClock.now + .seconds(2)
        while properties[.remoteKeyReady]?.currentValue != .unsigned(1) {
            guard ContinuousClock.now < deadline else { throw ScreenError.busy }
            try await Task.sleep(for: .milliseconds(50))
            try await refreshProperties()
        }
        try await perform(.remoteKey, value: .unsigned(key.rawValue << 16 | 2), as: .uint32)
        // Not cancellable: the key must never stay down.
        try? await Task.sleep(for: .milliseconds(80))
        try await perform(.remoteKey, value: .unsigned(key.rawValue << 16 | 1), as: .uint32)
        try? await Task.sleep(for: pause)
        try await refreshProperties()
    }
}
