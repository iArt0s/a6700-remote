import Foundation

/// One box of an MP4: where it is, how long its header is, how big it is.
public struct MP4Box: Sendable, Equatable {
    public let type: String
    public let offset: UInt64
    public let headerSize: Int
    public let size: UInt64

    public var end: UInt64 { offset + size }
}

/// Just enough of the MP4 format to find boxes; nothing is decoded.
public enum MP4Boxes {
    public enum Failure: Error, Equatable { case malformed }

    /// The file's top-level boxes, read from their headers only.
    public static func top(in url: URL) throws -> [MP4Box] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        var boxes: [MP4Box] = []
        var offset: UInt64 = 0
        while offset + 8 <= length {
            try handle.seek(toOffset: offset)
            guard let head = try handle.read(upToCount: 16), head.count >= 8 else { throw Failure.malformed }
            let box = try header(head, at: offset, fileEnd: length)
            boxes.append(box)
            offset = box.end
        }
        guard offset == length else { throw Failure.malformed }
        return boxes
    }

    /// The boxes inside `data[range]`, offsets counted in `data`.
    public static func children(of data: Data, in range: Range<Int>) throws -> [MP4Box] {
        var boxes: [MP4Box] = []
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound {
            let head = data.subdata(in: offset..<min(offset + 16, range.upperBound))
            let box = try header(head, at: UInt64(offset), fileEnd: UInt64(range.upperBound))
            boxes.append(box)
            offset = Int(box.end)
        }
        guard offset == range.upperBound else { throw Failure.malformed }
        return boxes
    }

    /// A box's header; `fileEnd` is where a size-0 box ends.
    static func header(_ head: Data, at offset: UInt64, fileEnd: UInt64) throws -> MP4Box {
        let small = UInt64(head.bigEndian32(at: 0))
        let type = String(decoding: head.subdata(in: 4..<8), as: UTF8.self)
        let box: MP4Box
        switch small {
        case 0: box = MP4Box(type: type, offset: offset, headerSize: 8, size: fileEnd - offset)
        case 1:
            guard head.count >= 16 else { throw Failure.malformed }
            box = MP4Box(type: type, offset: offset, headerSize: 16, size: head.bigEndian64(at: 8))
        default: box = MP4Box(type: type, offset: offset, headerSize: 8, size: small)
        }
        guard box.size >= UInt64(box.headerSize), box.end <= fileEnd else { throw Failure.malformed }
        return box
    }

    /// The header of an `mdat` holding `payload` bytes, always 64-bit.
    public static func mdatHeader(payload: UInt64) -> Data {
        var data = Data()
        data.appendBigEndian(UInt32(1))
        data.append(contentsOf: Array("mdat".utf8))
        data.appendBigEndian(payload + 16)
        return data
    }

    /// `payload` wrapped in a box of `type`.
    static func box(_ type: String, _ payload: Data) -> Data {
        var data = Data()
        let size = UInt64(payload.count) + 8
        if size <= UInt64(UInt32.max) {
            data.appendBigEndian(UInt32(size))
            data.append(contentsOf: Array(type.utf8))
        } else {
            data.appendBigEndian(UInt32(1))
            data.append(contentsOf: Array(type.utf8))
            data.appendBigEndian(size + 8)
        }
        data.append(payload)
        return data
    }
}

/// One run of the new sound in the file.
public struct SoundChunk: Sendable, Equatable {
    public let offset: UInt64
    public let frames: UInt32

    public init(offset: UInt64, frames: UInt32) {
        self.offset = offset
        self.frames = frames
    }
}

/// A track's length in its own time scale.
public struct TrackDuration: Sendable, Equatable {
    public let value: UInt64
    public let timescale: UInt32

    public var seconds: Double { Double(value) / Double(timescale) }
}

/// Replaces the sound track's index in a `moov`; every other byte stays.
public enum SoundTrackEdit {
    public enum Failure: Error, Equatable { case noSoundTrack, malformed }

    /// Each `trak` with its handler type (`vide`, `soun`, `meta`…) and bytes.
    public static func traks(in moov: Data) throws -> [(handler: String, bytes: Data)] {
        let top = try moovBox(moov)
        return try MP4Boxes.children(of: moov, in: payload(top)).filter { $0.type == "trak" }.map {
            (try handler(of: $0, in: moov), moov.subdata(in: range($0)))
        }
    }

