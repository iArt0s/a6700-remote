import Foundation
import SonyProtocol

/// A movie on the camera's card.
public struct CardClip: Identifiable, Hashable, Sendable {
    public let id: UInt32
    public let fileID: UInt16
    public let name: String
    public let size: UInt64
    /// The camera's own clock, kept as if it were UTC: show it in UTC.
    public let created: Date

    public init(id: UInt32, fileID: UInt16, name: String, size: UInt64, created: Date) {
        self.id = id
        self.fileID = fileID
        self.name = name
        self.size = size
        self.created = created
    }
}

/// Reading clips off the card in remote mode.  Only reads, and only with the
/// parameters alpha2go uses: a guessed 0x923C crashes the A6700.
extension SonyCamera {
    public enum ContentsError: Error, Equatable, Sendable {
        case recording
        /// The camera sent no data, or more than asked for.
        case badChunk
        /// The list's paging doesn't move on.
        case stuck
        case noDuration
        /// The camera doesn't allow deleting from the card now.
        case deleteNotAllowed
        /// The camera reported the delete failed.
        case deleteFailed
        /// No result came: the clip may or may not be gone.
        case deleteUnconfirmed
    }

    /// DeleteContent Operation Enable Status (SLOT1), `0xE0F3`: only read with
    /// `getExtDeviceProp`, the full property list leaves it out.
    static let deleteStatusSlot1: UInt16 = 0xE0F3

    /// Whether the camera allows deleting from the card now.
    public func canDeleteFromCard() async throws -> Bool {
        let (response, data) = try await transport.exchange(
            PTPCommand(.getExtDeviceProp, UInt32(Self.deleteStatusSlot1)))
        // Code, UINT8 type, get only, enabled, reserved, current value.
        guard response.code == .ok, data.count >= 8,
            data.prefix(4) == Data([0xF3, 0xE0, 0x02, 0x00])
        else { return false }
        let bytes = Array(data)
        return bytes[5] == 1 && bytes[7] == 1
    }

