#!/usr/bin/env bash
# Builds the slim FFmpeg (and the dav1d it decodes AV1 with) that macOS
# libmpv links, for arm64 and x86_64, macOS 12 and later.
#
#   ffmpeg.sh <output folder>
#
# Leaves <output folder>/<arch>/{lib,include,lib/pkgconfig} for each
# architecture: static libraries only. The same decoders as the Linux and
# Windows builds (../ffmpeg.sh), VideoToolbox for hardware decoding, and
# macOS' own TLS (Secure Transport), so certificates come from the system's
# keychain. LGPL.
set -euo pipefail

mkdir -p "$1"
out=$(cd "$1" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../sources.env
source "$here/../sources.env"
# shellcheck source=../ffmpeg.sh
source "$here/../ffmpeg.sh"
min_macos=12.0
jobs=$(sysctl -n hw.ncpu)

src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$FFMPEG_REF" https://github.com/FFmpeg/FFmpeg.git "$src/ffmpeg"
git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$DAV1D_REF" https://github.com/videolan/dav1d.git "$src/dav1d"
# macOS' own bash is 3.2, which has no mapfile.
common=()
while read -r option; do common+=("$option"); done < <(ffmpeg_common_options "$src/ffmpeg/configure" | tr ' ' '\n')
hwaccels=()
for codec in h264 hevc vp9 av1 mpeg2 mpeg4 prores; do
  hwaccels+=("${codec}_videotoolbox")
done
enable_hw=()
while read -r option; do enable_hw+=("$option"); done < <(ffmpeg_enable hwaccel "$src/ffmpeg/configure" "${hwaccels[@]}")

for arch in arm64 x86_64; do
  prefix=$out/$arch
  rm -rf "$prefix"
  mkdir -p "$prefix"
  flags="-arch $arch -mmacosx-version-min=$min_macos -O2"
  case $arch in
    arm64) cpu=aarch64 ;;
    x86_64) cpu=x86_64 ;;
  esac

  cross=$src/cross-$arch.txt
  cat > "$cross" <<EOF
[binaries]
c = ['clang', '-arch', '$arch']
cpp = ['clang++', '-arch', '$arch']
ar = 'ar'
strip = 'strip'

[built-in options]
c_args = ['-mmacosx-version-min=$min_macos']
c_link_args = ['-mmacosx-version-min=$min_macos']

[host_machine]
system = 'darwin'
cpu_family = '$cpu'
cpu = '$arch'
endian = 'little'
EOF
  rm -rf "$src/dav1d/build"
  meson setup "$src/dav1d/build" "$src/dav1d" --cross-file="$cross" --prefix="$prefix" --libdir=lib \
    --buildtype=release --default-library=static -Denable_tools=false -Denable_tests=false
  ninja -C "$src/dav1d/build" -j"$jobs" install

  rm -rf "$src/ffmpeg/build"
  mkdir -p "$src/ffmpeg/build"
  (cd "$src/ffmpeg/build" && PKG_CONFIG_LIBDIR=$prefix/lib/pkgconfig ../configure --prefix="$prefix" \
    --pkg-config-flags=--static --enable-cross-compile --target-os=darwin --arch="$cpu" \
    --cc=clang --cxx=clang++ --extra-cflags="$flags" --extra-ldflags="$flags" \
    "${common[@]}" --enable-pthreads --enable-securetransport --enable-zlib --enable-iconv \
    --enable-videotoolbox "${enable_hw[@]}")
  make -C "$src/ffmpeg/build" -j"$jobs"
  make -C "$src/ffmpeg/build" install
  lipo -info "$prefix/lib/libavcodec.a"
done

mkdir -p "$out/licenses"
cp "$src/ffmpeg/COPYING.LGPLv3" "$out/licenses/ffmpeg-COPYING.LGPLv3"
cp "$src/dav1d/COPYING" "$out/licenses/dav1d-COPYING"
{
  echo "ffmpeg $(git -C "$src/ffmpeg" describe --tags --always) $(git -C "$src/ffmpeg" rev-parse HEAD)"
  echo "dav1d $(git -C "$src/dav1d" describe --tags --always) $(git -C "$src/dav1d" rev-parse HEAD)"
} > "$out/versions.txt"
cat "$out/versions.txt"
