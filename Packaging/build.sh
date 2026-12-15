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
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Packaging/Info.plist "$app/Contents/Info.plist"
cp LICENSE "$app/Contents/Resources/LICENSE"
cp -R Packaging/ThirdPartyNotices "$app/Contents/Resources/"
install -m 755 "$bin/DMGOptimizerApp" "$app/Contents/MacOS/DMGOptimizerApp"
# The installed tool runs independently of the GUI.
install -m 755 "$bin/dmg-optimizer" "$app/Contents/MacOS/dmg-optimizer"
if [[ $configuration == release ]]; then
    private_symbols=${DMGOPT_PRIVATE_SYMBOLS_DIR:-$HOME/Library/Application Support/DMG Optimizer/PrivateSymbols}
    mkdir -p "$private_symbols"
    private_symbols=$(cd "$private_symbols" && pwd -P)
    case "$private_symbols/" in "$(pwd -P)/dist/"*) echo 'Private symbols must stay outside dist.' >&2; exit 1;; esac
    symbols=$(umask 077; mktemp -d "$private_symbols/build.XXXXXXXX")
    for name in DMGOptimizerApp dmg-optimizer; do
        xcrun dsymutil "$bin/$name" -o "$symbols/$name.dSYM"
        xcrun strip -u -r "$app/Contents/MacOS/$name"
    done
    printf 'Private dSYMs: %s\n' "$symbols"
fi
codesign --force --sign "${SIGN_IDENTITY:--}" "$app/Contents/MacOS/dmg-optimizer"
install -m 755 "$app/Contents/MacOS/dmg-optimizer" "$work/dmg-optimizer"
if [[ -n ${SIGN_ENTITLEMENTS:-} ]]; then
    codesign --force --sign "${SIGN_IDENTITY:--}" --entitlements "$SIGN_ENTITLEMENTS" "$app"
else
    codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
fi
codesign --verify --strict "$app"
printf 'App: %s\nCLI: %s\n' "$app" "$work/dmg-optimizer"
