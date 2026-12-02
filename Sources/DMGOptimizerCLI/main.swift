import Darwin
import DMGCore
import DMGLicense
import Foundation

private let usage = """
Usage: dmg-optimizer [optimize] INPUT.dmg OUTPUT.dmg [--quick | --adaptive] [--jobs N] [--force]
Builds a ULMO image from a macOS-readable disk image. Defaults to --quick.
"""

private func stderr(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

@MainActor
private func run() async -> Int32 {
    var args = Array(CommandLine.arguments.dropFirst())
    if args.isEmpty || args == ["--help"] || args == ["-h"] { print(usage); return 0 }
    if args.first == "optimize" { args.removeFirst() }
    var paths: [String] = []
    var mode: OptimizationMode = .quick
    var jobs = min(4, ProcessInfo.processInfo.activeProcessorCount)
    var force = false
    var endOfOptions = false
    var i = 0
    while i < args.count {
        let arg = args[i]
        if endOfOptions { paths.append(arg) }
        else {
            switch arg {
            case "--": endOfOptions = true
            case "--quick": mode = .quick
            case "--adaptive": mode = .adaptive
            case "--force": force = true
            case "--jobs":
                i += 1
                guard i < args.count, let value = Int(args[i]), (1...32).contains(value) else {
                    stderr("--jobs must be between 1 and 32.\n\(usage)"); return 2
                }
                jobs = value
            case "--help", "-h": print(usage); return 0
            default:
                guard !arg.hasPrefix("-") else { stderr("Unknown option: \(arg)\n\(usage)"); return 2 }
                paths.append(arg)
            }
        }
        i += 1
    }
    guard paths.count == 2 else { stderr(usage); return 2 }
    do {
        let id = "com.dmgoptimizer.app"
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let enclosingApp = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bundled = enclosingApp.pathExtension == "app" && Bundle(url: enclosingApp)?.bundleIdentifier == id
        try await LicenseClient.check(bundleID: id, bundleURL: bundled ? enclosingApp : nil)
    } catch {
        stderr("dmg-optimizer: \(error.localizedDescription)")
        return 3
    }
    do {
        let result = try DMGOptimizer.optimize(input: URL(fileURLWithPath: paths[0]),
            output: URL(fileURLWithPath: paths[1]), mode: mode, jobs: jobs, overwrite: force, progress: { stderr($0) })
        print("\(result.inputBytes) → \(result.outputBytes) bytes (\(result.chunks) XZ chunks)")
        return 0
    } catch {
        stderr("dmg-optimizer: \(error.localizedDescription)")
        return 1
    }
}

exit(await run())
