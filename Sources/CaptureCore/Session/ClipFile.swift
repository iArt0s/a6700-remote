import Foundation

/// Where a clip is downloaded: into a `.part` file that only gets the clip's
/// name once it's complete, and never replaces another file.
public struct ClipFile: Sendable {
    public enum Failure: Error, Equatable { case incomplete }

    public let destination: URL
    private let partial: URL
    private let size: UInt64

    /// `created` is the camera's clock kept as if it were UTC.
    public init(name: String, created: Date, size: UInt64, folder: URL) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let safe = name.replacingOccurrences(of: "/", with: "_")
        destination = folder.appending(path: formatter.string(from: created) + "_" + safe)
        partial = destination.appendingPathExtension("part")
        self.size = size
    }

    public var isDownloaded: Bool { Self.size(of: destination) == size }

    /// What's already there to go on from; a too long one can't be this clip's.
    public var partialSize: UInt64 {
        let have = Self.size(of: partial) ?? 0
        return have <= size ? have : 0
    }

    /// At the end of what's already there.
    public func openForWriting() throws -> FileHandle {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: partial.path) { try Data().write(to: partial) }
        let offset = partialSize
        let handle = try FileHandle(forWritingTo: partial)
        try handle.truncate(atOffset: offset)
        try handle.seek(toOffset: offset)
        return handle
    }

    public func finish() throws {
        guard Self.size(of: partial) == size else { throw Failure.incomplete }
        // moveItem refuses to replace an existing file.
        try FileManager.default.moveItem(at: partial, to: destination)
    }

    private static func size(of url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64
    }
}

extension ClipFile {
    /// The camera's clock when a downloaded clip was made, from its name.
    public static func date(fromName name: String) -> Date? { NameDate.parse(name) }
}
