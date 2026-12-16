import CXZBridge
import Darwin
import Dispatch
import Foundation

public enum OptimizationMode: String, CaseIterable, Sendable {
    case quick
    case adaptive
}

public struct OptimizationResult: Sendable {
    public let inputBytes: Int64
    public let outputBytes: Int64
    public let chunks: Int
    public let filterWins: [String: Int]
}

private struct Filter {
    let id: UInt32
    let parameter: UInt32
    let name: String
    static let none = Filter(id: 0, parameter: 0, name: "none")
    static let arm = Filter(id: 1, parameter: 0, name: "arm64")
    static let x86 = Filter(id: 2, parameter: 0, name: "x86")
    static let quick = [none, arm, x86]
    static let all = quick
        + [UInt32(1), 2, 4, 8].map { Filter(id: 3, parameter: $0, name: "delta\($0)") }
}

private struct Encoded: Sendable {
    let data: Data
    let filterName: String
}

private enum Codec {
    private static func settings(dictionary: UInt32, extreme: Bool) -> cxz_options {
        var options = cxz_options()
        cxz_options_init(&options, extreme ? (9 | 0x8000_0000) : 6, dictionary)
        return options
    }

    private static let quick = settings(dictionary: UInt32(UDROImage.maxChunk), extreme: false)
    private static let full: [cxz_options] = {
        var candidates: [cxz_options] = []
        for mib: UInt32 in [4, 2, 1] {
            let dictionary = mib << 20
            candidates.append(settings(dictionary: dictionary, extreme: false))
            let extreme = settings(dictionary: dictionary, extreme: true)
            candidates.append(extreme)
            let custom: [(UInt32, UInt32, UInt32)] = [(2, 2, 2), (0, 0, 0), (3, 0, 0), (0, 2, 2), (4, 0, 2)]
            for (lc, lp, pb) in custom {
                var options = extreme
                options.lc = lc; options.lp = lp; options.pb = pb
                if lc == 4 { options.depth = 1024 }
                candidates.append(options)
            }
            if mib == 4 {
                var options = settings(dictionary: 512 << 10, extreme: true)
                options.nice_len = 273; options.depth = 1024
                candidates.append(options)
            }
        }
        return candidates
    }()

    static func encode(_ bytes: Data, filter: Filter, options base: cxz_options) throws -> Encoded {
        var options = base
        options.filter = filter.id
        options.filter_parameter = filter.parameter
        var result: UnsafeMutablePointer<UInt8>?
        var length = 0
        let status = bytes.withUnsafeBytes { input in
            cxz_encode(input.bindMemory(to: UInt8.self).baseAddress, bytes.count, &options, &result, &length)
        }
        defer { cxz_free(result) }
        guard status == 0, let result else {
            throw ImageFailure("XZ encoding failed: \(String(cString: cxz_error(status)))")
        }
        return Encoded(data: Data(bytes: result, count: length), filterName: filter.name)
    }

    static func best(_ bytes: Data, mode: OptimizationMode, useFilters: Bool) throws -> Encoded {
        let filters: [Filter] = !useFilters ? [.none] : mode == .quick ? Filter.quick : Filter.all
        let configurations = mode == .quick ? [quick] : full
        var best: Encoded?
        for filter in filters {
            for options in configurations {
                let candidate = try encode(bytes, filter: filter, options: options)
                if best.map({ candidate.data.count < $0.data.count }) ?? true { best = candidate }
            }
        }
        guard let winner = best else { throw ImageFailure("No compression candidates") }
        var result: UnsafeMutablePointer<UInt8>?
        let encoded = winner.data
        let status = encoded.withUnsafeBytes { input in
            cxz_decode(input.bindMemory(to: UInt8.self).baseAddress, encoded.count, &result, bytes.count)
        }
        defer { cxz_free(result) }
        guard status == 0, let result else {
            throw ImageFailure("XZ decoding failed: \(String(cString: cxz_error(status)))")
        }
        try expect(bytes.withUnsafeBytes { memcmp($0.baseAddress!, result, bytes.count) == 0 }, "XZ round-trip mismatch")
        return winner
    }
}

