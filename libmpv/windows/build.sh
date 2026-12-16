#!/usr/bin/env bash
# Builds the libmpv-2.dll Lumtub ships in its Windows packages.
#
#   build.sh <x86_64|aarch64> <output folder> [v3]
#
# Cross-compiles on Linux x86_64 with llvm-mingw (see common.sh). Source
# versions come from the environment (see sources.env); MPV_REF picks the
# mpv commit.
#
# FFmpeg, dav1d, libass and its font libraries, libplacebo, Little CMS,
# libcurl and LuaJIT are linked into the DLL statically, as is the C++
# runtime, so it needs nothing beside it but Windows' own DLLs. The DLL
# exports mpv's API only.
#
# The Flutter app draws through the OpenGL render API on ANGLE: hardware
# decoding reaches ANGLE without a copy (d3d11va and dxva2 through EGL),
# and gpu-next renders with libplacebo's OpenGL back end. egl-angle-win32
# (mpv's own ANGLE window) stays because it brings the D3D11 helpers the
# d3d11vpp filter needs. The NSH shell draws with vo gpu-next on D3D11
# into a DirectComposition visual (d3d11-output-mode=composition), so the
# D3D11 renderer of mpv and libplacebo is in, with its shader compilers
# (shaderc, SPIRV-Cross); Vulkan is left out.
#
# The static dependencies come from deps.sh (cached in CI); this script
# builds them first if they are missing, then mpv itself.
set -euo pipefail

arch=$1
mkdir -p "$2"
out=$(realpath "$2")
level=${3:-}
# shellcheck source=common.sh
source "$(dirname "$(realpath "$0")")/common.sh"
WORK=$work "$here/deps.sh" "$arch" ${level:+"$level"}
mpvdir=$work/mpv
rm -rf "$mpvdir" "$src/mpv/build"

: > "$work/versions.txt"
fetch mpv https://github.com/mpv-player/mpv.git "$MPV_REF"

# gpl=false keeps libmpv under the LGPL. The C++ runtime (harfbuzz) and
# the rest of the toolchain's own libraries go in statically (-static);
# --gc-sections drops the code the static libraries carry that libmpv
# never calls.
meson setup "$src/mpv/build" "$src/mpv" --cross-file="$cross" --prefix="$mpvdir" --libdir=lib \
  --buildtype=release --default-library=shared --prefer-static \
  -Dc_link_args="$LDFLAGS -static -Wl,--gc-sections" \
  -Dgpl=false -Dlibmpv=true -Dcplayer=false -Dtests=false -Dfuzzers=false \
  -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled \
  -Dlua=luajit -Djavascript=disabled -Dlibarchive=disabled -Dlibbluray=disabled -Ddvdnav=disabled \
  -Dcdda=disabled -Duchardet=disabled -Drubberband=disabled -Dzimg=disabled -Dvapoursynth=disabled \
  -Dlcms2=enabled -Djpeg=disabled -Dlibcurl=enabled -Dzlib=enabled -Diconv=disabled -Dsdl2-gamepad=disabled \
  -Dsubrandr=disabled -Dsixel=disabled -Dcaca=disabled \
  -Dwin32-threads=enabled -Dwin32-smtc=disabled -Dwasapi=enabled -Dopenal=disabled \
  -Dsdl2-audio=disabled -Dsdl2-video=disabled \
  -Dgl=enabled -Dgl-win32=enabled -Degl-angle=enabled -Degl-angle-lib=disabled -Degl-angle-win32=enabled \
  -Dgl-dxinterop=disabled -Ddirect3d=disabled -Dd3d11=enabled -Dvulkan=disabled -Dshaderc=enabled \
  -Dspirv-cross=enabled -Dd3d-hwaccel=enabled -Dd3d9-hwaccel=enabled -Dcuda-hwaccel=enabled \
  -Dcuda-interop=enabled -Dvaapi=disabled -Damf=disabled
