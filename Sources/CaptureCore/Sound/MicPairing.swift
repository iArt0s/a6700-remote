import Foundation

/// A microphone file that could belong to a clip.
public struct MicCandidate: Sendable, Equatable {
    public let url: URL
    /// From the file's name: the Mac's clock.
    public let start: Date
    public let duration: Double

    public init(url: URL, start: Date, duration: Double) {
        self.url = url
        self.start = start
        self.duration = duration
    }
}

/// Which microphone file goes with a clip.  The names come from two clocks
/// (the camera's was 12 minutes behind the Mac's in December 2026), so the
/// names only narrow it down; the sound decides the sync.
public enum MicPairing {
    /// The microphone runs from a little before the camera to a little after.
    static let shorter = 1.0
    static let longer = 10.0
    /// Names further apart than this aren't the same take.
    static let farthest: TimeInterval = 3_600

    /// The candidates that fit, best first: nearest to the expected time.
    /// `clockOffset` is how far the Mac's clock was ahead of the camera's in
    /// earlier pairs, in seconds.
    public static func propose(
        clipStart: Date, clipDuration: Double, candidates: [MicCandidate], clockOffset: Double?
    ) -> [MicCandidate] {
        let expected = clockOffset ?? 0
        return candidates.filter { candidate in
            let apart = candidate.start.timeIntervalSince(clipStart)
            return abs(apart) <= farthest && candidate.duration >= clipDuration - shorter
                && candidate.duration <= clipDuration + longer
        }
        .sorted {
            abs($0.start.timeIntervalSince(clipStart) - expected) < abs($1.start.timeIntervalSince(clipStart) - expected)
        }
    }

    /// The median of the last five confident pairs.
    public static func clockOffset(from pairs: [Double]) -> Double? {
        let recent = pairs.suffix(5).sorted()
        guard !recent.isEmpty else { return nil }
        return recent[recent.count / 2] / 2 + recent[(recent.count - 1) / 2] / 2
    }
}