private struct Chunk: Sendable {
    let sector: UInt64
    let bytes: Data
}

private final class ChunkResults: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Result<Encoded, Error>?]
    init(count: Int) { values = Array(repeating: nil, count: count) }
    func set(_ value: Result<Encoded, Error>, at index: Int) {
        lock.lock(); defer { lock.unlock() }
        values[index] = value
    }
    func read() throws -> [Encoded] {
        lock.lock(); defer { lock.unlock() }
        return try values.map { entry in
            guard let entry else { throw ImageFailure("Missing compression result") }
            return try entry.get()
        }
    }
}

@discardableResult
private func hdiutil(_ args: [String], in work: URL, capture: Bool = false,
                     diagnostic: @Sendable (String) -> Void) throws -> Data {
    let log = work.appendingPathComponent("hdiutil.log")
    try Data().write(to: log)
    let handle = try FileHandle(forWritingTo: log)
    defer { try? handle.close() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    process.arguments = args
    process.standardInput = FileHandle.nullDevice
    let output = work.appendingPathComponent("hdiutil.stdout")
    if capture { try Data().write(to: output) }
    let stdout = capture ? try FileHandle(forWritingTo: output) : handle
    defer { if capture { try? stdout.close() } }
    process.standardOutput = stdout
    process.standardError = handle
    try process.run()
    process.waitUntilExit()
    if process.terminationReason != .exit || process.terminationStatus != 0 {
        let reader = try FileHandle(forReadingFrom: log)
        defer { try? reader.close() }
        let length = try reader.seekToEnd()
        let tail = Int(min(length, 16_384))
        let text = String(decoding: try reader.exact(at: length - UInt64(tail), count: tail), as: UTF8.self)
        diagnostic("hdiutil \(args[0]) failed (\(process.terminationStatus)): \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        switch args[0] {
        case "isencrypted": throw ImageFailure("Could not read the disk image. Check that it is accessible and supported.")
        case "convert": throw ImageFailure("Could not convert the disk image. Check the input format and available disk space.")
        default: throw ImageFailure("The optimized disk image did not pass verification.")
        }
    }
    return capture ? try Data(contentsOf: output) : Data()
}

private func temporaryDirectory(inside base: URL, prefix: String) throws -> URL {
    var name = Array(base.appendingPathComponent("\(prefix).XXXXXXXX").path.utf8CString)
    guard mkdtemp(&name) != nil else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    return URL(fileURLWithPath: String(decoding: name.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self), isDirectory: true)
}

public enum DMGOptimizer {
    /// Security-scoped URLs must already be accessed by the caller for the duration of this call.
    /// Progress callbacks are synchronous and run on the calling thread.
    public static func optimize(input: URL, output: URL, mode: OptimizationMode, jobs: Int,
                                overwrite: Bool, sandboxStaging: Bool = false,
                                diagnostic: @escaping @Sendable (String) -> Void = { _ in },
                                progress: @escaping @Sendable (String) -> Void = { _ in }) throws -> OptimizationResult {
        try expect(input.isFileURL && output.isFileURL, "Input and output must be local file URLs")
        try expect(jobs >= 1 && jobs <= 32, "Jobs must be between 1 and 32")
        let input = input.standardizedFileURL
        let output = output.standardizedFileURL
        try expect(input.resolvingSymlinksInPath().path != output.resolvingSymlinksInPath().path, "Input and output must differ")
        let fm = FileManager.default
        if !overwrite, fm.fileExists(atPath: output.path) { throw ImageFailure("Output already exists") }
        var inputIsDirectory: ObjCBool = false
        try expect(fm.fileExists(atPath: input.path, isDirectory: &inputIsDirectory), "Input does not exist")
        let parent = output.deletingLastPathComponent().resolvingSymlinksInPath()
        if inputIsDirectory.boolValue {
            let source = input.resolvingSymlinksInPath().path
            try expect(parent.path != source && !parent.path.hasPrefix(source + "/"), "Output cannot be inside the input image bundle")
        }
        let inputSize = inputIsDirectory.boolValue ? 0 : Int64(try input.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let work = try temporaryDirectory(inside: fm.temporaryDirectory, prefix: "dmgopt")
        defer { try? fm.removeItem(at: work) }
        let source: URL
        if sandboxStaging {
            progress("Preparing a private copy of the source image…")
            source = work.appendingPathComponent("input", isDirectory: true).appendingPathComponent(input.lastPathComponent)
            try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: false)
            try fm.copyItem(at: input.resolvingSymlinksInPath(), to: source)
        } else { source = input }
        progress("Checking source image encryption…")
        let encryption = try hdiutil(["isencrypted", "-plist", source.path], in: work, capture: true, diagnostic: diagnostic)
        let sourceInfo = try PropertyListSerialization.propertyList(from: encryption, format: nil) as? [String: Any]
        guard let encrypted = sourceInfo?["encrypted"] as? Bool else {
            throw ImageFailure("Could not determine whether the source image is encrypted")
        }
        try expect(!encrypted, "Encrypted disk images are not supported; decrypt the source before optimizing")
        let stage = try temporaryDirectory(inside: parent, prefix: ".dmgopt")
        defer { try? fm.removeItem(at: stage) }
        let raw = work.appendingPathComponent("source.dmg")
        let stagedOutput = stage.appendingPathComponent("image.dmg")
        let target = sandboxStaging ? work.appendingPathComponent("verified.dmg") : stagedOutput
        progress("Converting source image to uncompressed UDRO…")
        try hdiutil(["convert", source.path, "-format", "UDRO", "-o", raw.path], in: work, diagnostic: diagnostic)
        try Data().write(to: target)
        var wins = try write(source: raw, destination: target, mode: mode, jobs: jobs, useFilters: true, progress: progress)
        do {
            progress("Verifying ULMO image with DiskImages…")
            try hdiutil(["verify", target.path], in: work, diagnostic: diagnostic)
        } catch {
            guard wins.keys.contains(where: { $0 != "none" }) else { throw error }
            progress("验证未通过，正在以兼容模式重试")
            wins = try write(source: raw, destination: target, mode: mode, jobs: jobs, useFilters: false, progress: progress)
            progress("Verifying ULMO image with DiskImages…")
            try hdiutil(["verify", target.path], in: work, diagnostic: diagnostic)
        }
        let bytes = Int64(try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        // link is atomic and refuses to clobber, including dangling symlinks. rename is atomic replacement.
        if sandboxStaging { try fm.copyItem(at: target, to: stagedOutput) }
        let published = stagedOutput.path.withCString { from in output.path.withCString { to in
            overwrite ? rename(from, to) : link(from, to)
        } }
        if published != 0 {
            let detail = String(cString: strerror(errno))
            throw ImageFailure("Could not publish output: \(detail)")
        }
        progress("Published verified ULMO image")
        return OptimizationResult(inputBytes: inputSize, outputBytes: bytes,
                                  chunks: wins.values.reduce(0, +), filterWins: wins)
    }

    private static func write(source: URL, destination: URL, mode: OptimizationMode, jobs: Int, useFilters: Bool,
                              progress: @Sendable (String) -> Void) throws -> [String: Int] {
        let src = try FileHandle(forReadingFrom: source)
        defer { try? src.close() }
        let dst = try FileHandle(forUpdating: destination)
        defer { try? dst.close() }
        try dst.truncate(atOffset: 0)
        var image = try UDROImage(src)
        try src.transfer(to: dst, offset: 0, length: image.fork)
        var wins: [String: Int] = [:]
        var done = 0
        var processed: UInt64 = 0
        let total = image.tables.flatMap(\.runs).reduce(UInt64(0)) { $0 + $1.length }
        try expect(total > 0, "UDRO image contains no data to compress")
        progress("Compressing UDRO sectors into ULMO…")
        for (i, table) in image.tables.enumerated() {
            var rows = Data(), buffer = Data()
            var chunkStart: UInt64 = 0
            var maxSectors: UInt32 = 0, rowCount: UInt32 = 0
            var crc = CRC32()
            var pending: [Chunk] = []

            func drain() throws {
                guard !pending.isEmpty else { return }
                let batch = pending
                let results = ChunkResults(count: batch.count)
                DispatchQueue.concurrentPerform(iterations: batch.count) { index in
                    results.set(Result { try Codec.best(batch[index].bytes, mode: mode, useFilters: useFilters) }, at: index)
                }
                for (chunk, result) in zip(batch, try results.read()) {
                    let offset = try dst.offset() - image.fork
                    let length = UInt64(result.data.count)
                    let sectors = UInt64(chunk.bytes.count) / UDROImage.sector
                    UDIFRun(kind: UDIFRun.xz, tag: 0, sector: chunk.sector, count: sectors, offset: 0, length: 0)
                        .append(to: &rows, offset: offset, length: length)
                    rowCount += 1
                    try dst.write(contentsOf: result.data)
                    maxSectors = max(maxSectors, UInt32(sectors + (length + 511) / 512 + 1))
                    wins[result.filterName, default: 0] += 1
                    processed += UInt64(chunk.bytes.count); done += 1
                    progress("Compressed \(done) chunks (\(Int(Double(processed) / Double(total) * 100))%)")
                }
                pending.removeAll(keepingCapacity: true)
            }

            func flush() throws {
                guard !buffer.isEmpty else { return }
                pending.append(Chunk(sector: chunkStart, bytes: buffer))
                buffer = Data()
                if pending.count == jobs { try drain() }
            }

            for run in table.runs {
                if run.kind == UDIFRun.raw {
                    var offset: UInt64 = 0
                    while offset < run.length {
                        if buffer.isEmpty { chunkStart = run.sector + offset / UDROImage.sector }
                        let length = Int(min(run.length - offset, UInt64(UDROImage.maxChunk - buffer.count)))
                        let bytes = try src.exact(at: run.offset + offset, count: length)
                        if table.hasCRC { crc.update(bytes) }
                        buffer.append(bytes)
                        offset += UInt64(length)
                        if buffer.count == UDROImage.maxChunk { try flush() }
                    }
                } else {
                    try flush(); try drain()
                    run.append(to: &rows); rowCount += 1
                    if run.kind == UDIFRun.zero && table.hasCRC { crc.updateZeros(run.count * UDROImage.sector) }
                }
            }
            if table.hasCRC { try expect(crc.value == table.header.be(UInt32.self, 72), "BLKX \(i): logical CRC32 mismatch") }
            var header = table.header
            header.put(UInt64(0), 24); header.put(maxSectors, 32); header.put(rowCount, 200)
            header.append(rows)
            image.entries[i]["Data"] = header
        }
        let forkEnd = try dst.offset()
        let forkLength = forkEnd - image.fork
        if image.hasForkCRC {
            image.trailer.put(try dst.checksum(offset: image.fork, length: forkLength), 88)
            try dst.seek(toOffset: forkEnd)
        }
        let oldForkEnd = image.fork + image.forkLength
        try src.transfer(to: dst, offset: oldForkEnd, length: image.plistOffset - oldForkEnd)
        let plistOffset = try dst.offset()
        image.resources["blkx"] = image.entries
        image.plist["resource-fork"] = image.resources
        let xml = try PropertyListSerialization.data(fromPropertyList: image.plist, format: .xml, options: 0)
        try dst.write(contentsOf: xml)
        try src.transfer(to: dst, offset: image.plistEnd, length: image.size - 512 - image.plistEnd)
        image.trailer.put(forkLength, 32); image.trailer.put(plistOffset, 216); image.trailer.put(UInt64(xml.count), 224)
        try dst.write(contentsOf: image.trailer)
        try dst.synchronize()
        return wins
    }
}
