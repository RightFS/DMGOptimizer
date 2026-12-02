// swift-tools-version: 5.9
import Foundation
import PackageDescription

let environment = ProcessInfo.processInfo.environment
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let localXZ = packageRoot.appendingPathComponent("Vendor/xz").path
let xz = environment["DMGOPT_XZ_PREFIX"] ?? ([localXZ, "/opt/homebrew/opt/xz", "/usr/local/opt/xz"].first {
    FileManager.default.fileExists(atPath: $0 + "/lib/liblzma.a")
} ?? localXZ)

let package = Package(
    name: "DMGOptimizer",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "DMGCore", targets: ["DMGCore"]),
        .executable(name: "dmg-optimizer", targets: ["DMGOptimizerCLI"]),
        .executable(name: "DMGOptimizerApp", targets: ["DMGOptimizerApp"]),
    ],
    targets: [
        .target(name: "CXZBridge", cSettings: [.unsafeFlags(["-I", xz + "/include"])],
                linkerSettings: [.unsafeFlags([xz + "/lib/liblzma.a"])]),
        .target(name: "DMGCore", dependencies: ["CXZBridge"]),
        .target(name: "DMGLicense"),
        .executableTarget(name: "DMGOptimizerCLI", dependencies: ["DMGCore", "DMGLicense"]),
        .executableTarget(name: "DMGOptimizerApp", dependencies: ["DMGCore", "DMGLicense"]),
        .testTarget(name: "NativeTests", dependencies: ["DMGCore"]),
    ]
)
