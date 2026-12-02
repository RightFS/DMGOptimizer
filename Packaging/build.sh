#!/usr/bin/env bash
# Local build; pass SIGN_IDENTITY and SIGN_ENTITLEMENTS explicitly for signed builds.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
configuration=${CONFIGURATION:-release}
arch_args=()
if [[ -n ${ARCHS:-} ]]; then
    for arch in $ARCHS; do arch_args+=(--arch "$arch"); done
fi
if [[ ${#arch_args[@]} -gt 0 ]]; then
    swift build -c "$configuration" "${arch_args[@]}"
    bin=$(swift build -c "$configuration" "${arch_args[@]}" --show-bin-path)
else
    swift build -c "$configuration"
    bin=$(swift build -c "$configuration" --show-bin-path)
fi
mkdir -p dist
work=$(mktemp -d "$(pwd -P)/dist/.package.XXXXXXXX")
app="$work/DMG Optimizer.app"
mkdir -p "$app/Contents/MacOS"
cp Packaging/Info.plist "$app/Contents/Info.plist"
install -m 755 "$bin/DMGOptimizerApp" "$app/Contents/MacOS/DMGOptimizerApp"
# The installed tool launches outside the app sandbox and checks the GUI license.
install -m 755 "$bin/dmg-optimizer" "$app/Contents/MacOS/dmg-optimizer"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app/Contents/MacOS/dmg-optimizer"
install -m 755 "$app/Contents/MacOS/dmg-optimizer" "$work/dmg-optimizer"
if [[ -n ${SIGN_ENTITLEMENTS:-} ]]; then
    codesign --force --sign "${SIGN_IDENTITY:--}" --entitlements "$SIGN_ENTITLEMENTS" "$app"
else
    codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
fi
codesign --verify --strict "$app"
printf 'App: %s\nCLI: %s\n' "$app" "$work/dmg-optimizer"
