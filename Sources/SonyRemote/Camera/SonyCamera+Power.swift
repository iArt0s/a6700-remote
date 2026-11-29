import SonyProtocol

/// Turning the camera off by command, its power switch left ON: it then
/// wakes over Bluetooth (verified on an A6700, 2026-11-29).
extension SonyCamera {
    public enum PowerError: Error, Equatable, Sendable {
        case recording
        /// The camera doesn't list the control.
        case unavailable
    }

    public var canPowerOff: Bool { deviceInfo?.controlCodes.contains(.powerOff) == true && !isRecording }

    public func powerOff() async throws {
        // Fresh: recording may have been started on the camera just now.
        try await refreshProperties()
        guard !isRecording else { throw PowerError.recording }
        guard deviceInfo?.controlCodes.contains(.powerOff) == true else { throw PowerError.unavailable }
        if hasPCPriority { try await setPCPriority(false, remember: false) }
        try await press(.powerOff)
        try? await Task.sleep(for: .milliseconds(150))
        // The camera is usually gone by now.
        try? await release(.powerOff)
    }
}
