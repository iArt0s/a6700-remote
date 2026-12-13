import Foundation
import SonyProtocol

/// One file on the camera's card.
public struct CardFile: Hashable, Sendable {
    /// The content it belongs to; a photo's RAW and JPEG share it.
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

/// What the camera lists as one thing: a clip, or a photo with every file it
/// was saved as — RAW and JPEG share one content ID, and are deleted as one.
public struct CardItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case photo, video }

    public let id: UInt32
    public let kind: Kind
    /// Never empty.
    public let files: [CardFile]

    public init?(id: UInt32, files: [CardFile]) {
        let known = files.filter { Self.kind(of: $0.name) != nil }
        guard let first = known.first, let kind = Self.kind(of: first.name) else { return nil }
        self.id = id
        self.kind = kind
        self.files = known.filter { Self.kind(of: $0.name) == kind }
    }

    public var created: Date { files[0].created }
    public var size: UInt64 { files.reduce(0) { $0 + $1.size } }
    /// `C0010.MP4`, or `DSC00456` for a photo in several files.
    public var name: String {
        files.count == 1 ? files[0].name : (files[0].name as NSString).deletingPathExtension
    }
    /// The RAW's thumbnail is a JPEG; a HEIF's is a HEIF.
    public var thumbnailFile: CardFile { files.first(where: \.isRAW) ?? files[0] }

    private static func kind(of name: String) -> Kind? {
        switch (name as NSString).pathExtension.uppercased() {
        case "MP4": .video
        case "JPG", "ARW", "HIF": .photo
        default: nil
        }
    }
}

extension CardFile {
    public var isRAW: Bool { name.uppercased().hasSuffix(".ARW") }
}

/// Reading files off the card in remote mode.  Only reads, and only with the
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
        /// No result came: the item may or may not be gone.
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

    /// Deletes `item`, with all its files, from the card and waits for the
    /// camera to report it.
    /// Never while recording, and only when the camera allows it.  Leave
    /// 600 ms between deletes (Sony's reference).
    public func delete(_ item: CardItem, timeout: Duration = .seconds(15)) async throws {
        guard !isRecording else { throw ContentsError.recording }
        guard try await canDeleteFromCard() else { throw ContentsError.deleteNotAllowed }
        let events = transport.subscribeToEvents()
        guard !isRecording else { throw ContentsError.recording }
        try await transport.send(PTPCommand(.deleteContent, item.id, Self.slot))
        // Both racers end on their own: the stream when cancelled, the sleep
        // when cancelled, so the group never waits on one left running.
        let outcome = try await withThrowingTaskGroup(of: UInt32?.self) { group in
            group.addTask {
                for await event in events where event.code == .deleteContentResult && event.parameters.count >= 2
                    && event.parameters[1] == item.id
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

    /// The photos and clips on the card.
    public func listCard() async throws -> [CardItem] {
        guard !isRecording else { throw ContentsError.recording }
        // With an empty card 0x923C never answers, so the dates go first.
        let dates = try await sendContents(PTPCommand(.getCapturedDateList, Self.slot), timeout: .seconds(20))
        guard dates.prefix(4).contains(where: { $0 != 0 }) else { return [] }
        var order: [UInt32] = []
        var files: [UInt32: [CardFile]] = [:]
        func items() -> [CardItem] { order.compactMap { id in files[id].flatMap { CardItem(id: id, files: $0) } } }
        var cursor: UInt64 = 0
        while true {
            try Task.checkCancellation()
            guard !isRecording else { throw ContentsError.recording }
            let page = try ContentsList(
                try await sendContents(
                    PTPCommand(
                        .getContentsInfoList, UInt32(truncatingIfNeeded: cursor), UInt32(cursor >> 32), Self.pageSize,
                        Self.slot, 0), timeout: .seconds(20)))
            for file in page.files {
                if files[file.contentID] == nil { order.append(file.contentID) }
                // Pages can overlap.
                guard files[file.contentID]?.contains(where: { $0.fileID == file.fileID }) != true else { continue }
                files[file.contentID, default: []].append(
                    CardFile(
                        id: file.contentID, fileID: file.fileID, name: (file.path as NSString).lastPathComponent,
                        size: file.size, created: Date(timeIntervalSince1970: Double(file.createdLocal) / 1000)))
            }
            guard page.count >= Self.pageSize else { return items() }
            guard page.cursor > cursor else { throw ContentsError.stuck }
            cursor = page.cursor
        }
    }

    /// A small picture: a clip's first frame and a RAW's are 160 × 120 JPEGs.
    public func thumbnail(of file: CardFile) async throws -> Data {
        guard !isRecording else { throw ContentsError.recording }
        return try await sendContents(
            PTPCommand(.getContentsCompressed, file.id, Self.slot << 24 | UInt32(file.fileID), 1))
    }

    /// Seconds, from the file's movie header: it's found by hopping over the
    /// boxes before it, so only a few bytes of even a long clip are read.
    public func duration(of clip: CardFile) async throws -> Double {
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

    /// Hands over the file's bytes from `start` on.  Stops between chunks
    /// when cancelled; waits while the camera records.
    public func download(
        _ file: CardFile, from start: UInt64 = 0, chunkSize: UInt32 = 4 << 20, into write: (Data) throws -> Void
    ) async throws {
        var offset = start
        while offset < file.size {
            try Task.checkCancellation()
            guard !isRecording else {
                try await Task.sleep(for: .milliseconds(500))
                continue
            }
            let data = try await read(file, at: offset, count: UInt32(min(UInt64(chunkSize), file.size - offset)))
            try write(data)
            offset += UInt64(data.count)
        }
    }

    private func read(_ file: CardFile, at offset: UInt64, count: UInt32) async throws -> Data {
        guard !isRecording else { throw ContentsError.recording }
        let isLast = offset + UInt64(count) >= file.size
        let data = try await sendContents(
            PTPCommand(
                .getContentsData, file.id, Self.slot << 24 | UInt32(file.fileID), UInt32(truncatingIfNeeded: offset),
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