    /// Deletes `clip` from the card and waits for the camera to report it.
    /// Never while recording, and only when the camera allows it.  Leave
    /// 600 ms between deletes (Sony's reference).
    public func delete(_ clip: CardClip, timeout: Duration = .seconds(15)) async throws {
        guard !isRecording else { throw ContentsError.recording }
        guard try await canDeleteFromCard() else { throw ContentsError.deleteNotAllowed }
        let events = transport.subscribeToEvents()
        guard !isRecording else { throw ContentsError.recording }
        try await transport.send(PTPCommand(.deleteContent, clip.id, Self.slot))
        // Both racers end on their own: the stream when cancelled, the sleep
        // when cancelled, so the group never waits on one left running.
        let outcome = try await withThrowingTaskGroup(of: UInt32?.self) { group in
            group.addTask {
                for await event in events where event.code == .deleteContentResult && event.parameters.count >= 2
                    && event.parameters[1] == clip.id
                {
                    return event.parameters[0]
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
        switch outcome {
        case 1: return
        case nil: throw ContentsError.deleteUnconfirmed
        default: throw ContentsError.deleteFailed
        }
    }

    private static let slot: UInt32 = 1
    private static let pageSize: UInt32 = 100

    public func listClips() async throws -> [CardClip] {
        guard !isRecording else { throw ContentsError.recording }
        // With an empty card 0x923C never answers, so the dates go first.
        let dates = try await sendContents(PTPCommand(.getCapturedDateList, Self.slot), timeout: .seconds(20))
        guard dates.prefix(4).contains(where: { $0 != 0 }) else { return [] }
        var clips: [CardClip] = []
        var cursor: UInt64 = 0
        while true {
            try Task.checkCancellation()
            guard !isRecording else { throw ContentsError.recording }
            let page = try ContentsList(
                try await sendContents(
                    PTPCommand(
                        .getContentsInfoList, UInt32(truncatingIfNeeded: cursor), UInt32(cursor >> 32), Self.pageSize,
                        Self.slot, 0), timeout: .seconds(20)))
            for file in page.files where file.path.uppercased().hasSuffix(".MP4") {
                guard !clips.contains(where: { $0.id == file.contentID }) else { continue }
                clips.append(
                    CardClip(
                        id: file.contentID, fileID: file.fileID, name: (file.path as NSString).lastPathComponent,
                        size: file.size, created: Date(timeIntervalSince1970: Double(file.createdLocal) / 1000)))
            }
            guard page.count >= Self.pageSize else { return clips }
            guard page.cursor > cursor else { throw ContentsError.stuck }
            cursor = page.cursor
        }
    }

    /// The clip's first frame: a 160 × 120 JPEG.
    public func thumbnail(of clip: CardClip) async throws -> Data {
        guard !isRecording else { throw ContentsError.recording }
        return try await sendContents(
            PTPCommand(.getContentsCompressed, clip.id, Self.slot << 24 | UInt32(clip.fileID), 1))
    }

    /// Seconds, from the file's movie header: it's found by hopping over the
    /// boxes before it, so only a few bytes of even a long clip are read.
    public func duration(of clip: CardClip) async throws -> Double {
        var offset: UInt64 = 0
        for _ in 0..<32 where offset + 8 <= clip.size {
            let head = try await read(clip, at: offset, count: UInt32(min(64, clip.size - offset)))
            guard head.count >= 8 else { throw ContentsError.noDuration }
            var size = Self.bigEndian(head, at: 0, bytes: 4)
            let type = head.subdata(in: head.startIndex + 4..<head.startIndex + 8)
            if size == 1, head.count >= 16 { size = Self.bigEndian(head, at: 8, bytes: 8) }
            if type == Data("moov".utf8) {
                guard head.count >= 40, head.subdata(in: head.startIndex + 12..<head.startIndex + 16) == Data("mvhd".utf8)
                else { throw ContentsError.noDuration }
                let isLong = head[head.startIndex + 16] == 1
                guard !isLong || head.count >= 48 else { throw ContentsError.noDuration }
                let scale = Self.bigEndian(head, at: isLong ? 36 : 28, bytes: 4)
                let duration = Self.bigEndian(head, at: isLong ? 40 : 32, bytes: isLong ? 8 : 4)
                guard scale > 0 else { throw ContentsError.noDuration }
                return Double(duration) / Double(scale)
            }
            let (next, overflow) = offset.addingReportingOverflow(size)
            guard size >= 8, !overflow else { throw ContentsError.noDuration }
            offset = next
        }
        throw ContentsError.noDuration
    }

    /// Hands over the clip's bytes from `start` on.  Stops between chunks
    /// when cancelled; waits while the camera records.
    public func download(
        _ clip: CardClip, from start: UInt64 = 0, chunkSize: UInt32 = 4 << 20, into write: (Data) throws -> Void
    ) async throws {
        var offset = start
        while offset < clip.size {
            try Task.checkCancellation()
            guard !isRecording else {
                try await Task.sleep(for: .milliseconds(500))
                continue
            }
            let data = try await read(clip, at: offset, count: UInt32(min(UInt64(chunkSize), clip.size - offset)))
            try write(data)
            offset += UInt64(data.count)
        }
    }

    private func read(_ clip: CardClip, at offset: UInt64, count: UInt32) async throws -> Data {
        guard !isRecording else { throw ContentsError.recording }
        let isLast = offset + UInt64(count) >= clip.size
        let data = try await sendContents(
            PTPCommand(
                .getContentsData, clip.id, Self.slot << 24 | UInt32(clip.fileID), UInt32(truncatingIfNeeded: offset),
                UInt32(offset >> 32), count | (isLast ? 1 << 31 : 0)), timeout: .seconds(30))
        guard !data.isEmpty, data.count <= Int(count) else { throw ContentsError.badChunk }
        return data
    }

    /// The A6700 answers "busy" now and then, for a moment: a few spaced
    /// retries, never a tight loop.
    private func sendContents(_ command: PTPCommand, timeout: Duration = .seconds(10)) async throws -> Data {
        for pause in contentsBusyPauses {
            do {
                return try await transport.send(command, timeout: timeout)
            } catch PTPSessionError.rejected(_, .deviceBusy) {
                try await Task.sleep(for: pause)
                guard !isRecording else { throw ContentsError.recording }
            }
        }
        return try await transport.send(command, timeout: timeout)
    }

    private static func bigEndian(_ data: Data, at offset: Int, bytes: Int) -> UInt64 {
        data.dropFirst(offset).prefix(bytes).reduce(0) { $0 << 8 | UInt64($1) }
    }
}
