import Foundation

/// Turns YouTube's DASH audio (a *fragmented* MP4: ftyp, moov, sidx, then moof+mdat pairs) into a
/// plain .m4a (ftyp, moov with a full sample table, one mdat), which iOS plays and exports happily.
///
/// The audio data is copied untouched; only the index is rebuilt. Logic was prototyped and checked
/// on a real YouTube file (it decodes and seeks correctly) before being ported here.
enum DashRemuxer {
    enum Failure: LocalizedError {
        case malformed(String)
        var errorDescription: String? {
            if case .malformed(let what) = self { return "Unexpected audio format (\(what))." }
            return nil
        }
    }

    private struct Box {
        let type: String
        let start: Int
        let size: Int
        let header: Int
        var end: Int { start + size }
        var body: Int { start + header }
    }

    /// True if the file is fragmented (has moof boxes) and so needs converting.
    static func isFragmented(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(4_000_000))
        return children(bytes, 0, bytes.count).contains { $0.type == "moof" || $0.type == "sidx" }
    }

    static func convert(_ data: Data) throws -> Data {
        let d = [UInt8](data)
        let top = children(d, 0, d.count)
        guard let moov = top.first(where: { $0.type == "moov" }) else { throw Failure.malformed("no moov") }
        guard let trak = find(d, moov, ["trak"]),
              let mdhd = find(d, trak, ["mdia", "mdhd"]),
              let stsd = find(d, trak, ["mdia", "minf", "stbl", "stsd"]) else { throw Failure.malformed("no track") }

        let timescale = d[mdhd.body] == 1 ? u32(d, mdhd.body + 4 + 16) : u32(d, mdhd.body + 4 + 8)

        var trexDuration: UInt32 = 0
        var trexSize: UInt32 = 0
        if let trex = find(d, moov, ["mvex", "trex"]) {
            trexDuration = u32(d, trex.body + 12)
            trexSize = u32(d, trex.body + 16)
        }

        var durations: [UInt32] = []
        var sizes: [UInt32] = []
        var offsets: [Int] = []

        for moof in top where moof.type == "moof" {
            for traf in children(d, moof.body, moof.end) where traf.type == "traf" {
                let parts = children(d, traf.body, traf.end)
                guard let tfhd = parts.first(where: { $0.type == "tfhd" }) else { continue }
                let tfFlags = u32(d, tfhd.body) & 0xFFFFFF
                var q = tfhd.body + 8                       // version/flags + track_ID
                var baseOffset = moof.start
                if tfFlags & 0x1 != 0 { baseOffset = Int(u64(d, q)); q += 8 }
                if tfFlags & 0x2 != 0 { q += 4 }
                var defaultDuration = trexDuration
                var defaultSize = trexSize
                if tfFlags & 0x8 != 0 { defaultDuration = u32(d, q); q += 4 }
                if tfFlags & 0x10 != 0 { defaultSize = u32(d, q); q += 4 }

                for trun in parts where trun.type == "trun" {
                    let flags = u32(d, trun.body) & 0xFFFFFF
                    var p = trun.body + 4
                    let count = Int(u32(d, p)); p += 4
                    var dataOffset = 0
                    if flags & 0x1 != 0 { dataOffset = Int(Int32(bitPattern: u32(d, p))); p += 4 }
                    if flags & 0x4 != 0 { p += 4 }
                    var position = baseOffset + dataOffset
                    for _ in 0..<count {
                        var duration = defaultDuration
                        var size = defaultSize
                        if flags & 0x100 != 0 { duration = u32(d, p); p += 4 }
                        if flags & 0x200 != 0 { size = u32(d, p); p += 4 }
                        if flags & 0x400 != 0 { p += 4 }
                        if flags & 0x800 != 0 { p += 4 }
                        guard position >= 0, position + Int(size) <= d.count else { throw Failure.malformed("sample out of range") }
                        durations.append(duration)
                        sizes.append(size)
                        offsets.append(position)
                        position += Int(size)
                    }
                }
            }
        }
        guard !sizes.isEmpty else { throw Failure.malformed("no samples") }

        let total = durations.reduce(UInt64(0)) { $0 + UInt64($1) }
        let totalDuration = UInt32(truncatingIfNeeded: total)

        // Run-length time-to-sample table.
        var stts: [(count: UInt32, duration: UInt32)] = []
        for duration in durations {
            if let last = stts.last, last.duration == duration {
                stts[stts.count - 1].count += 1
            } else {
                stts.append((1, duration))
            }
        }

        let ftyp = box("ftyp", cat(ascii("M4A "), be32(0), ascii("M4A "), ascii("mp42"), ascii("isom")))
        let stsdCopy = Data(d[stsd.start..<stsd.end])

        func makeMoov(dataStart: UInt32) -> Data {
            var sttsBody = cat(be32(0), be32(UInt32(stts.count)))
            for entry in stts { sttsBody.append(be32(entry.count)); sttsBody.append(be32(entry.duration)) }

            var stszBody = cat(be32(0), be32(0), be32(UInt32(sizes.count)))
            for size in sizes { stszBody.append(be32(size)) }

            var stcoBody = cat(be32(0), be32(UInt32(sizes.count)))
            var offset = dataStart
            for size in sizes {
                stcoBody.append(be32(offset))
                offset &+= size
            }

            // One sample per chunk keeps the tables simple.
            let stsc = box("stsc", cat(be32(0), be32(1), be32(1), be32(1), be32(1)))
            let stbl = box("stbl", cat(stsdCopy, box("stts", sttsBody), stsc, box("stsz", stszBody), box("stco", stcoBody)))
            let dinf = box("dinf", box("dref", cat(be32(0), be32(1), box("url ", be32(1)))))
            let smhd = box("smhd", cat(be32(0), be16(0), be16(0)))
            let minf = box("minf", cat(smhd, dinf, stbl))
            let hdlr = box("hdlr", cat(be32(0), be32(0), ascii("soun"), Data(count: 12), ascii("SoundHandler"), Data(count: 1)))
            let mdhdNew = box("mdhd", cat(be32(0), be32(0), be32(0), be32(timescale), be32(totalDuration), be16(0x55C4), be16(0)))
            let mdia = box("mdia", cat(mdhdNew, hdlr, minf))
            let tkhd = box("tkhd", cat(be32(0x000003), be32(0), be32(0), be32(1), be32(0), be32(totalDuration),
                                       Data(count: 8), be16(0), be16(0), be16(0x0100), be16(0), matrix(), be32(0), be32(0)))
            let trakNew = box("trak", cat(tkhd, mdia))
            let mvhd = box("mvhd", cat(be32(0), be32(0), be32(0), be32(timescale), be32(totalDuration), be32(0x00010000),
                                       be16(0x0100), Data(count: 10), matrix(), Data(count: 24), be32(2)))
            return box("moov", cat(mvhd, trakNew))
        }

        let moovSize = makeMoov(dataStart: 0).count
        let dataStart = UInt32(ftyp.count + moovSize + 8)
        let moovFinal = makeMoov(dataStart: dataStart)

        let dataLength = sizes.reduce(0) { $0 + Int($1) }
        var output = Data(capacity: ftyp.count + moovFinal.count + 8 + dataLength)
        output.append(ftyp)
        output.append(moovFinal)
        output.append(be32(UInt32(dataLength + 8)))
        output.append(ascii("mdat"))
        d.withUnsafeBufferPointer { buffer in
            for i in 0..<sizes.count {
                let start = offsets[i]
                output.append(buffer.baseAddress! + start, count: Int(sizes[i]))
            }
        }
        return output
    }

    // MARK: - Reading

    private static func u32(_ d: [UInt8], _ p: Int) -> UInt32 {
        guard p + 4 <= d.count else { return 0 }
        return UInt32(d[p]) << 24 | UInt32(d[p + 1]) << 16 | UInt32(d[p + 2]) << 8 | UInt32(d[p + 3])
    }

    private static func u64(_ d: [UInt8], _ p: Int) -> UInt64 {
        UInt64(u32(d, p)) << 32 | UInt64(u32(d, p + 4))
    }

    private static func children(_ d: [UInt8], _ from: Int, _ to: Int) -> [Box] {
        var list: [Box] = []
        var p = from
        while p + 8 <= to {
            var size = Int(u32(d, p))
            let type = String(decoding: d[(p + 4)..<(p + 8)], as: UTF8.self)
            var header = 8
            if size == 1 {
                guard p + 16 <= to else { break }
                size = Int(u64(d, p + 8))
                header = 16
            } else if size == 0 {
                size = to - p
            }
            if size < header || p + size > to { break }
            list.append(Box(type: type, start: p, size: size, header: header))
            p += size
        }
        return list
    }

    private static func find(_ d: [UInt8], _ parent: Box, _ path: [String]) -> Box? {
        var current = parent
        for type in path {
            guard let next = children(d, current.body, current.end).first(where: { $0.type == type }) else { return nil }
            current = next
        }
        return current
    }

    // MARK: - Writing

    private static func be32(_ v: UInt32) -> Data {
        Data([UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)])
    }

    private static func be16(_ v: UInt16) -> Data {
        Data([UInt8(v >> 8), UInt8(v & 0xFF)])
    }

    private static func ascii(_ s: String) -> Data {
        Data(s.utf8)
    }

    private static func box(_ type: String, _ body: Data) -> Data {
        cat(be32(UInt32(body.count + 8)), ascii(type), body)
    }

    private static func matrix() -> Data {
        cat(be32(0x00010000), be32(0), be32(0), be32(0), be32(0x00010000), be32(0), be32(0), be32(0), be32(0x40000000))
    }

    private static func cat(_ parts: Data...) -> Data {
        var out = Data(capacity: parts.reduce(0) { $0 + $1.count })
        for part in parts { out.append(part) }
        return out
    }
}
