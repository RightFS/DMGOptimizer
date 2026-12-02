import Foundation

struct ImageFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func expect(_ valid: Bool, _ message: String) throws {
    if !valid { throw ImageFailure(message) }
}

extension Data {
    func be<T: FixedWidthInteger>(_ type: T.Type, _ offset: Int) -> T {
        withUnsafeBytes { T(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }

    mutating func put<T: FixedWidthInteger>(_ value: T, _ offset: Int) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { replaceSubrange(offset..<(offset + $0.count), with: $0) }
    }

    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }
}

extension FileHandle {
    func exact(at offset: UInt64, count: Int) throws -> Data {
        try seek(toOffset: offset)
        var output = Data()
        while output.count < count {
            guard let bytes = try read(upToCount: count - output.count), !bytes.isEmpty else {
                throw ImageFailure("Unexpected end of disk image")
            }
            output.append(bytes)
        }
        return output
    }

    func transfer(to destination: FileHandle, offset: UInt64, length: UInt64) throws {
        var done: UInt64 = 0
        while done < length {
            let bytes = try exact(at: offset + done, count: Int(min(1 << 20, length - done)))
            try destination.write(contentsOf: bytes)
            done += UInt64(bytes.count)
        }
    }

    func checksum(offset: UInt64, length: UInt64) throws -> UInt32 {
        var crc = CRC32()
        var done: UInt64 = 0
        while done < length {
            let bytes = try exact(at: offset + done, count: Int(min(1 << 20, length - done)))
            crc.update(bytes)
            done += UInt64(bytes.count)
        }
        return crc.value
    }
}

struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { i in
        (0..<8).reduce(UInt32(i)) { c, _ in (c >> 1) ^ (c & 1 == 0 ? 0 : 0xedb88320) }
    }
    private var state: UInt32 = .max
    var value: UInt32 { ~state }

    mutating func update(_ data: Data) {
        var rolling = state
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let table = Self.table
            for x in bytes { rolling = table[Int((rolling ^ UInt32(x)) & 255)] ^ (rolling >> 8) }
        }
        state = rolling
    }

    // Shift the internal CRC by 2^n zero bytes, using powers of the linear one-byte transform.
    private static let zeroPowers: [[UInt32]] = {
        var columns = (0..<32).map { bit -> UInt32 in
            let state: UInt32 = 1 << bit
            return table[Int(state & 255)] ^ (state >> 8)
        }
        var powers = [columns]
        for _ in 1..<64 {
            columns = columns.map { apply(columns, $0) }
            powers.append(columns)
        }
        return powers
    }()

    private static func apply(_ columns: [UInt32], _ state: UInt32) -> UInt32 {
        var result: UInt32 = 0
        var state = state
        while state != 0 {
            result ^= columns[state.trailingZeroBitCount]
            state &= state - 1
        }
        return result
    }

    mutating func updateZeros(_ length: UInt64) {
        var length = length
        while length != 0 {
            state = Self.apply(Self.zeroPowers[length.trailingZeroBitCount], state)
            length &= length - 1
        }
    }
}

struct UDIFRun {
    static let raw: UInt32 = 1
    static let zero: UInt32 = 0
    static let ignore: UInt32 = 2
    static let comment: UInt32 = 0x7fff_fffe
    static let end: UInt32 = 0xffff_ffff
    static let xz: UInt32 = 0x8000_0008
    let kind: UInt32
    let tag: UInt32
    let sector: UInt64
    let count: UInt64
    let offset: UInt64
    let length: UInt64

    func append(to data: inout Data, offset: UInt64 = 0, length: UInt64 = 0) {
        data.appendBE(kind); data.appendBE(tag); data.appendBE(sector); data.appendBE(count)
        data.appendBE(offset); data.appendBE(length)
    }
}

struct UDIFTable {
    let header: Data
    let sectors: UInt64
    let hasCRC: Bool
    let runs: [UDIFRun]
}

struct UDROImage {
    static let sector: UInt64 = 512
    static let maxChunk = 4 * 1024 * 1024
    let size: UInt64
    var trailer: Data
    let fork: UInt64
    let forkLength: UInt64
    let plistOffset: UInt64
    let plistEnd: UInt64
    let hasForkCRC: Bool
    let tables: [UDIFTable]
    var plist: [String: Any]
    var resources: [String: Any]
    var entries: [[String: Any]]

    private static func hasCRC(_ data: Data, _ offset: Int) throws -> Bool {
        let type = data.be(UInt32.self, offset)
        let size = data.be(UInt32.self, offset + 4)
        try expect((type == 0 && size == 0) || (type == 2 && size == 32), "Unsupported UDIF checksum \(type)/\(size)")
        return type == 2
    }

