import Foundation
import SonyProtocol
import Testing

@testable import SonyRemote

@MainActor
struct ContentsTests {
    private func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private func be<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }

    /// One listing entry as the A6700 lays it out.
    private func entry(_ id: UInt32, _ path: String, size: UInt64, created: UInt64, type: UInt32 = 4) -> Data {
        entry(id, files: [(5, path, size)], created: created, type: type)
    }

    private func entry(_ id: UInt32, files: [(UInt32, String, UInt64)], created: UInt64, type: UInt32) -> Data {
        var d = Data()
        for v in [type, id, 0, 0, 0, 0, 0] as [UInt32] { d += le(v) }
        for _ in 0..<4 { d += le(created) }
        for v in [0, 0, 0, 0, UInt32(files.count)] as [UInt32] { d += le(v) }
        for (fileID, path, size) in files {
            let name = Data(path.utf8) + [0]
            d += le(fileID) + le(UInt32(name.count)) + name + le(UInt32(0xB982)) + le(size) + Data(count: 32)
            d += le(UInt32(0)) + le(UInt32(1)) + Data(count: 0x4C) + le(UInt32(1)) + Data(count: 16)
        }
        return d
    }

    private func list(_ entries: [Data]) -> Data {
        Data(count: 0x90) + le(UInt32(entries.count)) + entries.reduce(Data(), +)
    }

    /// An MP4 whose mdat precedes a moov saying 2.4 s.
    private var movie: Data {
        var mvhd = be(UInt32(108)) + Data("mvhd".utf8) + Data(count: 12)
        mvhd += be(UInt32(90000)) + be(UInt32(216000)) + Data(count: 80)
        let moov = be(UInt32(8 + mvhd.count)) + Data("moov".utf8) + mvhd
        let mdat = be(UInt32(1)) + Data("mdat".utf8) + be(UInt64(16 + 500)) + Data(repeating: 7, count: 500)
        return be(UInt32(28)) + Data("ftyp".utf8) + Data(count: 20) + mdat + moov
    }

    private func connect(pages: [Data], file: Data = Data(), dates: UInt32 = 1, recording: UInt8 = 0) async throws -> (
        SonyCamera, FakeTransport
    ) {
        let transport = try FakeTransport.a6700(priorityKey: 1)
        let answer = transport.respond
        var remaining = pages
        transport.respond = { command, data in
            let p = command.parameters
            switch command.operation.rawValue {
            case 0x923B: return (PTPResponse(code: .ok), le(dates))
            case 0x923C: return (PTPResponse(code: .ok), remaining.removeFirst())
            case 0x923D:
                let start = Int(UInt64(p[2]) | UInt64(p[3]) << 32)
                let end = min(start + Int(p[4] & 0x7FFF_FFFF), file.count)
                return (PTPResponse(code: .ok), file.subdata(in: start..<end))
            default:
                let (response, reply) = try answer(command, data)
                guard command.operation == .getAllExtDevicePropInfo else { return (response, reply) }
                return (response, try FakeTransport.dataset(reply, setting: 0xD21D, to: recording))
            }
        }
        let camera = SonyCamera(name: "A6700", transport: transport)
        try await camera.connect()
        return (camera, transport)
    }

    /// The A6700 lists RAW+JPEG as one content with two files.
    @Test func listsPhotosAndClips() async throws {
        let raw = "A:/DCIM/100MSDCF/DSC00456.ARW"
        let page = list([
            entry(1, files: [(1, "A:/DCIM/100MSDCF/DSC00456.JPG", 9), (2, raw, 20)], created: 1, type: 1),
            entry(2, "A:/PRIVATE/M4ROOT/CLIP/C0010.MP4", size: 5_000_000_000, created: 1_795_980_552_000),
            entry(3, "A:/DCIM/100MSDCF/DSC00457.JPG", size: 7, created: 2, type: 1),
            entry(4, "A:/PRIVATE/M4ROOT/CLIP/C0010M01.XML", size: 1, created: 3),
        ])
        let (camera, transport) = try await connect(pages: [page])
        defer { camera.disconnect() }
        let items = try await camera.listCard()
        #expect(items.map(\.name) == ["DSC00456", "C0010.MP4", "DSC00457.JPG"])
        #expect(items.map(\.kind) == [.photo, .video, .photo])
        #expect(items.map(\.size) == [29, 5_000_000_000, 7])
        #expect(items[0].files.map(\.fileID) == [1, 2])
        #expect(items[0].thumbnailFile.name == "DSC00456.ARW")
        // Any other parameters crash the A6700.
        #expect(transport.sent(.getContentsInfoList).map(\.command.parameters) == [[0, 0, 100, 1, 0]])
    }

    @Test func pagesFromTheLastEntry() async throws {
        let first = list((1...100).map { entry($0, "A:/C\($0).MP4", size: 1, created: UInt64($0)) })
        let second = list([entry(101, "A:/C101.MP4", size: 1, created: 101)])
        let (camera, transport) = try await connect(pages: [first, second])
        defer { camera.disconnect() }
        #expect(try await camera.listCard().count == 101)
        #expect(transport.sent(.getContentsInfoList).last?.command.parameters == [100, 0, 100, 1, 0])
    }

    /// With an empty card 0x923C hangs the camera's session.
    @Test func asksNothingMoreOfAnEmptyCard() async throws {
        let (camera, transport) = try await connect(pages: [], dates: 0)
        defer { camera.disconnect() }
        #expect(try await camera.listCard().isEmpty)
        #expect(transport.sent(.getContentsInfoList).isEmpty)
    }

    @Test func touchesNothingWhileRecording() async throws {
        let (camera, transport) = try await connect(pages: [], recording: 1)
        defer { camera.disconnect() }
        await #expect(throws: SonyCamera.ContentsError.recording) { try await camera.listCard() }
        #expect(transport.sent(.getCapturedDateList).isEmpty)
    }

    @Test func refusesATruncatedList() async throws {
        let (camera, _) = try await connect(pages: [list([entry(1, "A:/C1.MP4", size: 1, created: 1)]).dropLast(9)])
        defer { camera.disconnect() }
        await #expect(throws: ProtocolError.self) { try await camera.listCard() }
    }

    @Test func readsTheDuration() async throws {
        let (camera, _) = try await connect(pages: [], file: movie)
        defer { camera.disconnect() }
        let clip = CardFile(id: 2, fileID: 5, name: "C.MP4", size: UInt64(movie.count), created: .now)
        #expect(try await camera.duration(of: clip) == 2.4)
    }

    @Test func downloadsFromAnOffsetAndMarksTheLastChunk() async throws {
        let file = Data((0..<10).map { UInt8($0) })
        let (camera, transport) = try await connect(pages: [], file: file)
        defer { camera.disconnect() }
        let clip = CardFile(id: 2, fileID: 5, name: "C.MP4", size: 10, created: .now)
        var got = Data()
        try await camera.download(clip, from: 3, chunkSize: 4) { got += $0 }
        #expect(got == file.dropFirst(3))
        let file5: UInt32 = 1 << 24 | 5
        let expected: [[UInt32]] = [[2, file5, 3, 0, 4], [2, file5, 7, 0, 3 | 1 << 31]]
        let sent = transport.sent(.getContentsData).map(\.command.parameters)
        #expect(sent == expected)
    }

    /// What the A6700 answered for 0xE0F3 on firmware 2.00: enabled, 1.
    private static let deleteAllowed = Data([0xF3, 0xE0, 2, 0, 0, 1, 0, 1, 2, 0, 0, 0, 0])

    private static func clip7() throws -> CardItem {
        try #require(CardItem(id: 7, files: [CardFile(id: 7, fileID: 5, name: "C0007.MP4", size: 1, created: .now)]))
    }

    private func deleting(status: Data, result: UInt32?, clip: CardItem) async throws -> (SonyCamera, FakeTransport) {
        let (camera, transport) = try await connect(pages: [])
        let answer = transport.respond
        transport.respond = { [unowned transport] command, data in
            switch command.operation {
            case .getExtDeviceProp: return (PTPResponse(code: .ok), status)
            case .deleteContent:
                if let result {
                    Task { @MainActor in
                        transport.emit(PTPEvent(code: .deleteContentResult, parameters: [result, clip.id, 1]))
                    }
                }
                return (PTPResponse(code: .ok), Data())
            default: return try answer(command, data)
            }
        }
        return (camera, transport)
    }

    // A result returns at once; the long timeout only spares a busy CI
    // machine, which once took over 2 s to deliver it.
    @Test func deletesByContentIDAndSlotAndWaitsForTheResult() async throws {
        let clip = try Self.clip7()
        let (camera, transport) = try await deleting(status: Self.deleteAllowed, result: 1, clip: clip)
        defer { camera.disconnect() }
        try await camera.delete(clip, timeout: .seconds(60))
        #expect(transport.sent(.getExtDeviceProp).map(\.command.parameters) == [[0xE0F3]])
        #expect(transport.sent(.deleteContent).map(\.command.parameters) == [[7, 1]])
    }

    @Test func reportsAFailedOrSilentDelete() async throws {
        let clip = try Self.clip7()
        let (failing, _) = try await deleting(status: Self.deleteAllowed, result: 2, clip: clip)
        await #expect(throws: SonyCamera.ContentsError.deleteFailed) { try await failing.delete(clip, timeout: .seconds(60)) }
        failing.disconnect()
        let (silent, _) = try await deleting(status: Self.deleteAllowed, result: nil, clip: clip)
        await #expect(throws: SonyCamera.ContentsError.deleteUnconfirmed) {
            try await silent.delete(clip, timeout: .milliseconds(50))
        }
        silent.disconnect()
    }

    @Test func sendsNoDeleteWhenTheCameraDoesNotAllowIt() async throws {
        let clip = try Self.clip7()
        var disallowed = Self.deleteAllowed
        disallowed[7] = 0
        for status in [disallowed, Data()] {
            let (camera, transport) = try await deleting(status: status, result: 1, clip: clip)
            await #expect(throws: SonyCamera.ContentsError.deleteNotAllowed) { try await camera.delete(clip) }
            #expect(transport.sent(.deleteContent).isEmpty)
            camera.disconnect()
        }
    }

    @Test func deletesNothingWhileRecording() async throws {
        let (camera, transport) = try await connect(pages: [], recording: 1)
        defer { camera.disconnect() }
        let clip = try Self.clip7()
        await #expect(throws: SonyCamera.ContentsError.recording) { try await camera.delete(clip) }
        #expect(transport.sent(.deleteContent).isEmpty && transport.sent(.getExtDeviceProp).isEmpty)
    }

    /// Seen on the A6700: busy for a moment after reading a file's parts.
    @Test(arguments: [(2, true), (3, false)]) func retriesABusyCameraOnlyAFewTimes(busy: Int, succeeds: Bool) async throws {
        let (camera, transport) = try await connect(pages: [])
        defer { camera.disconnect() }
        camera.contentsBusyPauses = [.milliseconds(1), .milliseconds(1)]
        var left = busy
        transport.respond = { command, _ in
            guard command.operation == .getContentsCompressed else { return (PTPResponse(code: .ok), Data()) }
            left -= 1
            return left >= 0 ? (PTPResponse(code: .deviceBusy), Data()) : (PTPResponse(code: .ok), Data([1]))
        }
        let clip = CardFile(id: 2, fileID: 5, name: "C.MP4", size: 1, created: .now)
        let result = try? await camera.thumbnail(of: clip)
        #expect((result == Data([1])) == succeeds)
        #expect(transport.sent(.getContentsCompressed).count == 3)
    }
}
