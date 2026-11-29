import Foundation

/// One page of the card's contents (`0x923C`): layout from alpha2go's
/// protocol notes, checked against an A6700 over USB.
public struct ContentsList: Sendable {
    public struct File: Sendable {
        public let contentID: UInt32
        public let fileID: UInt16
        public let path: String
        public let size: UInt64
        /// Milliseconds since 1970; the list's paging cursor.
        public let createdUTC: UInt64
        /// The camera's own clock, as if it were UTC.
        public let createdLocal: UInt64
    }

    public let count: Int
    public let files: [File]
    /// The last entry's creation time.
    public let cursor: UInt64

    public init(_ data: Data) throws(ProtocolError) {
        var reader = ByteReader(data)
        reader.seek(to: 0x90)
        count = Int(try reader.read(UInt32.self))
        var files: [File] = []
        var cursor: UInt64 = 0
        for _ in 0..<count {
            _ = try reader.read(UInt32.self)  // type
            let id = try reader.read(UInt32.self)
            _ = try reader.readBytes(5 * 4)
            let utc = try reader.read(UInt64.self)
            _ = try reader.read(UInt64.self)
            let local = try reader.read(UInt64.self)
            _ = try reader.readBytes(8 + 3 * 4)
            _ = try reader.readBytes(Int(try reader.read(UInt32.self)))  // shot marks
            cursor = utc
            for _ in 0..<(try reader.read(UInt32.self)) {
                let fileID = UInt16(truncatingIfNeeded: try reader.read(UInt32.self))
                let path = try reader.readBytes(Int(try reader.read(UInt32.self)))
                _ = try reader.read(UInt32.self)  // format
                let size = try reader.read(UInt64.self)
                _ = try reader.readBytes(32)  // UMID
                for length in [8, 0x4C, 0x10] where try reader.read(UInt32.self) != 0 {
                    _ = try reader.readBytes(length)
                }
                files.append(
                    File(
                        contentID: id, fileID: fileID,
                        path: String(decoding: path.prefix { $0 != 0 }, as: UTF8.self), size: size, createdUTC: utc,
                        createdLocal: local))
            }
        }
        self.files = files
        self.cursor = cursor
    }
}