    /// The sound track's length, from its `mdhd`.
    public static func soundDuration(in moov: Data) throws -> TrackDuration {
        let top = try moovBox(moov)
        guard
            let trak = try MP4Boxes.children(of: moov, in: payload(top)).first(where: {
                $0.type == "trak" && (try? handler(of: $0, in: moov)) == "soun"
            })
        else { throw Failure.noSoundTrack }
        let mdhd = try find(["mdia", "mdhd"], in: trak, of: moov)
        let body = moov.subdata(in: payload(mdhd))
        if body[body.startIndex] == 1 {
            return TrackDuration(value: body.bigEndian64(at: 24), timescale: body.bigEndian32(at: 20))
        }
        return TrackDuration(value: UInt64(body.bigEndian32(at: 16)), timescale: body.bigEndian32(at: 12))
    }

    /// A new `moov`: the first sound track now plays `chunks` of LPCM
    /// (little-endian, interleaved), any other sound track is left out, and
    /// everything else is copied as it was.
    public static func rewrite(
        moov: Data, chunks: [SoundChunk], sampleRate: UInt32, channels: UInt16, bits: UInt16
    ) throws -> Data {
        let top = try moovBox(moov)
        var body = Data()
        var replaced = false
        for child in try MP4Boxes.children(of: moov, in: payload(top)) {
            if child.type == "trak", try handler(of: child, in: moov) == "soun" {
                guard !replaced else { continue }
                replaced = true
                body.append(
                    try soundTrak(
                        child, of: moov, chunks: chunks, sampleRate: sampleRate, channels: channels, bits: bits))
            } else {
                body.append(moov.subdata(in: range(child)))
            }
        }
        guard replaced else { throw Failure.noSoundTrack }
        return MP4Boxes.box("moov", body)
    }

    private static func soundTrak(
        _ trak: MP4Box, of moov: Data, chunks: [SoundChunk], sampleRate: UInt32, channels: UInt16, bits: UInt16
    ) throws -> Data {
        let frames = chunks.reduce(UInt64(0)) { $0 + UInt64($1.frames) }
        return try rebuild(trak, of: moov) { box in
            switch box.type {
            case "mdhd": return mdhd(moov.subdata(in: payload(box)), timescale: sampleRate, duration: frames)
            case "stbl":
                return stbl(chunks: chunks, frames: frames, sampleRate: sampleRate, channels: channels, bits: bits)
            default: return nil
            }
        }
    }

    /// Copies `box`, going into `mdia` and `minf`; `replace` may give new
    /// bytes for a box.
    private static func rebuild(_ box: MP4Box, of data: Data, replace: (MP4Box) throws -> Data?) throws -> Data {
        var body = Data()
        for child in try MP4Boxes.children(of: data, in: payload(box)) {
            if let new = try replace(child) {
                body.append(new)
            } else if ["mdia", "minf"].contains(child.type) {
                body.append(try rebuild(child, of: data, replace: replace))
            } else {
                body.append(data.subdata(in: range(child)))
            }
        }
        return MP4Boxes.box(box.type, body)
    }

    private static func mdhd(_ old: Data, timescale: UInt32, duration: UInt64) -> Data {
        var body = Data()
        let wide = old[old.startIndex] == 1 || duration > UInt64(UInt32.max)
        let oldWide = old[old.startIndex] == 1
        // Times and language are kept.
        let created = oldWide ? old.bigEndian64(at: 4) : UInt64(old.bigEndian32(at: 4))
        let modified = oldWide ? old.bigEndian64(at: 12) : UInt64(old.bigEndian32(at: oldWide ? 12 : 8))
        let tail = old.subdata(in: (old.startIndex + (oldWide ? 32 : 20))..<(old.startIndex + (oldWide ? 36 : 24)))
        if wide {
            body.appendBigEndian(UInt32(1) << 24 | (old.bigEndian32(at: 0) & 0xFF_FFFF))
            body.appendBigEndian(created)
            body.appendBigEndian(modified)
            body.appendBigEndian(timescale)
            body.appendBigEndian(duration)
        } else {
            body.appendBigEndian(old.bigEndian32(at: 0))
            body.appendBigEndian(UInt32(created))
            body.appendBigEndian(UInt32(modified))
            body.appendBigEndian(timescale)
            body.appendBigEndian(UInt32(duration))
        }
        body.append(tail)
        return MP4Boxes.box("mdhd", body)
    }

