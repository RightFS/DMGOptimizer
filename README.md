# DMG Optimizer

A native macOS SwiftUI app and command-line tool sharing the same Swift optimization core. No Python or external `xz` executable at runtime. Existing Python and benchmark artifacts are retained for historical comparison only.

## Build and run

Requires Xcode and a static build of XZ Utils. The first command downloads pinned upstream XZ 5.8.4 source and verifies its SHA-256 before building it. The default build targets your current architecture; set `ARCHS='arm64 x86_64'` on **both** commands for a universal build.

```sh
bash Packaging/build-xz.sh
bash Packaging/build.sh
```

Open the app bundle printed by the build. Drop an image, browse, or paste an absolute path and confirm access. Choose an output folder and filename, then select **Quick** or **Full (Adaptive)**. A pasted path is not by itself a macOS sandbox access grant. Successful GUI operations count toward five free uses; failed jobs do not. StoreKit 2 verifies the non-consumable unlimited purchase and supports restoring it. The free-use counter is local to the app installation/user data, not a tamper-proof or cross-device quota.

After purchasing or restoring Unlimited, click **Install CLI…** and choose a writable directory already on your shell’s `PATH` (or add the selected directory to `PATH` yourself). Existing commands are not overwritten. Each optimization invocation checks the GUI’s current verified StoreKit entitlement before reading the input or creating an output. If the GUI is not running, the CLI opens it automatically; if it is missing, denies access, or cannot be reached, the CLI exits with status 3. `--help` does not require authorization. Older prototype CLI builds should not be distributed.

The local connection is restricted to loopback, uses authenticated ChaCha20-Poly1305 encryption with a per-install secret, and binds each reply to a fresh random challenge. No disk image paths are sent. This prevents casual interception and replay but is not protection against a malicious process running under the same account or a modified binary.

```sh
/path/to/dmg-optimizer input.dmg output.dmg --quick --jobs 4
/path/to/dmg-optimizer input.dmg output.dmg --adaptive
```

## Format and compatibility

The optimizer uses macOS `hdiutil` to normalize supported inputs to uncompressed UDRO, then writes ULMO with runs of at most 4 MiB. It preserves decoded disk sectors, not the original container format, signing, or encryption. Quick tries plain LZMA2 and ARM64 BCJ. Full searches a much wider filter and parameter matrix and can take many minutes. A replacement output is never published before native verification; use another filename or explicitly approve overwriting. If output is larger, choose whether to keep it; size reduction is not guaranteed for every input. Leave room for an uncompressed staging image and the re-encoded output.

Input coverage follows the current macOS DiskImages implementation, not a claim of support for every obsolete, corrupt, encrypted, segmented, or proprietary image. Sign and notarize the output separately for distribution. The UI and package target macOS 13; actually test both the minimum OS and all architectures before release.

## App Store release checklist

A `.xcodeproj` is not mandatory: App Store Connect accepts a properly signed Mac App Store installer package (`.pkg`), which can be built with command-line tools and uploaded with Transporter. Opening the Swift package in Xcode is useful for development, but does not create a macOS App archive scheme for Organizer. The current build script makes a local `.app`, not a submission-ready package. A dedicated macOS App target and shared Archive scheme would make signing, StoreKit testing and distribution easier.

- Set your own app bundle ID and matching StoreKit product ID in [Info.plist](<Packaging/Info.plist>). Register the app and create a **non-consumable** unlimited product in App Store Connect. Configure agreements, tax, banking, pricing and localization.
- Use your App Store signing identity and provisioning profile, then test sandbox purchase, restore, the sixth attempt, revocation, and file handling in a sandbox-signed build. The local ad-hoc build is not a StoreKit end-to-end test or App Store submission.
- Verify that the sandbox permits the `hdiutil` normalization and verification pipeline on the supported macOS releases. If it does not, the build is not App Store ready. [App Store entitlements](<Packaging/AppStore.entitlements>) are provided separately from the default local build.

```sh
swift test
bash Packaging/test-formats.sh "$(swift build --show-bin-path)/dmg-optimizer"
```
