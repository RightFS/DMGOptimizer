# DMG Optimizer

A native macOS SwiftUI app and command-line tool sharing the same Swift optimization core. No Python or external `xz` executable at runtime. Existing Python and benchmark artifacts are retained for historical comparison only.

Download the macOS app or standalone CLI from [GitHub Releases](https://github.com/RightFS/DMGOptimizer/releases). The GitHub download builds are ad-hoc signed, not notarized or distributed through the Mac App Store.

## Install the CLI with Homebrew

On macOS 13 or later, install from the [RightFS Homebrew tap](https://github.com/RightFS/homebrew-tap):

```sh
brew install RightFS/tap/dmg-optimizer
dmg-optimizer input.dmg output.dmg --quick --jobs 4
```

If Homebrew requires explicit trust for the third-party formula:

```sh
brew tap RightFS/tap
brew trust RightFS/tap/dmg-optimizer
brew install RightFS/tap/dmg-optimizer
```

The tap installs the standalone CLI (Apple Silicon and Intel), not the GUI. For the GUI, use GitHub Releases.

## Build and run

Requires Xcode and a static build of XZ Utils. The first command downloads pinned upstream XZ 5.8.4 source and verifies its SHA-256 before building it. The default build targets your current architecture; set `ARCHS='arm64 x86_64'` on **both** commands for a universal build.

```sh
bash Packaging/build-xz.sh
bash Packaging/build.sh
```

Open the app bundle printed by the build. Drop an image, browse, or paste an absolute path and confirm access. Choose an output folder and filename, then select **Quick** or **Full (Adaptive)**. A pasted path is not by itself a macOS sandbox access grant.

The GUI and CLI are free to use without an account or usage limit. In the standalone app, click **Install CLI…** and choose a writable directory on your shell’s `PATH`. Existing commands are not overwritten. The CLI also runs independently on macOS build machines without the GUI.

```sh
/path/to/dmg-optimizer input.dmg output.dmg --quick --jobs 4
/path/to/dmg-optimizer input.dmg output.dmg --adaptive
```

## Format and compatibility

The optimizer uses macOS `hdiutil` to normalize supported inputs to uncompressed UDRO, then writes ULMO with runs of at most 4 MiB. It preserves decoded disk sectors, not the original container format, signing, or encryption. Quick compares plain LZMA2, ARM64 BCJ, and x86 BCJ per block and keeps the smallest result. Full searches a much wider filter and parameter matrix and can take many minutes. A replacement output is never published before native verification; use another filename or explicitly approve overwriting. If output is larger, choose whether to keep it; size reduction is not guaranteed for every input. Leave room for an uncompressed staging image and the re-encoded output.

Input coverage follows the current macOS DiskImages implementation, not a claim of support for every obsolete, corrupt, encrypted, segmented, or proprietary image. Sign and notarize the output separately for distribution. The UI and package target macOS 13; actually test both the minimum OS and all architectures before release.

## App Store release checklist

Open [DMGOptimizer.xcodeproj](<DMGOptimizer.xcodeproj/>) and select the shared **DMG Optimizer** scheme. It builds the sandboxed Mac App Store app for Archive; the separate **dmg-optimizer** scheme builds the external CLI. The store app does not bundle a CLI installer; use the standalone build for that feature. Follow the [release guide](<Packaging/AppStore-Release.md>) for signing, sandbox testing, export and submission.

```sh
swift test
bash Packaging/test-formats.sh "$(swift build --show-bin-path)/dmg-optimizer"
```

## License

The project is released under the [MIT License](<LICENSE>). The statically linked XZ components retain their [upstream notices](<Packaging/ThirdPartyNotices/>).
