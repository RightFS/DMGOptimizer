import AppKit
import DMGCore
#if !APP_STORE
import DMGLicense
#endif
import SwiftUI
import UniformTypeIdentifiers

@main
struct DMGOptimizerApplication: App {
    var body: some Scene {
        Window("DMG Optimizer", id: "optimizer") { OptimizerView() }
            .windowResizability(.contentSize)
    }
}

@MainActor
private struct OptimizerView: View {
    @StateObject private var purchase = PurchaseManager()
    @State private var input: URL?
    @State private var inputText = ""
    @State private var outputFolder: URL?
    @State private var outputName = "Optimized.dmg"
    @State private var adaptive = false
    @State private var working = false
    @State private var dropping = false
    @State private var message = ""
    @State private var finished: URL?
    @State private var replacement: URL?
    @State private var confirmReplace = false
    @State private var showPurchase = false
    #if !APP_STORE
    @State private var installAfterPurchase = false
    @State private var licenseServer: LicenseServer?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("DMG Optimizer").font(.largeTitle.bold())
                Text("Build a smaller disk image without changing its contents.")
                    .foregroundStyle(.secondary)
            }
            dropArea
            HStack {
                TextField("Paste an absolute DMG path", text: $inputText).onSubmit { applyPath() }
                    .accessibilityLabel("Input disk image path")
                Button("Use Path") { applyPath() }.disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Browse…") { pickInput() }
            }.disabled(working)
            GroupBox("Output") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(outputFolder?.path ?? "Automatic: next to input, or Downloads").lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if outputFolder != nil { Button("Use Automatic") { outputFolder = nil; message = "" } }
                        Button("Choose Folder…") { pickFolder() }
                    }
                    TextField("Filename", text: $outputName).accessibilityLabel("Output filename")
                }.padding(6)
            }.disabled(working)
            Picker("Optimization", selection: $adaptive) {
                Text("Quick").tag(false)
                Text("Full (Adaptive)").tag(true)
            }.pickerStyle(.segmented).disabled(working)
            Text(adaptive ? "Tests more XZ filter and compression settings per block. Can take much longer." :
                "Compares plain LZMA2 and ARM64 BCJ per block for faster optimization.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                if working { ProgressView().controlSize(.small) }
                Text(message.isEmpty ? trialStatus : message).font(.callout)
                    .foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                if let finished { Button("Reveal Output") { NSWorkspace.shared.activateFileViewerSelecting([finished]) } }
            }.frame(minHeight: 35)
            HStack {
                if !purchase.isEntitled { Button("Unlock Unlimited…") { showPurchase = true } }
                #if !APP_STORE
                Button("Install CLI…") { requestCLIInstall() }.disabled(purchase.isLoadingEntitlement)
                #endif
                Spacer()
                Button("Optimize") { prepare() }.buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(working || purchase.isLoadingEntitlement)
            }
        }.padding(24).frame(width: 630)
            .sheet(isPresented: $showPurchase) { purchaseView }
            #if !APP_STORE
            .task { await startLicenseServer() }
            .onChange(of: showPurchase) { shown in
                guard !shown, installAfterPurchase else { return }
                installAfterPurchase = false
                if purchase.isEntitled { installCLI() }
            }
            #endif
            .alert("Replace existing file?", isPresented: $confirmReplace, presenting: replacement) { out in
                Button("Replace", role: .destructive) { start(out, overwrite: true) }
                Button("Cancel", role: .cancel) {}
            } message: { out in Text(out.lastPathComponent) }
    }

    private var trialStatus: String {
        if purchase.isLoadingEntitlement { return "Checking purchases…" }
        if purchase.isEntitled { return "Unlimited optimizations unlocked" }
        return "\(purchase.remainingFreeOptimizations) of 5 free optimizations left on this Mac"
    }

    private var dropArea: some View {
        VStack(spacing: 8) {
            Image(systemName: "externaldrive.badge.plus").font(.system(size: 30))
            Text(input?.lastPathComponent ?? "Drop a disk image here").font(.headline).lineLimit(1)
            if let input { Text(input.path).font(.caption).lineLimit(1).truncationMode(.middle) }
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 114)
            .background(dropping ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [6, 4])) }
            .dropDestination(for: URL.self) { items, _ in
                guard !working, let url = items.first, url.isFileURL else { return false }
                selectInput(url)
                return true
            } isTargeted: { dropping = $0 && !working }
    }

    private var purchaseView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Unlock Unlimited").font(.title2.bold())
            #if APP_STORE
            Text("One purchase removes the five-optimization trial limit.")
            #else
            Text(installAfterPurchase ? "Installing the command-line tool requires the one-time Unlimited purchase." :
                 "One purchase removes the five-optimization trial limit and unlocks the command-line tool.")
            #endif
            Text(trialStatus).font(.callout).foregroundStyle(.secondary)
            if let status = purchase.statusMessage, !status.isEmpty { Text(status).font(.callout) }
            HStack {
                Button("Close") { showPurchase = false }.keyboardShortcut(.cancelAction)
                Button("Restore Purchases") { Task { await purchase.restorePurchases(); if purchase.isEntitled { showPurchase = false } } }
                    .disabled(purchase.isPurchasing || purchase.isRestoring)
                Spacer()
                Button(purchase.product.map { "Buy · \($0.displayPrice)" } ?? "Buy") {
                    Task { await purchase.purchase(); if purchase.isEntitled { showPurchase = false } }
                }.buttonStyle(.borderedProminent)
                    .disabled(purchase.isPurchasing || purchase.isRestoring || purchase.isEntitled)
            }
        }.padding(24).frame(width: 470)
    }

    #if !APP_STORE
    private func startLicenseServer() async {
        guard licenseServer == nil, let id = Bundle.main.bundleIdentifier else { return }
        let server = LicenseServer(bundleID: id)
        licenseServer = server
        do {
            try await server.start { [purchase] in
                await purchase.hasVerifiedUnlimitedPurchase()
            }
        } catch {
            server.stop()
            licenseServer = nil
            message = "CLI authorization service could not start: \(error.localizedDescription)"
        }
    }

    private func requestCLIInstall() {
        if purchase.isEntitled { installCLI() }
        else { installAfterPurchase = true; showPurchase = true }
    }

    private func installCLI() {
        guard purchase.isEntitled else { return }
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "dmg-optimizer") else {
            message = "This app bundle does not include the command-line tool."
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Install dmg-optimizer"
        panel.message = "Choose a writable directory on your shell’s PATH, such as ~/.local/bin or /usr/local/bin."
        panel.prompt = "Install Here"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        let home = FileManager.default.homeDirectoryForCurrentUser
        let localBin = home.appendingPathComponent(".local/bin")
        panel.directoryURL = FileManager.default.fileExists(atPath: localBin.path) ? localBin : home
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let destination = folder.appendingPathComponent("dmg-optimizer")
        do {
            // Never overwrite an existing command, including a symlink.
            try FileManager.default.copyItem(at: executable, to: destination)
            message = "Installed at \(destination.path). If your shell does not find it, add this directory to PATH."
        } catch { message = "CLI installation failed: \(error.localizedDescription)" }
    }

    #endif

    private func selectInput(_ url: URL) {
        input = url
        inputText = url.path
        outputName = url.deletingPathExtension().lastPathComponent + "-optimized.dmg"
        finished = nil
        message = ""
    }

    private func applyPath() {
        let path = (inputText.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { message = "Enter an absolute file path."; return }
        // A pasted path is not a sandbox grant. Ask for the file via the system picker.
        pickInput(suggestion: URL(fileURLWithPath: path))
    }

    private func pickInput(suggestion: URL? = nil) {
        let panel = NSOpenPanel()
        panel.title = suggestion == nil ? "Choose a disk image" : "Confirm access to this disk image"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if let suggestion {
            panel.directoryURL = suggestion.deletingLastPathComponent()
            panel.nameFieldStringValue = suggestion.lastPathComponent
        }
        if panel.runModal() == .OK, let url = panel.url { selectInput(url) }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose an output folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = outputFolder ?? input?.deletingLastPathComponent()
        if panel.runModal() == .OK { outputFolder = panel.url; message = "" }
    }

    private func prepare() {
        guard purchase.canOptimize else { showPurchase = true; return }
        guard let input else { message = "Choose an input image first."; return }
        guard inputText == input.path else { message = "Confirm the pasted path with Use Path first."; return }
        var name = outputName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            message = "Enter a filename, not a path."; return
        }
        if !name.lowercased().hasSuffix(".dmg") { name += ".dmg" }
        let folder: URL
        if let outputFolder {
            folder = outputFolder
        } else {
            let sibling = input.deletingLastPathComponent()
            if canCreateOutput(in: sibling) {
                folder = sibling
            } else if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first,
                      canCreateOutput(in: downloads) {
                folder = downloads
            } else {
                message = "Cannot write next to the input or in Downloads. Choose an output folder."
                return
            }
        }
        let out = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: out.path) {
            replacement = out; confirmReplace = true
        } else { start(out, overwrite: false) }
    }

    private func canCreateOutput(in folder: URL) -> Bool {
        // Test the operation used by the optimizer, including sandbox and ACL checks.
        let probe = folder.appendingPathComponent(".dmgopt-probe-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return false }
        try? FileManager.default.removeItem(at: probe)
        return true
    }

    private func start(_ out: URL, overwrite: Bool) {
        guard !working, purchase.canOptimize, let input else { return }
        let folder = outputFolder ?? out.deletingLastPathComponent()
        let mode: OptimizationMode = adaptive ? .adaptive : .quick
        let jobs = min(4, ProcessInfo.processInfo.activeProcessorCount)
        working = true; finished = nil; message = "Preparing image…"
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let inputAccess = input.startAccessingSecurityScopedResource()
                    let folderAccess = folder.startAccessingSecurityScopedResource()
                    defer {
                        if inputAccess { input.stopAccessingSecurityScopedResource() }
                        if folderAccess { folder.stopAccessingSecurityScopedResource() }
                    }
                    #if APP_STORE
                    let sandboxStaging = true
                    #else
                    let sandboxStaging = false
                    #endif
                    return try DMGOptimizer.optimize(input: input, output: out, mode: mode,
                        jobs: jobs, overwrite: overwrite, sandboxStaging: sandboxStaging) { status in
                            Task { @MainActor in if working { message = status } }
                        }
                }.value
                purchase.recordSuccessfulOptimization()
                finished = out
                message = "\(ByteCountFormatter.string(fromByteCount: result.inputBytes, countStyle: .file)) → \(ByteCountFormatter.string(fromByteCount: result.outputBytes, countStyle: .file)) · \(trialStatus)"
            } catch { message = error.localizedDescription }
            working = false
        }
    }
}
