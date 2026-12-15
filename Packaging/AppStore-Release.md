# Mac App Store release

Open the Xcode project and choose the **DMG Optimizer** scheme. The App Store app is free and does not bundle a CLI installer. The CLI is available separately and does not require the GUI.

1. Build static XZ (`ARCHS='arm64 x86_64' bash Packaging/build-xz.sh`).
2. In App Store Connect, create the macOS app and set its price to Free. In Xcode set `PRODUCT_BUNDLE_IDENTIFIER`, `DEVELOPMENT_TEAM`, the marketing version and a unique build number. Use your App Store distribution credentials and provisioning.
3. Test a sandbox-signed build with a DMG chosen outside the container. Test both automatic Downloads output and a user-selected folder. Repeat on supported macOS versions. The app uses private copies for DiskImages operations; allow space for the source, raw staging and compressed output.
4. Select **Product → Archive**, then **Distribute App → App Store Connect**. Upload and select the build in App Store Connect. Prepare screenshots, review notes and privacy disclosures (local processing, no app-operated upload).

Unsigned archive smoke test:

```sh
xcodebuild -project DMGOptimizer.xcodeproj -scheme 'DMG Optimizer' \
  -configuration Release -archivePath "$PWD/dist/DMG Optimizer.xcarchive" \
  CODE_SIGNING_ALLOWED=NO archive
```

For a signed archive, configure signing in Xcode or pass the bundle identifier, team and approved signing settings to `xcodebuild`. The included export options target App Store Connect; Organizer is preferred for the first upload.

Reviewers can use an ordinary unencrypted Mac disk image and save it to Downloads or another chosen folder. Optimization always produces verified ULMO; encrypted inputs are not supported.
