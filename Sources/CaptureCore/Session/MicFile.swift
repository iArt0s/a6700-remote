import Foundation

/// A format a microphone offers.
public struct MicFormat: Equatable, Sendable {
    public let sampleRate: Double
    public let channels: Int
    public let bits: Int
    public let isMixable: Bool

    public init(sampleRate: Double, channels: Int, bits: Int, isMixable: Bool = true) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.bits = bits
        self.isMixable = isMixable
    }

    /// The index of the best format: channels, then bits, then rate.  One
    /// that isn't mixable would shut other apps out of the microphone.
    public static func best(of formats: [MicFormat]) -> Int? {
        formats.indices.filter { formats[$0].isMixable }.max { a, b in
            let (x, y) = (formats[a], formats[b])
            return (x.channels, x.bits, x.sampleRate) < (y.channels, y.bits, y.sampleRate)
        }
    }
}

/// The sound file recorded beside a clip, named by the Mac's clock:
/// `2026-11-30_20-45-12_mic.wav`.
public enum MicFile {
    public static func url(in folder: URL, startedAt date: Date, timeZone: TimeZone = .current) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = formatter.string(from: date) + "_mic"
        // Nothing is ever overwritten.
        var url = folder.appending(path: name + ".wav", directoryHint: .notDirectory)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(name)-\(number).wav", directoryHint: .notDirectory)
            number += 1
        }
        return url
    }
}
