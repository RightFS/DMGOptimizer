import Foundation
import XCTest
@testable import DMGCore

final class NativeTests: XCTestCase {
    func testPrivateStagingRoundTrip() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try Data("App Store staging fixture".utf8).write(to: source.appendingPathComponent("fixture"))
        func native(_ args: [String]) throws {
            let job = Process()
            job.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            job.arguments = args
            try job.run()
            job.waitUntilExit()
            guard job.terminationStatus == 0 else { throw NSError(domain: "hdiutil", code: Int(job.terminationStatus)) }
        }
        let input = root.appendingPathComponent("input.dmg")
        let output = root.appendingPathComponent("output.dmg")
        try native(["create", "-quiet", "-format", "UDZO", "-srcfolder", source.path, input.path])
        let result = try DMGOptimizer.optimize(input: input, output: output, mode: .quick,
                                               jobs: 1, overwrite: false, sandboxStaging: true)
        XCTAssertGreaterThan(result.chunks, 0)
        try native(["verify", "-quiet", output.path])
    }

    func testMissingInputDoesNotPublish() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("missing.dmg")
        let output = root.appendingPathComponent("output.dmg")
        XCTAssertThrowsError(try DMGOptimizer.optimize(input: input, output: output, mode: .quick,
                                                       jobs: 1, overwrite: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }
}