ninja -C "$src/mpv/build" -j"$jobs" install

dll=$mpvdir/bin/libmpv-2.dll
implib=$mpvdir/lib/libmpv.dll.a
[[ -f $dll && -f $implib ]] || { echo "mpv did not build libmpv-2.dll and libmpv.dll.a" >&2; exit 1; }
llvm-strip --strip-unneeded "$dll"

# Only Windows' own DLLs: no C++, unwind or pthread runtime beside it.
imports=$(llvm-readobj --coff-imports "$dll" | sed -n 's/^ *Name: *//p' | tr '[:upper:]' '[:lower:]' | sort -u)
echo "libmpv-2.dll imports:"
echo "$imports"
if grep -E '^(libc\+\+|libunwind|libwinpthread|libgcc|libstdc\+\+|lib).*\.dll$' <<< "$imports"; then
  echo "libmpv-2.dll needs a runtime DLL that Windows does not have" >&2
  exit 1
fi
# The API only: no symbol of the static libraries leaks out.
if llvm-readobj --coff-exports "$dll" | sed -n 's/^ *Name: *//p' | grep -v '^mpv_' | grep .; then
  echo "libmpv-2.dll exports more than mpv_*" >&2
  exit 1
fi
# What Lumtub needs from it.
features=$(sed -n 's/^#define HAVE_\([A-Z0-9_]*\) 1$/\1/p' "$src/mpv/build/config.h" | tr '[:upper:]' '[:lower:]' | sort)
for feature in gl egl_angle d3d11 d3d_hwaccel d3d9_hwaccel cuda_hwaccel lua libcurl lcms2 wasapi; do
  grep -qx "$feature" <<< "$features" || { echo "mpv was built without $feature" >&2; exit 1; }
done
grep -q 'gpu_next' "$src/mpv/build/build.ninja" || { echo "mpv was built without the gpu-next render backend" >&2; exit 1; }

# The package, laid out like the mpv-dev archives Lumtub used before.
mpv_version=$(sed -n 's/^Version: *//p' "$mpvdir/lib/pkgconfig/mpv.pc")
pkg=$out/pkg
rm -rf "$pkg"
mkdir -p "$pkg/include" "$pkg/licenses"
cp "$dll" "$implib" "$pkg/"
cp -r "$mpvdir/include/mpv" "$pkg/include/"
cp "$prefix"/licenses/* "$pkg/licenses/"
cp "$src/mpv/LICENSE.LGPL" "$pkg/licenses/mpv-LICENSE.LGPL"
cp "$toolchain/LICENSE.TXT" "$pkg/licenses/llvm-mingw-LICENSE.TXT" 2> /dev/null || true
cat "$prefix/versions.txt" "$work/versions.txt" > "$pkg/licenses/sources.txt"
echo "llvm-mingw $LLVM_MINGW_RELEASE" >> "$pkg/licenses/sources.txt"

mpv_commit=$(git -C "$src/mpv" rev-parse HEAD)
cat > "$pkg/manifest.txt" <<EOF
name=libmpv
os=windows
arch=$arch
cpu_level=${level:-baseline}
mpv=$(git -C "$src/mpv" describe --tags --always)
mpv_commit=$mpv_commit
libmpv_version=$mpv_version
ffmpeg=$(sed -n 's/^ffmpeg_describe=//p' "$prefix/deps.txt")
toolchain=llvm-mingw $LLVM_MINGW_RELEASE
built_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
license=LGPL-2.1-or-later
EOF
cat "$pkg/manifest.txt"
ls -l "$pkg"

# check.exe, which CI runs on Windows against this DLL (see check.c).
mkdir -p "$out/check"
"$triple-clang" -O2 -Wall -Wextra -Werror -I"$pkg/include" "$here/check.c" "$pkg/libmpv.dll.a" -o "$out/check/check.exe"
echo "$mpv_commit" > "$out/mpv-commit.txt"
