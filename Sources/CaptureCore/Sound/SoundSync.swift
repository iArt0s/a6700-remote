import Accelerate
import Foundation

/// How one stretch of the clip lines up with the microphone.
public struct SyncWindow: Sendable, Equatable {
    /// Where the stretch starts in the clip, in seconds.
    public let at: Double
    /// How much earlier the microphone started than the clip, in seconds;
    /// negative when it started later.
    public let lag: Double
    /// How well the two sounds match at `lag`, and at the best other lag.
    public let peak: Float
    public let runnerUp: Float

    public init(at: Double, lag: Double, peak: Float, runnerUp: Float) {
        self.at = at
        self.lag = lag
        self.peak = peak
        self.runnerUp = runnerUp
    }

    /// From the user's two pairs (2026-12-15): speech 0.72 over 0.55 lined
    /// up; a near-silent room, 0.15 over 0.14, didn't.
    public var isSure: Bool { peak >= 0.3 && peak - runnerUp >= 0.1 }
}

/// Where the microphone's sound belongs in the clip.
public struct SyncResult: Sendable, Equatable {
    /// How much earlier the microphone started than the clip, in seconds.
    public let offset: Double
    /// How much faster the microphone's clock runs than the camera's, in
    /// millionths: at clip time `t` the microphone is at
    /// `offset + t × (1 + driftPPM / 1e6)`.
    public let driftPPM: Double
    public let isSure: Bool
    public let windows: [SyncWindow]

    public init(offset: Double, driftPPM: Double, isSure: Bool, windows: [SyncWindow]) {
        self.offset = offset
        self.driftPPM = driftPPM
        self.isSure = isSure
        self.windows = windows
    }

    /// Where clip time `t` is in the microphone's file.
    public func micTime(at t: Double) -> Double { offset + t * (1 + driftPPM / 1e6) }
}

public enum SoundSync {
    /// The envelope's rate: 1 ms steps.
    static let envelopeRate = 1_000.0
    /// The microphone may start this much before or after the clip.
    public static let micStarts: ClosedRange<Double> = -2...10
    /// How long a stretch is compared.
    static let windowLength = 30.0

    /// The lag `L` with `mic[t + L] ≈ clip[t]`, both arrays starting at their
    /// own time 0, searched in `range` seconds.
    public static func lag(
        clip: [Float], mic: [Float], rate: Double, range: ClosedRange<Double>, away: Int = 250
    ) -> SyncWindow {
        let a = envelope(clip, rate: rate)
        let b = envelope(mic, rate: rate)
        let first = Int((range.lowerBound * envelopeRate).rounded(.down))
        let last = Int((range.upperBound * envelopeRate).rounded(.up))
        guard a.count > 0, last >= first else { return SyncWindow(at: 0, lag: 0, peak: 0, runnerUp: 0) }
        // The microphone padded with silence so every lag has a full row.
        let before = max(0, -first)
        var padded = [Float](repeating: 0, count: before)
        padded += b
        let needed = before + last + a.count
        if padded.count < needed { padded += [Float](repeating: 0, count: needed - padded.count) }
        let lags = last - first + 1
        var scores = [Float](repeating: 0, count: lags)
        padded.withUnsafeBufferPointer { signal in
            let start = signal.baseAddress! + (first + before)
            vDSP_conv(start, 1, a, 1, &scores, 1, vDSP_Length(lags), vDSP_Length(a.count))
        }
        var scale = 1 / Float(a.count)
        vDSP_vsmul(scores, 1, &scale, &scores, 1, vDSP_Length(lags))
        var peak: Float = 0
        var index: vDSP_Length = 0
        vDSP_maxvi(scores, 1, &peak, &index, vDSP_Length(lags))
        let best = Int(index)
        // The best match more than `away` ms from the peak: nearer is the
        // peak's own slope, wide for speech (C0023: 0.63 at 20 ms, 0.28 at 250).
        let runnerUp =
            scores.indices.lazy.filter { abs($0 - best) > away }.map { scores[$0] }.max() ?? 0
        // A parabola through the peak and its neighbours: below a step.
        var fine = Double(best)
        if best > 0, best < lags - 1 {
            let (l, c, r) = (Double(scores[best - 1]), Double(scores[best]), Double(scores[best + 1]))
            let curve = l - 2 * c + r
            if curve < 0 { fine += 0.5 * (l - r) / curve }
        }
        return SyncWindow(
            at: 0, lag: (fine + Double(first)) / envelopeRate, peak: peak.isFinite ? peak : 0,
            runnerUp: runnerUp.isFinite ? runnerUp : 0)
    }

    /// Mean loudness per millisecond, scaled to mean 0 and spread 1.
    static func envelope(_ samples: [Float], rate: Double) -> [Float] {
        let step = max(Int((rate / envelopeRate).rounded()), 1)
        let count = samples.count / step
        guard count > 1 else { return [] }
        var loudness = [Float](repeating: 0, count: count)
        samples.withUnsafeBufferPointer { buffer in
            for index in 0..<count {
                vDSP_meamgv(buffer.baseAddress! + index * step, 1, &loudness[index], vDSP_Length(step))
            }
        }
        var mean: Float = 0
        var spread: Float = 0
        var scaled = [Float](repeating: 0, count: count)
        vDSP_normalize(loudness, 1, &scaled, 1, &mean, &spread, vDSP_Length(count))
        guard spread > 0, spread.isFinite else { return [Float](repeating: 0, count: count) }
        return scaled
    }

    /// One answer from the stretches.  Weak stretches are left out; the rest
    /// must agree within a frame (40 ms at 25 fps).  Drift is measured only on
    /// clips of 2 minutes or more, from two sure stretches or three on one
    /// line within 2 ms: without it an hour-long clip whose end is silent
    /// would drift more than a frame by the end.
    public static func combine(_ windows: [SyncWindow], clipDuration: Double) -> SyncResult {
        let sure = windows.filter(\.isSure).sorted { $0.at < $1.at }
        guard !sure.isEmpty else {
            let best = windows.max { $0.peak < $1.peak }
            return SyncResult(offset: best?.lag ?? 0, driftPPM: 0, isSure: false, windows: windows)
        }
        let lags = sure.map(\.lag)
        let spread = (lags.max() ?? 0) - (lags.min() ?? 0)
        // Two sure stretches already give the drift; a third must agree.
        if clipDuration >= 120, sure.count >= 2 {
            let line = fit(sure)
            let residuals = sure.map { abs($0.lag - (line.offset + line.slope * $0.at)) }
            if residuals.allSatisfy({ $0 <= 0.002 }) {
                return SyncResult(offset: line.offset, driftPPM: line.slope * 1e6, isSure: true, windows: windows)
            }
        }
        let sorted = lags.sorted()
        let median = sorted[sorted.count / 2] / 2 + sorted[(sorted.count - 1) / 2] / 2
        return SyncResult(offset: median, driftPPM: 0, isSure: spread <= 0.04, windows: windows)
    }

    /// Least squares: lag = offset + slope × at.
    private static func fit(_ windows: [SyncWindow]) -> (offset: Double, slope: Double) {
        let n = Double(windows.count)
        let meanAt = windows.map(\.at).reduce(0, +) / n
        let meanLag = windows.map(\.lag).reduce(0, +) / n
        let covariance = windows.map { ($0.at - meanAt) * ($0.lag - meanLag) }.reduce(0, +)
        let variance = windows.map { ($0.at - meanAt) * ($0.at - meanAt) }.reduce(0, +)
        let slope = variance > 0 ? covariance / variance : 0
        return (meanLag - slope * meanAt, slope)
    }
}