    init(_ source: FileHandle) throws {
        size = try source.seekToEnd()
        try expect(size >= 512, "Missing KOLY trailer")
        let trailer = try source.exact(at: size - 512, count: 512)
        self.trailer = trailer
        try expect(trailer.be(UInt32.self, 0) == 0x6b6f_6c79 && trailer.be(UInt32.self, 4) == 4 && trailer.be(UInt32.self, 8) == 512, "Expected a version 4 KOLY trailer")
        try expect([16, 40, 48].allSatisfy { trailer.be(UInt64.self, $0) == 0 }
                   && trailer.be(UInt32.self, 56) <= 1 && trailer.be(UInt32.self, 60) <= 1,
                   "Unsupported segmented or resource-fork UDRO")
        try expect(trailer[232..<352].allSatisfy { $0 == 0 }, "Unsupported UDIF trailer extensions")
        fork = trailer.be(UInt64.self, 24)
        forkLength = trailer.be(UInt64.self, 32)
        plistOffset = trailer.be(UInt64.self, 216)
        let plistLength = trailer.be(UInt64.self, 224)
        try expect(plistOffset <= size - 512 && plistLength > 0 && plistLength <= size - 512 - plistOffset
                   && plistLength <= UInt64(Int.max) && fork <= plistOffset && forkLength <= plistOffset - fork,
                   "Invalid UDIF fork or property list bounds")
        plistEnd = plistOffset + plistLength
        hasForkCRC = try Self.hasCRC(trailer, 80)
        let hasMasterCRC = try Self.hasCRC(trailer, 352)
        let xml = try source.exact(at: plistOffset, count: Int(plistLength))
        guard let plist = try PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any],
              let resources = plist["resource-fork"] as? [String: Any],
              let entries = resources["blkx"] as? [[String: Any]], !entries.isEmpty else {
            throw ImageFailure("UDIF property list has no BLKX tables")
        }
        self.plist = plist; self.resources = resources; self.entries = entries
        var master = CRC32()
        var tables: [UDIFTable] = []
        var physicalRanges: [Range<UInt64>] = []
        for (i, entry) in entries.enumerated() {
            guard let data = entry["Data"] as? Data, data.count >= 204,
                  data.be(UInt32.self, 0) == 0x6d69_7368, data.be(UInt32.self, 4) == 1 else {
                throw ImageFailure("BLKX \(i): invalid mish header")
            }
            let sectors = data.be(UInt64.self, 16), base = data.be(UInt64.self, 24)
            let count = Int(data.be(UInt32.self, 200))
            try expect(count > 0 && data.count == 204 + count * 40 && sectors <= UInt64.max / Self.sector,
                       "BLKX \(i): invalid run count or sector range")
            let crc = try Self.hasCRC(data, 64)
            master.update(Data(data[72..<76]))
            var logical: UInt64 = 0
            var runs: [UDIFRun] = []
            for index in 0..<count {
                let off = 204 + 40 * index
                let kind = data.be(UInt32.self, off), tag = data.be(UInt32.self, off + 4)
                let sector = data.be(UInt64.self, off + 8), n = data.be(UInt64.self, off + 16)
                let offset = data.be(UInt64.self, off + 24), length = data.be(UInt64.self, off + 32)
                try expect(sector <= sectors && n <= sectors - sector && (kind == UDIFRun.comment || logical == sector),
                           "BLKX \(i)/\(index): noncontiguous or invalid sector map")
                var absolute: UInt64 = 0
                switch kind {
                case UDIFRun.raw:
                    try expect(n > 0 && length == n * Self.sector && base <= forkLength && offset <= forkLength - base && length <= forkLength - base - offset,
                               "BLKX \(i)/\(index): invalid raw payload")
                    absolute = fork + base + offset
                    physicalRanges.append(absolute..<(absolute + length))
                case UDIFRun.zero, UDIFRun.ignore:
                    try expect(length == 0, "BLKX \(i)/\(index): marker has a payload")
                case UDIFRun.comment:
                    try expect(n == 0 && length == 0, "BLKX \(i)/\(index): invalid comment")
                case UDIFRun.end:
                    try expect(n == 0 && length == 0 && index == count - 1 && sector == sectors,
                               "BLKX \(i)/\(index): invalid terminator")
                default:
                    throw ImageFailure("BLKX \(i)/\(index): unexpected UDRO run type \(String(kind, radix: 16))")
                }
                if kind != UDIFRun.comment { logical = sector + n }
                runs.append(UDIFRun(kind: kind, tag: tag, sector: sector, count: n, offset: absolute, length: length))
            }
            try expect(runs.last?.kind == UDIFRun.end, "BLKX \(i): missing terminator")
            tables.append(UDIFTable(header: Data(data.prefix(204)), sectors: sectors, hasCRC: crc, runs: runs))
        }
        var end = fork
        for range in physicalRanges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            try expect(range.lowerBound >= end, "Overlapping UDRO payloads")
            end = range.upperBound
        }
        self.tables = tables
        try expect(!hasMasterCRC || master.value == trailer.be(UInt32.self, 360), "KOLY master CRC32 mismatch")
        if hasForkCRC {
            let actual = try source.checksum(offset: fork, length: forkLength)
            try expect(actual == trailer.be(UInt32.self, 88), "UDRO data fork CRC32 mismatch")
        }
    }
}
