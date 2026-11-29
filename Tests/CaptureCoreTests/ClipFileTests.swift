import Foundation
import Testing

@testable import CaptureCore

struct ClipFileTests {
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let created = Date(timeIntervalSince1970: 1_795_991_352)

    private func file(size: UInt64) -> ClipFile { ClipFile(name: "C0010.MP4", created: created, size: size, folder: folder) }

    @Test func namesByTheCamerasOwnClock() {
        #expect(file(size: 1).destination.lastPathComponent == "2026-11-29_22-29-12_C0010.MP4")
    }

    @Test func isOnlyFinishedWhenComplete() throws {
        let clip = file(size: 4)
        let first = try clip.openForWriting()
        try first.write(contentsOf: Data([1, 2]))
        try first.close()
        #expect(clip.partialSize == 2)
        #expect(throws: ClipFile.Failure.incomplete) { try clip.finish() }
        #expect(!clip.isDownloaded)
        let rest = try clip.openForWriting()
        try rest.write(contentsOf: Data([3, 4]))
        try rest.close()
        try clip.finish()
        #expect(clip.isDownloaded)
        #expect(try Data(contentsOf: clip.destination) == Data([1, 2, 3, 4]))
    }

    @Test func neverOverwrites() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clip = file(size: 1)
        try Data("other".utf8).write(to: clip.destination)
        let handle = try clip.openForWriting()
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        #expect(throws: (any Error).self) { try clip.finish() }
        #expect(try Data(contentsOf: clip.destination) == Data("other".utf8))
    }
}
