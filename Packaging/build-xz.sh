#!/usr/bin/env bash
# Build pinned static liblzma for one or both macOS architectures.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
version=5.8.4
checksum=0014c7886930454fe8bd4228665b51af55eeae560ea135c9c4cd33f55b2591d9
root=$(pwd -P)
prefix=${DMGOPT_XZ_PREFIX:-$root/Vendor/xz}
work=$(mktemp -d /tmp/dmgopt-xz.XXXXXXXX)
printf 'XZ build files: %s\n' "$work"
if [[ -n ${XZ_TARBALL:-} ]]; then
    cp "$XZ_TARBALL" "$work/xz.tar.gz"
else
    /usr/bin/curl -fL --retry 2 "https://github.com/tukaani-project/xz/releases/download/v$version/xz-$version.tar.gz" -o "$work/xz.tar.gz"
fi
printf '%s  %s\n' "$checksum" "$work/xz.tar.gz" | shasum -a 256 -c -
tar -xf "$work/xz.tar.gz" -C "$work"
source_dir=$work/xz-$version
sdk=$(xcrun --sdk macosx --show-sdk-path)
cc=$(xcrun --find clang)
archives=()
for arch in ${ARCHS:-$(uname -m)}; do
    case $arch in arm64) host=aarch64-apple-darwin;; x86_64) host=x86_64-apple-darwin;; *) exit 2;; esac
    mkdir "$work/build-$arch"
    (
        cd "$work/build-$arch"
        export MACOSX_DEPLOYMENT_TARGET=13.0
        CC="$cc" CFLAGS="-arch $arch -isysroot $sdk -O2" LDFLAGS="-arch $arch -isysroot $sdk" \
            "$source_dir/configure" --host="$host" --prefix="$work/install-$arch" \
            --enable-static --disable-shared --disable-nls --disable-doc --disable-xz \
            --disable-xzdec --disable-lzmadec --disable-lzmainfo --disable-scripts
        make -j "$(sysctl -n hw.logicalcpu)"
        make install
    )
    archives+=("$work/install-$arch/lib/liblzma.a")
    install_root="$work/install-$arch"
done
mkdir -p "$prefix/include" "$prefix/lib" "$prefix/licenses"
cp -R "$install_root/include/." "$prefix/include/"
if [[ ${#archives[@]} -eq 1 ]]; then cp "${archives[0]}" "$prefix/lib/liblzma.a";
else xcrun lipo -create "${archives[@]}" -output "$prefix/lib/liblzma.a"; fi
cp "$source_dir/COPYING" "$prefix/licenses/XZ-COPYING"
if [[ -d $source_dir/COPYING.0BSD ]]; then :; elif [[ -f $source_dir/COPYING.0BSD ]]; then
    cp "$source_dir/COPYING.0BSD" "$prefix/licenses/XZ-COPYING.0BSD"
fi
printf 'Static XZ prefix: %s\n' "$prefix"
