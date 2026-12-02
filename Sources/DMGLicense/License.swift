import AppKit
import CryptoKit
import Darwin
import Foundation
import Network

public enum LicenseError: LocalizedError {
    case notInstalled, launchFailed, timeout, denied, serviceUnavailable, invalidBundleID

    public var errorDescription: String? {
        switch self {
        case .notInstalled: return "Install DMG Optimizer.app before using the CLI."
        case .launchFailed: return "DMG Optimizer.app could not be opened."
        case .timeout: return "DMG Optimizer did not return a verified license in time."
        case .denied: return "An active DMG Optimizer purchase is required to use the CLI."
        case .serviceUnavailable: return "The DMG Optimizer license service is unavailable."
        case .invalidBundleID: return "Invalid DMG Optimizer bundle identifier."
        }
    }
}

private enum Wire {
    static let requestAAD = Data("DMGLicense/v1/request".utf8)
    static let replyAAD = Data("DMGLicense/v1/reply".utf8)
    static let challengeSize = 32
    static let requestSize = 60
    static let replySize = 61

    static func seal(_ body: Data, key: SymmetricKey, request: Bool) throws -> Data {
        try ChaChaPoly.seal(body, using: key, authenticating: request ? requestAAD : replyAAD).combined
    }

    static func open(_ data: Data, key: SymmetricKey, request: Bool) throws -> Data {
        try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data), using: key,
                            authenticating: request ? requestAAD : replyAAD)
    }

    static func id(_ value: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-.")
        guard !value.isEmpty, value != ".", value != "..", value.unicodeScalars.allSatisfy(allowed.contains) else {
            throw LicenseError.invalidBundleID
        }
        return value
    }

    static func directory(_ support: URL, _ id: String) -> URL {
        support.appendingPathComponent("DMGOptimizerLicense", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    static func recordURL(_ directory: URL) -> URL { directory.appendingPathComponent("endpoint.json") }
    static func keyURL(_ directory: URL) -> URL { directory.appendingPathComponent("key") }
    static func canonical(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    static func loadKey(_ directory: URL) throws -> SymmetricKey {
        let data = try Data(contentsOf: keyURL(directory))
        guard data.count == 32 else { throw LicenseError.serviceUnavailable }
        return SymmetricKey(data: data)
    }

    static func installKey(_ directory: URL) throws -> SymmetricKey {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        do { return try loadKey(directory) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            let key = SymmetricKey(size: .bits256)
            let data = key.withUnsafeBytes { Data($0) }
            do { try data.write(to: keyURL(directory), options: .withoutOverwriting) }
            catch let writeError as NSError where writeError.domain == NSCocoaErrorDomain && writeError.code == NSFileWriteFileExistsError {
                return try loadKey(directory)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL(directory).path)
            return key
        }
    }
}

private struct Endpoint: Codable {
    let port: UInt16
    let bundlePath: String
    let pid: Int32
    let instance: UUID
}

private let networkQueue = DispatchQueue(label: "DMGLicense.Loopback")

@MainActor public final class LicenseServer {
    private let bundleID: String
    private var listener: NWListener?
    private var endpoint: Endpoint?
    private var record: URL?

    public init(bundleID: String) { self.bundleID = bundleID }

    /// The callback should return the GUI's current, verified StoreKit entitlement (not trial state).
    public func start(isEntitled: @escaping @MainActor () async -> Bool) async throws {
        if listener != nil { return }
        let id = try Wire.id(bundleID)
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let directory = Wire.directory(support, id)
        let key = try Wire.installKey(directory)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let service = try NWListener(using: params)
        listener = service
        service.newConnectionHandler = { connection in
            // Apply a deadline even when a client connects without sending a request.
            connection.start(queue: networkQueue)
            networkQueue.asyncAfter(deadline: .now() + 5) { connection.cancel() }
            connection.receive(minimumIncompleteLength: Wire.requestSize, maximumLength: Wire.requestSize) { data, _, _, _ in
                guard let data, data.count == Wire.requestSize,
                      let challenge = try? Wire.open(data, key: key, request: true),
                      challenge.count == Wire.challengeSize else { connection.cancel(); return }
                Task { @MainActor in
                    let allowed = await isEntitled()
                    guard let reply = try? Wire.seal(challenge + Data([allowed ? 1 : 0]), key: key, request: false) else {
                        connection.cancel(); return
                    }
                    connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        service.start(queue: networkQueue)
        do {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            while clock.now < deadline {
                guard listener === service else { throw LicenseError.serviceUnavailable }
                switch service.state {
                case .failed(let error): throw error
                case .cancelled: throw LicenseError.serviceUnavailable
                case .ready:
                    if let port = service.port {
                        let value = Endpoint(port: port.rawValue, bundlePath: Wire.canonical(Bundle.main.bundleURL),
                                             pid: ProcessInfo.processInfo.processIdentifier, instance: UUID())
                        let url = Wire.recordURL(directory)
                        try JSONEncoder().encode(value).write(to: url, options: .atomic)
                        endpoint = value; record = url
                        return
                    }
                default: break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw LicenseError.timeout
        } catch {
            if listener === service { stop() }
            throw error
        }
    }

    public func stop() {
        listener?.cancel(); listener = nil
        if let record, let endpoint,
           let bytes = try? Data(contentsOf: record),
           let current = try? JSONDecoder().decode(Endpoint.self, from: bytes),
           current.instance == endpoint.instance {
            try? FileManager.default.removeItem(at: record)
        }
        record = nil; endpoint = nil
    }

    deinit { listener?.cancel() }
}

@MainActor private final class Exchange {
    var result: Data?
    var done = false
}

@MainActor public enum LicenseClient {
    /// Checks live entitlement. Optional bundleURL pins a specific installation instead of the Launch Services default.
    public static func check(bundleID: String, bundleURL: URL? = nil, timeout: TimeInterval = 15) async throws {
        let id = try Wire.id(bundleID)
        let workspace = NSWorkspace.shared
        guard timeout.isFinite, timeout > 0 else { throw LicenseError.timeout }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(min(timeout, 120))
        guard let url = bundleURL ?? workspace.urlForApplication(withBundleIdentifier: id),
              url.isFileURL, Bundle(url: url)?.bundleIdentifier == id else { throw LicenseError.notInstalled }
        let path = Wire.canonical(url)
        func running() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
                !$0.isTerminated && $0.bundleURL.map(Wire.canonical) == path
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let supports = [home.appendingPathComponent("Library/Containers/\(id)/Data/Library/Application Support"),
                        home.appendingPathComponent("Library/Application Support")]
        let directories = supports.map { Wire.directory($0, id) }
        var launched = false
        let launch = Exchange()
        while clock.now < deadline {
            let applications = running()
            if applications.isEmpty, !launched {
                launched = true
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                // Prevent Launch Services from reusing a running copy at a different URL.
                configuration.createsNewApplicationInstance = true
                workspace.openApplication(at: url, configuration: configuration) { app, error in
                    let failed = app == nil || error != nil
                    Task { @MainActor in
                        launch.result = Data([failed ? 0 : 1]); launch.done = true
                    }
                }
            }
            if applications.isEmpty && launch.done && launch.result == Data([0]) { throw LicenseError.launchFailed }
            for directory in directories {
                guard let data = try? Data(contentsOf: Wire.recordURL(directory)),
                      let endpoint = try? JSONDecoder().decode(Endpoint.self, from: data),
                      endpoint.bundlePath == path, endpoint.port != 0,
                      applications.contains(where: { $0.processIdentifier == endpoint.pid }),
                      let key = try? Wire.loadKey(directory) else { continue }
                let challenge = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                let request = try Wire.seal(challenge, key: key, request: true)
                guard let response = try await exchange(request, port: endpoint.port, deadline: deadline),
                      let reply = try? Wire.open(response, key: key, request: false),
                      reply.count == Wire.challengeSize + 1, reply.prefix(Wire.challengeSize) == challenge,
                      applications.contains(where: { !$0.isTerminated && $0.processIdentifier == endpoint.pid }) else { continue }
                if reply.last == 1 { return }
                if reply.last == 0 { throw LicenseError.denied }
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw LicenseError.timeout
    }

    private static func exchange(_ request: Data, port: UInt16, deadline: ContinuousClock.Instant) async throws -> Data? {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return nil }
        let connection = NWConnection(host: .ipv4(.loopback), port: endpointPort, using: .tcp)
        let exchange = Exchange()
        defer { connection.cancel() }
        connection.start(queue: networkQueue)
        connection.send(content: request, completion: .contentProcessed { error in
            if error != nil { Task { @MainActor in exchange.done = true }; return }
            connection.receive(minimumIncompleteLength: Wire.replySize, maximumLength: Wire.replySize) { data, _, _, _ in
                Task { @MainActor in exchange.result = data; exchange.done = true }
            }
        })
        let clock = ContinuousClock()
        let end = min(deadline, clock.now + .seconds(5))
        while !exchange.done && clock.now < end { try await Task.sleep(for: .milliseconds(25)) }
        return exchange.result
    }
}
