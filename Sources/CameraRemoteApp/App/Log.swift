import OSLog

/// The app's log categories; view them in Console.app by subsystem.
enum Log {
    private static let subsystem = "local.a6700remote.app"

    /// Connecting, the camera session, protocol errors.
    static let ptp = Logger(subsystem: subsystem, category: "ptp")
    /// Live-view frames and the reference overlay.
    static let liveView = Logger(subsystem: subsystem, category: "liveView")
    /// Recording the Mac's microphone.
    static let mic = Logger(subsystem: subsystem, category: "mic")
    /// Storing captures and their records.
    static let capture = Logger(subsystem: subsystem, category: "capture")
}
