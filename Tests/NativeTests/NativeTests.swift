import Foundation
import XCTest
@testable import DMGCore

final class NativeTests: XCTestCase {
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