    /// The sample table as AVAssetWriter writes 24-bit LPCM in MP4: an
    /// `ipcm` entry with `pcmC` and `chnl`, one sample per frame.
    private static func stbl(
        chunks: [SoundChunk], frames: UInt64, sampleRate: UInt32, channels: UInt16, bits: UInt16
    ) -> Data {
        var entry = Data(count: 6)
        entry.appendBigEndian(UInt16(1))  // data reference
        entry.append(Data(count: 8))
        entry.appendBigEndian(channels)
        entry.appendBigEndian(UInt16(16))  // as AVAssetWriter writes it
        entry.append(Data(count: 4))
        entry.appendBigEndian(sampleRate << 16)
        var pcm = Data()
        pcm.appendBigEndian(UInt32(0))
        pcm.append(contentsOf: [0x01, UInt8(bits)])  // little endian
        entry.append(MP4Boxes.box("pcmC", pcm))
        var layout = Data()
        layout.appendBigEndian(UInt32(1) << 24)  // version 1
        // Channel-structured, ordered; stereo as a defined layout.
        layout.append(contentsOf: [0x11, UInt8(channels), channels == 2 ? 2 : 0, 0x00])
        entry.append(MP4Boxes.box("chnl", layout))
        var stsd = Data()
        stsd.appendBigEndian(UInt32(0))
        stsd.appendBigEndian(UInt32(1))
        stsd.append(MP4Boxes.box("ipcm", entry))

        var stts = Data()
        stts.appendBigEndian(UInt32(0))
        stts.appendBigEndian(UInt32(1))
        stts.appendBigEndian(UInt32(frames))
        stts.appendBigEndian(UInt32(1))

        var runs: [(first: UInt32, frames: UInt32)] = []
        for (index, chunk) in chunks.enumerated() where runs.last?.frames != chunk.frames {
            runs.append((UInt32(index + 1), chunk.frames))
        }
        var stsc = Data()
        stsc.appendBigEndian(UInt32(0))
        stsc.appendBigEndian(UInt32(runs.count))
        for run in runs {
            stsc.appendBigEndian(run.first)
            stsc.appendBigEndian(run.frames)
            stsc.appendBigEndian(UInt32(1))
        }

        var stsz = Data()
        stsz.appendBigEndian(UInt32(0))
        stsz.appendBigEndian(UInt32(channels) * UInt32(bits / 8))
        stsz.appendBigEndian(UInt32(frames))

        var co64 = Data()
        co64.appendBigEndian(UInt32(0))
        co64.appendBigEndian(UInt32(chunks.count))
        for chunk in chunks { co64.appendBigEndian(chunk.offset) }

        return MP4Boxes.box(
            "stbl",
            MP4Boxes.box("stsd", stsd) + MP4Boxes.box("stts", stts) + MP4Boxes.box("stsc", stsc)
                + MP4Boxes.box("stsz", stsz) + MP4Boxes.box("co64", co64))
    }

    private static func moovBox(_ moov: Data) throws -> MP4Box {
        let box = try MP4Boxes.header(
            moov.subdata(in: 0..<min(16, moov.count)), at: 0, fileEnd: UInt64(moov.count))
        guard box.type == "moov", box.size == UInt64(moov.count) else { throw Failure.malformed }
        return box
    }

    private static func handler(of trak: MP4Box, in data: Data) throws -> String {
        let hdlr = try find(["mdia", "hdlr"], in: trak, of: data)
        let body = payload(hdlr)
        guard body.count >= 12 else { throw Failure.malformed }
        return String(decoding: data.subdata(in: (body.lowerBound + 8)..<(body.lowerBound + 12)), as: UTF8.self)
    }

    private static func find(_ path: [String], in box: MP4Box, of data: Data) throws -> MP4Box {
        var current = box
        for type in path {
            guard let next = try MP4Boxes.children(of: data, in: payload(current)).first(where: { $0.type == type })
            else { throw Failure.malformed }
            current = next
        }
        return current
    }

    private static func range(_ box: MP4Box) -> Range<Int> { Int(box.offset)..<Int(box.end) }
    private static func payload(_ box: MP4Box) -> Range<Int> { (Int(box.offset) + box.headerSize)..<Int(box.end) }
}

extension Data {
    func bigEndian32(at offset: Int) -> UInt32 {
        self[(startIndex + offset)..<(startIndex + offset + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    func bigEndian64(at offset: Int) -> UInt64 {
        self[(startIndex + offset)..<(startIndex + offset + 8)].reduce(0) { $0 << 8 | UInt64($1) }
    }

    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
