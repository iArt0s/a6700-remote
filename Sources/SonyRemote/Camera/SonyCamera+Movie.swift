import SonyProtocol

/// Movie recording (verified on the A6700 over USB, 2026-11-29).
extension SonyCamera {
    public enum MovieError: Error, Equatable, Sendable {
        /// The button was pressed, but the camera's recording state didn't follow.
        case notConfirmed
        /// The camera reports no recording state, so a toggle would be blind.
        case unavailable
        /// The camera doesn't offer the exposure mode now.
        case modeNotOffered
        /// Not while recording.
        case recording
    }

    /// Whether the camera itself reports that it's recording.
    public var isRecording: Bool { properties[.movieRecordingState]?.currentValue == .unsigned(1) }

    /// Movie, S&Q and interval-movie exposure modes (bits 16–19 are 7…C).
    public var isMovieMode: Bool {
        guard let mode = properties[.exposureProgramMode]?.currentValue.bitPattern else { return false }
        return (0x7...0xC).contains((mode >> 16) & 0xF)
    }

    /// Starts or stops recording, and returns once the camera confirms it.
    /// The movie button toggles, so it's pressed only when the state, freshly
    /// read, isn't the wanted one.
    public func setRecording(_ isOn: Bool, timeout: Duration = .seconds(5)) async throws {
        try await refreshProperties()
        guard properties[.movieRecordingState] != nil else { throw MovieError.unavailable }
        guard isRecording != isOn else { return }
        try await press(.movieRecord)
        // Not cancellable: the button must never stay down.
        try? await Task.sleep(for: .milliseconds(150))
        try await release(.movieRecord)
        do {
            try await waitForProperty(.movieRecordingState, toBe: .unsigned(isOn ? 1 : 0), timeout: timeout)
        } catch SonyCameraError.settingNotApplied {
            throw MovieError.notConfirmed
        }
    }

    /// Sets the exposure mode, once the camera offers it (right after taking
    /// PC priority it takes a moment to).
    public func setExposureMode(_ mode: UInt64, timeout: Duration = .seconds(3)) async throws {
        guard !isRecording else { throw MovieError.recording }
        let value = PTPValue.unsigned(mode)
        let deadline = ContinuousClock.now + timeout
        while true {
            try await refreshProperties()
            if properties[.exposureProgramMode]?.currentValue == value { return }
            if properties[.exposureProgramMode]?.accepts(value) == true { break }
            guard ContinuousClock.now < deadline else { throw MovieError.modeNotOffered }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await setProperty(.exposureProgramMode, to: value)
        try await waitForProperty(.exposureProgramMode, toBe: value, timeout: timeout)
    }
}
