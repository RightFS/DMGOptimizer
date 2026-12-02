# Mac App Store release

Open the Xcode project and choose the **DMG Optimizer** scheme. The App Store app has no CLI installer or network listener; distribute the standalone variant separately. Do not advertise the CLI as an App Store unlock.

1. Build static XZ (`ARCHS='arm64 x86_64' bash Packaging/build-xz.sh`).
2. In App Store Connect create the macOS app and a non-consumable Unlimited product. In Xcode set the target's `PRODUCT_BUNDLE_IDENTIFIER`, `DMGOPT_UNLIMITED_PRODUCT_ID`, `DEVELOPMENT_TEAM`, marketing version and unique build number. Use your App Store distribution credentials and provisioning. The identifiers in the project are placeholders until registered for your team.
3. Create a real sandbox/TestFlight build. Verify five successful operations, denial on the sixth, cancellation, repurchase/restore, and a DMG chosen outside the container. Test when Downloads is used automatically and when the user authorizes a custom folder. Repeat on the supported OS versions. The app uses private copies for operations invoking DiskImages; allow disk space for the source, raw staging and compressed output.
4. Select **Product → Archive**, then **Distribute App → App Store Connect**. Upload, select the build in App Store Connect and attach the initial in-app purchase to the app version. Prepare app screenshots, review notes and privacy disclosures (local processing, no app-operated upload). Apple decides approval.

Unsigned archive smoke test:

```sh
xcodebuild -project DMGOptimizer.xcodeproj -scheme 'DMG Optimizer' \
  -configuration Release -archivePath "$PWD/dist/DMG Optimizer.xcarchive" \
  CODE_SIGNING_ALLOWED=NO archive
```

For a signed archive, configure signing in Xcode, or supply `DEVELOPMENT_TEAM`, `PRODUCT_BUNDLE_IDENTIFIER`, `DMGOPT_UNLIMITED_PRODUCT_ID` and your approved signing/provisioning settings to `xcodebuild`. The included export options target App Store Connect; Organizer is preferred for validating and uploading the first build.

Review notes: The free quota counts successfully created disk images, not failed operations. The one-time product removes the quota. Reviewers can use an ordinary unencrypted compressed or uncompressed Mac disk image, and select Downloads or another output folder. Optimization always produces verified ULMO; encryption/password input is not supported.
